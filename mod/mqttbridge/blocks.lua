-- Bridge-owned interactive block nodes, persistence, and in-game actions.

local M = {}

local MAX_CONTROLS = 128
local MAX_ID_LENGTH = 64
local LBM_NAME = "mqttbridge:refresh"
local SWEEP_INTERVAL = 10

local MODPREFIX = "mqttbridge:"
local LEVER_OFF = MODPREFIX .. "lever_off"
local LEVER_ON = MODPREFIX .. "lever_on"
local LAMP_OFF = MODPREFIX .. "lamp_off"
local LAMP_ON = MODPREFIX .. "lamp_on"
local BLINDS_CLOSED = MODPREFIX .. "blinds_closed"
local BLINDS_OPEN = MODPREFIX .. "blinds_open"
local BUTTON_OFF = MODPREFIX .. "button_off"
local BUTTON_ON = MODPREFIX .. "button_on"

local NODE_NAMES = {
    LEVER_OFF,
    LEVER_ON,
    LAMP_OFF,
    LAMP_ON,
    BLINDS_CLOSED,
    BLINDS_OPEN,
    BUTTON_OFF,
    BUTTON_ON,
}

local NODE_INFO = {
    [LEVER_OFF] = {kind = "lever", state = false},
    [LEVER_ON] = {kind = "lever", state = true},
    [LAMP_OFF] = {kind = "lamp", state = false},
    [LAMP_ON] = {kind = "lamp", state = true},
    [BLINDS_CLOSED] = {kind = "blinds", state = false},
    [BLINDS_OPEN] = {kind = "blinds", state = true},
    [BUTTON_OFF] = {kind = "button", state = false},
    [BUTTON_ON] = {kind = "button", state = false},
}

local KIND_META = {
    lever = {label = "Lever"},
    lamp = {label = "Lamp"},
    blinds = {label = "Blinds"},
    button = {label = "Button"},
}

local NODE_DEFS = {
    {name = LEVER_OFF, kind = "lever", state = false, resting = true, drop = LEVER_OFF},
    {name = LEVER_ON, kind = "lever", state = true, resting = false, drop = LEVER_OFF},
    {name = LAMP_OFF, kind = "lamp", state = false, resting = true, drop = LAMP_OFF},
    {name = LAMP_ON, kind = "lamp", state = true, resting = false, drop = LAMP_OFF},
    {name = BLINDS_CLOSED, kind = "blinds", state = false, resting = true, drop = BLINDS_CLOSED},
    {name = BLINDS_OPEN, kind = "blinds", state = true, resting = false, drop = BLINDS_CLOSED},
    {name = BUTTON_OFF, kind = "button", state = false, resting = true, drop = BUTTON_OFF},
    {name = BUTTON_ON, kind = "button", state = true, resting = false, drop = BUTTON_OFF},
}

local function encode_coord(value)
    local number = math.floor(tonumber(value) or 0)
    if number < 0 then
        return "m" .. tostring(-number)
    end
    return tostring(number)
end

local function block_id(pos)
    if type(pos) ~= "table" then
        return nil
    end
    local x = tonumber(pos.x)
    local y = tonumber(pos.y)
    local z = tonumber(pos.z)
    if x == nil or y == nil or z == nil then
        return nil
    end
    return "b_" .. encode_coord(x) .. "_" .. encode_coord(y) .. "_" .. encode_coord(z)
end

M.block_id = block_id

local function decode_block_id(id)
    if type(id) ~= "string" or #id > MAX_ID_LENGTH then
        return nil
    end
    local xs, ys, zs = id:match("^b_(m?%d+)_(m?%d+)_(m?%d+)$")
    if xs == nil then
        return nil
    end
    local function decode_part(part)
        local negative = false
        if part:sub(1, 1) == "m" then
            negative = true
            part = part:sub(2)
        end
        local value = tonumber(part)
        if value == nil then
            return nil
        end
        if negative then
            value = -value
        end
        if value == 0 then
            value = 0
        end
        return value
    end
    local x = decode_part(xs)
    local y = decode_part(ys)
    local z = decode_part(zs)
    if x == nil or y == nil or z == nil then
        return nil
    end
    return {x = x, y = y, z = z}
end

local function read_node(core, pos)
    if core == nil then
        return nil
    end
    local node = nil
    if type(core.get_node_or_nil) == "function" then
        node = core.get_node_or_nil(pos)
    elseif type(core.get_node) == "function" then
        node = core.get_node(pos)
    end
    if type(node) ~= "table" or type(node.name) ~= "string" then
        return nil
    end
    if node.name == "air" or node.name == "ignore" then
        return nil
    end
    return node
end

local function stateful_target(kind, state)
    if kind == "lever" then
        return state and LEVER_ON or LEVER_OFF
    elseif kind == "lamp" then
        return state and LAMP_ON or LAMP_OFF
    elseif kind == "blinds" then
        return state and BLINDS_OPEN or BLINDS_CLOSED
    end
    return nil
end

local function make_apply(owner, id)
    return function(action)
        return owner:apply_action(id, action)
    end
end

local Blocks = {}
Blocks.__index = Blocks
Blocks.block_id = block_id

function M.new(core, controls, store, modpath, mesecons_adapter)
    local self = setmetatable({
        core = core,
        controls = controls,
        store = store,
        modpath = modpath,
        mesecons_adapter = mesecons_adapter,
    }, Blocks)
    self:_register_nodes()
    self:_register_lbm()
    self:_restore_blocks()
    self:_register_tick()
    return self
end

function Blocks:_label(kind, pos)
    local meta = KIND_META[kind]
    if meta == nil or type(pos) ~= "table" then
        return nil
    end
    local x = math.floor(tonumber(pos.x) or 0)
    local y = math.floor(tonumber(pos.y) or 0)
    local z = math.floor(tonumber(pos.z) or 0)
    return meta.label .. " (" .. tostring(x) .. ", " .. tostring(y) .. ", " .. tostring(z) .. ")"
end

function Blocks:_ensure_control(id, kind, label, state)
    local controls = self.controls
    if controls == nil or type(label) ~= "string" or label == "" then
        return false, "invalid_label"
    end
    local normalized = state == true
    if controls:set_block_state(id, normalized) then
        return true, nil
    end
    local ok, err = controls:register_block(id, kind, label, make_apply(self, id))
    if ok then
        controls:set_block_state(id, normalized)
        return true, nil
    end
    if err == "duplicate" then
        controls:set_block_state(id, normalized)
        return true, nil
    end
    return false, err
end

function Blocks:_persist(id, kind, state)
    if self.store ~= nil then
        self.store:set_block(id, kind, state == true)
    end
end

function Blocks:_receptor_on(pos, node)
    local adapter = self.mesecons_adapter
    if type(adapter) == "table" and type(adapter.receptor_on) == "function" then
        adapter:receptor_on(pos, node)
    end
end

function Blocks:_receptor_off(pos, node)
    local adapter = self.mesecons_adapter
    if type(adapter) == "table" and type(adapter.receptor_off) == "function" then
        adapter:receptor_off(pos, node)
    end
end

function Blocks:set_state(pos, state)
    local node = read_node(self.core, pos)
    if node == nil then
        return false
    end
    local info = NODE_INFO[node.name]
    if info == nil or info.kind == "button" then
        return false
    end
    local normalized = state == true
    local target = stateful_target(info.kind, normalized)
    if target == nil then
        return false
    end
    local swapped = false
    if node.name ~= target then
        if self.core == nil or type(self.core.swap_node) ~= "function" then
            return false
        end
        local result = self.core.swap_node(pos, {name = target, param2 = node.param2 or 0})
        if result == false then
            return false
        end
        swapped = true
    end
    local id = block_id(pos)
    if id == nil then
        return false
    end
    if self.controls ~= nil then
        self.controls:set_block_state(id, normalized)
    end
    if self.store ~= nil then
        self.store:set_block_state(id, normalized)
    end
    if swapped and info.kind == "lever" then
        local new_node = read_node(self.core, pos)
        if new_node == nil then
            new_node = {name = target, param2 = node.param2 or 0}
        end
        if normalized then
            self:_receptor_on(pos, new_node)
        else
            self:_receptor_off(pos, new_node)
        end
    end
    return true
end

function Blocks:apply_action(control_id, action)
    if type(control_id) ~= "string" or type(action) ~= "string" then
        return false
    end
    local pos = decode_block_id(control_id)
    if pos == nil then
        return false
    end
    local node = read_node(self.core, pos)
    if node == nil then
        return false
    end
    local info = NODE_INFO[node.name]
    if info == nil then
        return false
    end
    local kind = info.kind
    if kind == "button" then
        if action ~= "press" then
            return false
        end
        if node.name == BUTTON_ON then
            return true
        end
        if node.name ~= BUTTON_OFF then
            return false
        end
        local label = self:_label("button", pos)
        self:_ensure_control(control_id, "button", label, false)
        self:_persist(control_id, "button", false)
        if self.core == nil or type(self.core.swap_node) ~= "function" then
            return false
        end
        self.core.swap_node(pos, {name = BUTTON_ON, param2 = node.param2 or 0})
        local new_node = read_node(self.core, pos)
        if new_node == nil then
            new_node = {name = BUTTON_ON, param2 = node.param2 or 0}
        end
        self:_receptor_on(pos, new_node)
        local core = self.core
        if type(core.after) == "function" then
            core.after(1, function()
                local current = read_node(core, pos)
                if current ~= nil and current.name == BUTTON_ON then
                    core.swap_node(pos, {name = BUTTON_OFF, param2 = current.param2 or 0})
                    local off_node = read_node(core, pos)
                    if off_node == nil then
                        off_node = {name = BUTTON_OFF, param2 = current.param2 or 0}
                    end
                    self:_receptor_off(pos, off_node)
                end
            end)
        end
        return true
    end

    local desired = nil
    if kind == "lever" or kind == "lamp" then
        if action == "on" then
            desired = true
        elseif action == "off" then
            desired = false
        else
            return false
        end
    elseif kind == "blinds" then
        if action == "open" then
            desired = true
        elseif action == "close" then
            desired = false
        else
            return false
        end
    else
        return false
    end

    local current = info.state == true
    if desired == current then
        if self.controls ~= nil then
            self.controls:set_block_state(control_id, desired)
        end
        if self.store ~= nil then
            self.store:set_block_state(control_id, desired)
        end
        return true
    end
    return self:set_state(pos, desired)
end

function Blocks:_after_place_node(pos, placer, itemstack, pointed_thing)
    local node = read_node(self.core, pos)
    if node == nil then
        return
    end
    local info = NODE_INFO[node.name]
    if info == nil then
        return
    end
    local id = block_id(pos)
    if id == nil then
        return
    end
    local state = false
    if info.kind ~= "button" then
        state = info.state == true
    end
    local label = self:_label(info.kind, pos)
    local ok, err = self:_ensure_control(id, info.kind, label, state)
    if not ok then
        if err == "limit_reached" and self.core ~= nil and type(self.core.remove_node) == "function" then
            self.core.remove_node(pos)
        end
        return
    end
    self:_persist(id, info.kind, state)
end

function Blocks:_after_dig_node(pos, oldnode, oldmetadata, digger)
    local id = block_id(pos)
    if id == nil then
        return
    end
    if self.controls ~= nil then
        self.controls:unregister_block(id)
    end
    if self.store ~= nil then
        self.store:remove_block(id)
    end
end

function Blocks:_on_rightclick(pos, node, clicker, itemstack, pointed_thing)
    local current = read_node(self.core, pos)
    if current == nil then
        current = node
    end
    if type(current) ~= "table" or type(current.name) ~= "string" then
        return itemstack
    end
    local info = NODE_INFO[current.name]
    if info == nil then
        return itemstack
    end
    local id = block_id(pos)
    if id == nil then
        return itemstack
    end
    if info.kind == "button" then
        if current.name == BUTTON_OFF then
            self:apply_action(id, "press")
        end
        return itemstack
    end
    local desired = not (info.state == true)
    self:set_state(pos, desired)
    return itemstack
end

function Blocks:_on_place(itemstack, placer, pointed_thing)
    local count = 0
    if self.controls ~= nil and type(self.controls.count) == "function" then
        count = self.controls:count()
    end
    if count >= MAX_CONTROLS then
        if self.core ~= nil and type(self.core.log) == "function" then
            self.core.log("warning", "[mqttbridge] control limit reached")
        end
        return itemstack
    end
    if self.core ~= nil and type(self.core.item_place) == "function" then
        return self.core.item_place(itemstack, placer, pointed_thing)
    end
    return itemstack
end

function Blocks:_register_nodes()
    local core = self.core
    if core == nil or type(core.register_node) ~= "function" then
        return
    end
    local adapter = self.mesecons_adapter
    local use_mesecons = type(adapter) == "table"
        and type(adapter.receptor_fields) == "function"
        and type(adapter.effector_fields) == "function"
    for _, entry in ipairs(NODE_DEFS) do
        local def = {
            description = KIND_META[entry.kind].label,
            drawtype = "normal",
            tiles = {entry.name:sub(#MODPREFIX + 1) .. ".png"},
            groups = {dig_immediate = 2},
            drop = entry.drop,
            after_place_node = function(pos, placer, itemstack, pointed_thing)
                self:_after_place_node(pos, placer, itemstack, pointed_thing)
            end,
            after_dig_node = function(pos, oldnode, oldmetadata, digger)
                self:_after_dig_node(pos, oldnode, oldmetadata, digger)
            end,
            on_rightclick = function(pos, node, clicker, itemstack, pointed_thing)
                return self:_on_rightclick(pos, node, clicker, itemstack, pointed_thing)
            end,
            on_place = function(itemstack, placer, pointed_thing)
                return self:_on_place(itemstack, placer, pointed_thing)
            end,
        }
        if not entry.resting then
            def.groups.not_in_creative_inventory = 1
        end
        if entry.kind == "lamp" and entry.state then
            def.light_source = 14
        end
        if entry.name == BLINDS_OPEN then
            def.drawtype = "glasslike"
            def.paramtype = "light"
            def.sunlight_propagates = true
            def.use_texture_alpha = "clip"
        end
        if use_mesecons then
            if entry.kind == "lever" or entry.kind == "button" then
                def.mesecons = adapter:receptor_fields(entry.state and "on" or "off")
            else
                def.mesecons = adapter:effector_fields(
                    function(pos, node)
                        return self:set_state(pos, true)
                    end,
                    function(pos, node)
                        return self:set_state(pos, false)
                    end
                )
            end
        end
        core.register_node(entry.name, def)
    end
    -- Preserve blocks placed before the mod rename. Luanti resolves these
    -- aliases while loading mapblocks; the refresh LBM then re-registers them.
    if type(core.register_alias) == "function" then
        local legacy = {
            ["luantibridge:lever_off"] = LEVER_OFF,
            ["luantibridge:lever_on"] = LEVER_ON,
            ["luantibridge:lamp_off"] = LAMP_OFF,
            ["luantibridge:lamp_on"] = LAMP_ON,
            ["luantibridge:blinds_closed"] = BLINDS_CLOSED,
            ["luantibridge:blinds_open"] = BLINDS_OPEN,
            ["luantibridge:button_off"] = BUTTON_OFF,
            ["luantibridge:button_on"] = BUTTON_ON,
        }
        for old_name, new_name in pairs(legacy) do
            core.register_alias(old_name, new_name)
        end
    end
end

function Blocks:_register_lbm()
    local core = self.core
    if core == nil or type(core.register_lbm) ~= "function" then
        return
    end
    local nodenames = {}
    for _, name in ipairs(NODE_NAMES) do
        nodenames[#nodenames + 1] = name
    end
    core.register_lbm({
        name = LBM_NAME,
        nodenames = nodenames,
        run_at_every_load = true,
        action = function(pos, node)
            self:_refresh_node(pos, node)
        end,
    })
end

function Blocks:_refresh_node(pos, node)
    local current = node
    if type(current) ~= "table" or type(current.name) ~= "string" then
        current = read_node(self.core, pos)
    end
    if current == nil then
        return
    end
    local info = NODE_INFO[current.name]
    if info == nil then
        return
    end
    local id = block_id(pos)
    if id == nil then
        return
    end
    local reset_button = false
    if info.kind == "button" and current.name == BUTTON_ON then
        if self.core ~= nil and type(self.core.swap_node) == "function" then
            local result = self.core.swap_node(pos, {name = BUTTON_OFF, param2 = current.param2 or 0})
            reset_button = result ~= false
        end
        current = {name = BUTTON_OFF, param2 = current.param2 or 0}
        info = NODE_INFO[current.name]
    end
    local kind = info.kind
    local state = false
    if kind ~= "button" then
        state = info.state == true
    end
    local label = self:_label(kind, pos)
    self:_ensure_control(id, kind, label, state)
    self:_persist(id, kind, state)
    if reset_button then
        local new_node = read_node(self.core, pos)
        if new_node == nil then
            new_node = current
        end
        self:_receptor_off(pos, new_node)
    end
end

function Blocks:_register_tick()
    local core = self.core
    if core == nil or type(core.register_globalstep) ~= "function" then
        return
    end
    local elapsed = 0
    core.register_globalstep(function(dtime)
        if type(dtime) == "number" and dtime == dtime and dtime > 0 then
            elapsed = elapsed + dtime
        end
        if elapsed < SWEEP_INTERVAL then
            return
        end
        elapsed = 0
        local ok, err = pcall(function()
            self:sweep_loaded_blocks()
        end)
        if not ok and type(core.log) == "function" then
            pcall(core.log, "warning", "[mqttbridge] block sweep failed: " .. tostring(err))
        end
    end)
end

function Blocks:sweep_loaded_blocks()
    local core = self.core
    if core == nil or type(core.get_node_or_nil) ~= "function" then
        return 0
    end
    if self.store == nil or type(self.store.get_blocks) ~= "function" then
        return 0
    end
    local stored = self.store:get_blocks()
    if type(stored) ~= "table" then
        return 0
    end
    local ids = {}
    for id in pairs(stored) do
        ids[#ids + 1] = id
    end
    table.sort(ids)
    local removed = 0
    for _, id in ipairs(ids) do
        local pos = decode_block_id(id)
        if pos ~= nil then
            local ok, node = pcall(core.get_node_or_nil, pos)
            if ok
                and type(node) == "table"
                and type(node.name) == "string"
                and node.name ~= "ignore"
                and NODE_INFO[node.name] == nil then
                if self.controls ~= nil and type(self.controls.unregister_block) == "function" then
                    self.controls:unregister_block(id)
                end
                self.store:remove_block(id)
                removed = removed + 1
            end
        end
    end
    return removed
end

function Blocks:_restore_blocks()
    if self.store == nil or type(self.store.get_blocks) ~= "function" then
        return
    end
    local stored = self.store:get_blocks()
    if type(stored) ~= "table" then
        return
    end
    local ids = {}
    for id in pairs(stored) do
        ids[#ids + 1] = id
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local entry = stored[id]
        local pos = decode_block_id(id)
        if pos ~= nil and type(entry) == "table" and KIND_META[entry.kind] ~= nil then
            local kind = entry.kind
            local state = false
            if kind ~= "button" then
                state = entry.state == true
            end
            local label = self:_label(kind, pos)
            self:_ensure_control(id, kind, label, state)
        end
    end
end

return M
