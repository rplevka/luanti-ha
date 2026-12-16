local Stub = dofile("tests/mod/stub_core.lua")
local Store = dofile("mod/luantibridge/store.lua")
local Controls = dofile("mod/luantibridge/controls.lua")
local Blocks = dofile("mod/luantibridge/blocks.lua")

local ALL_NAMES = {
    "luantibridge:lever_off",
    "luantibridge:lever_on",
    "luantibridge:lamp_off",
    "luantibridge:lamp_on",
    "luantibridge:blinds_closed",
    "luantibridge:blinds_open",
    "luantibridge:button_off",
    "luantibridge:button_on",
}

local function pos_key(pos)
    return tostring(pos.x) .. "," .. tostring(pos.y) .. "," .. tostring(pos.z)
end

local function make_core()
    local core = Stub.new()
    core.nodes = {}
    core.registered_nodes = {}
    core.register_node = function(name, def)
        core.registered_nodes[name] = def
    end
    core.get_node_or_nil = function(pos)
        local node = core.nodes[pos_key(pos)]
        if node == nil then
            return nil
        end
        return {name = node.name, param2 = node.param2 or 0}
    end
    core.get_node = function(pos)
        local node = core.nodes[pos_key(pos)]
        if node == nil then
            return {name = "air", param2 = 0}
        end
        return {name = node.name, param2 = node.param2 or 0}
    end
    core.set_node = function(pos, node)
        core.nodes[pos_key(pos)] = {name = node.name, param2 = node.param2 or 0}
        return true
    end
    core.swap_count = 0
    core.swap_node = function(pos, node)
        core.swap_count = core.swap_count + 1
        core.nodes[pos_key(pos)] = {name = node.name, param2 = node.param2 or 0}
        return true
    end
    core.remove_node = function(pos)
        core.nodes[pos_key(pos)] = nil
        return true
    end
    core.jobs = {}
    core.after = function(delay, fn)
        local job = {delay = delay, fn = fn, cancelled = false}
        core.jobs[#core.jobs + 1] = job
        return job
    end
    core.cancel = function(job)
        if type(job) == "table" then
            job.cancelled = true
        end
    end
    core.lbms = {}
    core.register_lbm = function(def)
        core.lbms[def.name] = def
    end
    core.globalsteps = {}
    core.register_globalstep = function(fn)
        core.globalsteps[#core.globalsteps + 1] = fn
    end
    core.item_place_calls = {}
    core.item_place = function(itemstack, placer, pointed_thing)
        core.item_place_calls[#core.item_place_calls + 1] = {
            itemstack = itemstack,
            placer = placer,
            pointed_thing = pointed_thing,
        }
        return {name = "luantibridge:lever_off", count = 0}
    end
    return core
end

local function make_world()
    local core = make_core()
    local store = Store.new(core)
    local controls = Controls.new(core)
    local blocks = Blocks.new(core, controls, store, "mod/luantibridge", nil)
    return core, store, controls, blocks, make_core
end

local function find_entry(snapshot, id)
    for _, entry in ipairs(snapshot) do
        if entry.id == id then
            return entry
        end
    end
    return nil
end

local function node_name(core, pos)
    local node = core.get_node_or_nil(pos)
    if node == nil then
        return nil
    end
    return node.name
end

local function has_tile(def, filename)
    if type(def.tiles) ~= "table" then
        return false
    end
    for _, tile in ipairs(def.tiles) do
        if tile == filename then
            return true
        end
    end
    return false
end

local function count_job_warnings(core)
    local count = 0
    for _, entry in ipairs(core.logs) do
        if entry.message == "[luantibridge] control limit reached" then
            count = count + 1
        end
    end
    return count
end

-- Node definitions, textures, light properties, drops, and callbacks
local core, store, controls, blocks = make_world()
for _, name in ipairs(ALL_NAMES) do
    assert(core.registered_nodes[name] ~= nil, "missing node definition " .. name)
end

local resting = {
    ["luantibridge:lever_off"] = true,
    ["luantibridge:lamp_off"] = true,
    ["luantibridge:blinds_closed"] = true,
    ["luantibridge:button_off"] = true,
}
local drop_targets = {
    ["luantibridge:lever_off"] = "luantibridge:lever_off",
    ["luantibridge:lever_on"] = "luantibridge:lever_off",
    ["luantibridge:lamp_off"] = "luantibridge:lamp_off",
    ["luantibridge:lamp_on"] = "luantibridge:lamp_off",
    ["luantibridge:blinds_closed"] = "luantibridge:blinds_closed",
    ["luantibridge:blinds_open"] = "luantibridge:blinds_closed",
    ["luantibridge:button_off"] = "luantibridge:button_off",
    ["luantibridge:button_on"] = "luantibridge:button_off",
}
local tile_names = {
    ["luantibridge:lever_off"] = "lever_off.png",
    ["luantibridge:lever_on"] = "lever_on.png",
    ["luantibridge:lamp_off"] = "lamp_off.png",
    ["luantibridge:lamp_on"] = "lamp_on.png",
    ["luantibridge:blinds_closed"] = "blinds_closed.png",
    ["luantibridge:blinds_open"] = "blinds_open.png",
    ["luantibridge:button_off"] = "button_off.png",
    ["luantibridge:button_on"] = "button_on.png",
}
for _, name in ipairs(ALL_NAMES) do
    local def = core.registered_nodes[name]
    assert(type(def.groups) == "table" and def.groups.dig_immediate == 2,
        name .. " must be diggable with dig_immediate = 2")
    if resting[name] then
        assert(type(def.groups) ~= "table" or def.groups.not_in_creative_inventory == nil
            or def.groups.not_in_creative_inventory == 0, name .. " must not be hidden")
    else
        assert(type(def.groups) == "table" and def.groups.not_in_creative_inventory == 1,
            name .. " must be hidden from creative inventory")
    end
    assert(def.drop == drop_targets[name], name .. " drop must point to resting node")
    assert(has_tile(def, tile_names[name]), name .. " missing texture tile")
    assert(type(def.after_place_node) == "function", name .. " missing after_place_node")
    assert(type(def.after_dig_node) == "function", name .. " missing after_dig_node")
    assert(type(def.on_rightclick) == "function", name .. " missing on_rightclick")
    assert(type(def.on_place) == "function", name .. " missing on_place")
end
assert(core.registered_nodes["luantibridge:lamp_on"].light_source == 14)
assert(core.registered_nodes["luantibridge:lamp_off"].light_source ~= 14)
local blinds_open_def = core.registered_nodes["luantibridge:blinds_open"]
local blinds_closed_def = core.registered_nodes["luantibridge:blinds_closed"]
assert(blinds_open_def.drawtype == "glasslike", "open blinds must use glasslike drawtype")
assert(blinds_open_def.paramtype == "light", "open blinds must use lighting paramtype")
assert(blinds_open_def.sunlight_propagates == true, "open blinds must propagate sunlight")
assert(blinds_open_def.use_texture_alpha == "clip", "open blinds must use clipped alpha texture")
assert(blinds_open_def.light_propagates == nil, "Lua-only light_propagates must not be used")
assert(blinds_closed_def.drawtype == "normal", "closed blinds must stay opaque-normal")
assert(blinds_closed_def.sunlight_propagates ~= true, "closed blinds must block sunlight")

-- Block ID encoding including negative coordinates
assert(blocks.block_id({x = -10, y = 64, z = -3}) == "b_m10_64_m3")
assert(blocks.block_id({x = 8, y = 64, z = 2}) == "b_8_64_2")
assert(Blocks.block_id({x = 0, y = 0, z = 0}) == "b_0_0_0")

-- Placement registers block, label, state, and persists store entry
local lever_pos = {x = 10, y = 64, z = 3}
core.set_node(lever_pos, {name = "luantibridge:lever_off", param2 = 5})
local lever_def = core.registered_nodes["luantibridge:lever_off"]
local placed_stack = {name = "luantibridge:lever_off", count = 1}
lever_def.after_place_node(lever_pos, nil, placed_stack, nil)
local lever_entry = find_entry(controls:snapshot(), "b_10_64_3")
assert(lever_entry ~= nil, "lever control must be registered on place")
assert(lever_entry.kind == "lever")
assert(lever_entry.label == "Lever (10, 64, 3)")
assert(lever_entry.state == false)
local persisted = store:get_blocks()["b_10_64_3"]
assert(persisted ~= nil and persisted.kind == "lever" and persisted.state == false)

-- Right-click lever toggles on and off while preserving param2
local itemstack = {name = "hand"}
local returned = lever_def.on_rightclick(lever_pos, core.get_node_or_nil(lever_pos), {name = "player"}, itemstack, nil)
assert(returned == itemstack)
local lever_node = core.get_node(lever_pos)
assert(lever_node.name == "luantibridge:lever_on")
assert(lever_node.param2 == 5, "lever on must preserve param2")
assert(find_entry(controls:snapshot(), "b_10_64_3").state == true)
assert(store:get_blocks()["b_10_64_3"].state == true)
returned = lever_def.on_rightclick(lever_pos, core.get_node_or_nil(lever_pos), {name = "player"}, itemstack, nil)
assert(returned == itemstack)
lever_node = core.get_node(lever_pos)
assert(lever_node.name == "luantibridge:lever_off")
assert(lever_node.param2 == 5, "lever off must preserve param2")
assert(find_entry(controls:snapshot(), "b_10_64_3").state == false)
assert(store:get_blocks()["b_10_64_3"].state == false)

-- Lamp right-click toggles on and off
local lamp_pos = {x = 12, y = 64, z = 5}
core.set_node(lamp_pos, {name = "luantibridge:lamp_off", param2 = 0})
local lamp_def = core.registered_nodes["luantibridge:lamp_off"]
lamp_def.after_place_node(lamp_pos, nil, nil, nil)
lamp_def.on_rightclick(lamp_pos, core.get_node_or_nil(lamp_pos), nil, itemstack, nil)
assert(node_name(core, lamp_pos) == "luantibridge:lamp_on")
assert(find_entry(controls:snapshot(), "b_12_64_5").state == true)
lamp_def.on_rightclick(lamp_pos, core.get_node_or_nil(lamp_pos), nil, itemstack, nil)
assert(node_name(core, lamp_pos) == "luantibridge:lamp_off")
assert(find_entry(controls:snapshot(), "b_12_64_5").state == false)

-- Blinds right-click toggles closed(false) and open(true)
local blinds_pos = {x = 5, y = 64, z = -2}
core.set_node(blinds_pos, {name = "luantibridge:blinds_closed", param2 = 0})
local blinds_def = core.registered_nodes["luantibridge:blinds_closed"]
blinds_def.after_place_node(blinds_pos, nil, nil, nil)
local blinds_entry = find_entry(controls:snapshot(), "b_5_64_m2")
assert(blinds_entry ~= nil and blinds_entry.label == "Blinds (5, 64, -2)" and blinds_entry.state == false)
blinds_def.on_rightclick(blinds_pos, core.get_node_or_nil(blinds_pos), nil, itemstack, nil)
assert(node_name(core, blinds_pos) == "luantibridge:blinds_open")
assert(find_entry(controls:snapshot(), "b_5_64_m2").state == true)
blinds_def.on_rightclick(blinds_pos, core.get_node_or_nil(blinds_pos), nil, itemstack, nil)
assert(node_name(core, blinds_pos) == "luantibridge:blinds_closed")
assert(find_entry(controls:snapshot(), "b_5_64_m2").state == false)

-- Button right-click pulses, ignores clicks while on, and restores after timer
local button_pos = {x = 3, y = 64, z = 1}
core.set_node(button_pos, {name = "luantibridge:button_off", param2 = 2})
local button_def = core.registered_nodes["luantibridge:button_off"]
button_def.after_place_node(button_pos, nil, nil, nil)
local button_entry = find_entry(controls:snapshot(), "b_3_64_1")
assert(button_entry ~= nil and button_entry.kind == "button")
assert(button_entry.label == "Button (3, 64, 1)")
assert(button_entry.state == nil, "button snapshot entry must omit state")
local jobs_before = #core.jobs
returned = button_def.on_rightclick(button_pos, core.get_node_or_nil(button_pos), nil, itemstack, nil)
assert(returned == itemstack)
local button_node = core.get_node(button_pos)
assert(button_node.name == "luantibridge:button_on")
assert(button_node.param2 == 2, "button on must preserve param2")
assert(#core.jobs == jobs_before + 1)
assert(core.jobs[#core.jobs].delay == 1)
local timer_fn = core.jobs[#core.jobs].fn
local swaps_before = core.swap_count
button_def.on_rightclick(button_pos, core.get_node_or_nil(button_pos), nil, itemstack, nil)
assert(#core.jobs == jobs_before + 1, "click while button_on must not schedule another pulse")
assert(core.swap_count == swaps_before, "click while button_on must not swap")
timer_fn()
assert(node_name(core, button_pos) == "luantibridge:button_off")
assert(core.get_node(button_pos).param2 == 2)

-- Button timer must not overwrite a node replaced before it fires
local replaced_pos = {x = 4, y = 64, z = 1}
core.set_node(replaced_pos, {name = "luantibridge:button_off", param2 = 0})
button_def.after_place_node(replaced_pos, nil, nil, nil)
button_def.on_rightclick(replaced_pos, core.get_node_or_nil(replaced_pos), nil, itemstack, nil)
local replaced_job = core.jobs[#core.jobs]
core.set_node(replaced_pos, {name = "other:block", param2 = 0})
replaced_job.fn()
assert(node_name(core, replaced_pos) == "other:block", "timer must not overwrite another node")

-- Button dug before timer fires must not be recreated
local dug_pos = {x = 6, y = 64, z = 1}
core.set_node(dug_pos, {name = "luantibridge:button_off", param2 = 0})
button_def.after_place_node(dug_pos, nil, nil, nil)
button_def.on_rightclick(dug_pos, core.get_node_or_nil(dug_pos), nil, itemstack, nil)
local dug_job = core.jobs[#core.jobs]
core.remove_node(dug_pos)
button_def.after_dig_node(dug_pos, {name = "luantibridge:button_on", param2 = 0}, nil, nil)
dug_job.fn()
assert(core.get_node_or_nil(dug_pos) == nil, "timer must not recreate a dug button")

-- Apply action validation and idempotency on fresh world
local acore, astore, actrl, ablocks = make_world()
local apos = {x = 10, y = 64, z = 3}
acore.set_node(apos, {name = "luantibridge:lever_off", param2 = 0})
acore.registered_nodes["luantibridge:lever_off"].after_place_node(apos, nil, nil, nil)
assert(actrl:apply_action("b_10_64_3", "on") == true)
assert(node_name(acore, apos) == "luantibridge:lever_on")
assert(find_entry(actrl:snapshot(), "b_10_64_3").state == true)
assert(astore:get_blocks()["b_10_64_3"].state == true)
local swaps_after_on = acore.swap_count
assert(actrl:apply_action("b_10_64_3", "on") == true)
assert(acore.swap_count == swaps_after_on, "repeated on must not swap node again")
assert(find_entry(actrl:snapshot(), "b_10_64_3").state == true)
assert(actrl:apply_action("b_10_64_3", "off") == true)
assert(node_name(acore, apos) == "luantibridge:lever_off")
assert(find_entry(actrl:snapshot(), "b_10_64_3").state == false)
assert(astore:get_blocks()["b_10_64_3"].state == false)
assert(actrl:apply_action("b_10_64_3", "open") == false)
assert(actrl:apply_action("b_unknown_1_1", "on") == false)
assert(ablocks:apply_action("b_10_64_3", "open") == false)
assert(ablocks:apply_action("b_m_64_3", "on") == false)
assert(ablocks:apply_action("b_10_64", "on") == false)
assert(ablocks:apply_action("nonsense", "on") == false)

-- Lamp action on and off, wrong action rejected
local alamp = {x = 12, y = 64, z = 5}
acore.set_node(alamp, {name = "luantibridge:lamp_off", param2 = 0})
acore.registered_nodes["luantibridge:lamp_off"].after_place_node(alamp, nil, nil, nil)
assert(actrl:apply_action("b_12_64_5", "on") == true)
assert(node_name(acore, alamp) == "luantibridge:lamp_on")
assert(find_entry(actrl:snapshot(), "b_12_64_5").state == true)
assert(actrl:apply_action("b_12_64_5", "off") == true)
assert(node_name(acore, alamp) == "luantibridge:lamp_off")
assert(find_entry(actrl:snapshot(), "b_12_64_5").state == false)
assert(actrl:apply_action("b_12_64_5", "open") == false)

-- Blinds action open and close, wrong action rejected
local ablinds = {x = 5, y = 64, z = -2}
acore.set_node(ablinds, {name = "luantibridge:blinds_closed", param2 = 0})
acore.registered_nodes["luantibridge:blinds_closed"].after_place_node(ablinds, nil, nil, nil)
assert(actrl:apply_action("b_5_64_m2", "open") == true)
assert(node_name(acore, ablinds) == "luantibridge:blinds_open")
assert(find_entry(actrl:snapshot(), "b_5_64_m2").state == true)
assert(actrl:apply_action("b_5_64_m2", "open") == true)
assert(node_name(acore, ablinds) == "luantibridge:blinds_open")
assert(actrl:apply_action("b_5_64_m2", "close") == true)
assert(node_name(acore, ablinds) == "luantibridge:blinds_closed")
assert(find_entry(actrl:snapshot(), "b_5_64_m2").state == false)
assert(actrl:apply_action("b_5_64_m2", "on") == false)

-- Button action press after_place, pulses once, ignores while on, wrong action rejected
local abutton = {x = 3, y = 64, z = 1}
acore.set_node(abutton, {name = "luantibridge:button_off", param2 = 0})
acore.registered_nodes["luantibridge:button_off"].after_place_node(abutton, nil, nil, nil)
local ajobs_before = #acore.jobs
assert(actrl:apply_action("b_3_64_1", "press") == true)
assert(node_name(acore, abutton) == "luantibridge:button_on")
assert(#acore.jobs == ajobs_before + 1)
assert(actrl:apply_action("b_3_64_1", "press") == true)
assert(#acore.jobs == ajobs_before + 1, "button_on press must not schedule another timer")
assert(actrl:apply_action("b_3_64_1", "on") == false)
acore.jobs[#acore.jobs].fn()
assert(node_name(acore, abutton) == "luantibridge:button_off")

-- Missing/unloaded nodes and non-bridge nodes reject actions without changing state
local upos = {x = 20, y = 64, z = 20}
acore.set_node(upos, {name = "luantibridge:lever_off", param2 = 0})
acore.registered_nodes["luantibridge:lever_off"].after_place_node(upos, nil, nil, nil)
assert(find_entry(actrl:snapshot(), "b_20_64_20").state == false)
acore.remove_node(upos)
assert(actrl:apply_action("b_20_64_20", "on") == false)
assert(find_entry(actrl:snapshot(), "b_20_64_20").state == false)
assert(ablocks:set_state(upos, true) == false)

local before_state = find_entry(actrl:snapshot(), "b_10_64_3").state
acore.set_node(apos, {name = "other:block", param2 = 0})
assert(actrl:apply_action("b_10_64_3", "off") == false)
assert(find_entry(actrl:snapshot(), "b_10_64_3").state == before_state)
assert(ablocks:apply_action("b_10_64_3", "on") == false)
assert(ablocks:set_state(apos, true) == false)

-- Negative coordinate placement and action decoding
local negative_pos = {x = -10, y = 64, z = -3}
acore.set_node(negative_pos, {name = "luantibridge:lamp_off", param2 = 0})
acore.registered_nodes["luantibridge:lamp_off"].after_place_node(negative_pos, nil, nil, nil)
local negative_entry = find_entry(actrl:snapshot(), "b_m10_64_m3")
assert(negative_entry ~= nil and negative_entry.label == "Lamp (-10, 64, -3)")
assert(actrl:apply_action("b_m10_64_m3", "on") == true)
assert(node_name(acore, negative_pos) == "luantibridge:lamp_on")
assert(find_entry(actrl:snapshot(), "b_m10_64_m3").state == true)

-- Placement limit uses core.item_place below limit and blocks at 128 controls
local lcore, lstore, lcontrols, lblocks = make_world()
for i = 1, 128 do
    assert(lcontrols:register_switch("sw" .. i, {
        get = function() return true end,
        set = function(v) end,
    }))
end
assert(lcontrols:count() == 128)
local ldef = lcore.registered_nodes["luantibridge:lever_off"]
local limit_stack = {name = "luantibridge:lever_off", count = 1}
local placer = {name = "player"}
local pointed = {type = "node", under = {x = 0, y = 0, z = 0}}
local limit_returned = ldef.on_place(limit_stack, placer, pointed)
assert(limit_returned == limit_stack, "on_place at limit must return itemstack unchanged")
assert(#lcore.item_place_calls == 0, "on_place at limit must not call item_place")
assert(count_job_warnings(lcore) == 1, "on_place at limit must log warning")

local ucore, ustore, ucontrols, ublocks = make_world()
local udef = ucore.registered_nodes["luantibridge:lever_off"]
local ustack = {name = "luantibridge:lever_off", count = 1}
local uresult = udef.on_place(ustack, placer, pointed)
assert(#ucore.item_place_calls == 1, "on_place below limit must call item_place")
assert(ucore.item_place_calls[1].itemstack == ustack)
assert(ucore.item_place_calls[1].placer == placer)
assert(ucore.item_place_calls[1].pointed_thing == pointed)
assert(uresult.name == "luantibridge:lever_off" and uresult.count == 0, "on_place must return item_place result")

-- Dig unregisters from controls and store
local dcore, dstore, dcontrols, dblocks = make_world()
local dpos = {x = 7, y = 64, z = 8}
dcore.set_node(dpos, {name = "luantibridge:lever_off", param2 = 0})
local ddef = dcore.registered_nodes["luantibridge:lever_off"]
ddef.after_place_node(dpos, nil, nil, nil)
assert(find_entry(dcontrols:snapshot(), "b_7_64_8") ~= nil)
assert(dstore:get_blocks()["b_7_64_8"] ~= nil)
ddef.after_dig_node(dpos, {name = "luantibridge:lever_off", param2 = 0}, nil, nil)
assert(find_entry(dcontrols:snapshot(), "b_7_64_8") == nil, "dig must unregister control")
assert(dstore:get_blocks()["b_7_64_8"] == nil, "dig must remove stored block")

-- Reload restores stored blocks into controls before nodes load and skips invalid entries
local rcore, rstore, rcontrols, rblocks = make_world()
rstore:set_block("b_1_64_2", "lever", true)
rstore:set_block("b_2_64_2", "button", true)
rstore:set_block("b_bad", "lever", true)
rstore:set_block("b_3_64_2", "bogus", true)
rcore.nodes = {}
local rcontrols2 = Controls.new(rcore)
local rblocks2 = Blocks.new(rcore, rcontrols2, rstore, "mod/luantibridge", nil)
local rsnapshot = rcontrols2:snapshot()
local restored_lever = find_entry(rsnapshot, "b_1_64_2")
assert(restored_lever ~= nil and restored_lever.kind == "lever")
assert(restored_lever.label == "Lever (1, 64, 2)")
assert(restored_lever.state == true)
local restored_button = find_entry(rsnapshot, "b_2_64_2")
assert(restored_button ~= nil and restored_button.kind == "button")
assert(restored_button.label == "Button (2, 64, 2)")
assert(restored_button.state == nil)
assert(find_entry(rsnapshot, "b_bad") == nil, "invalid stored block id must be skipped")
assert(find_entry(rsnapshot, "b_3_64_2") == nil, "invalid stored block kind must be skipped")

-- LBM registration and repair behavior
local lbm = rcore.lbms["luantibridge:refresh"]
assert(lbm ~= nil, "refresh LBM must be registered")
assert(lbm.run_at_every_load == true)
assert(type(lbm.action) == "function")
assert(type(lbm.nodenames) == "table" and #lbm.nodenames == 8)
local lbm_names = {}
for _, name in ipairs(lbm.nodenames) do
    lbm_names[name] = true
end
for _, name in ipairs(ALL_NAMES) do
    assert(lbm_names[name], "LBM nodenames missing " .. name)
end

local repair_pos = {x = 9, y = 64, z = 9}
rcore.set_node(repair_pos, {name = "luantibridge:lever_on", param2 = 4})
lbm.action(repair_pos, {name = "luantibridge:lever_on", param2 = 4})
local repaired = find_entry(rcontrols2:snapshot(), "b_9_64_9")
assert(repaired ~= nil and repaired.kind == "lever" and repaired.state == true)
assert(repaired.label == "Lever (9, 64, 9)")
local repaired_store = rstore:get_blocks()["b_9_64_9"]
assert(repaired_store ~= nil and repaired_store.kind == "lever" and repaired_store.state == true)
assert(rcontrols2:apply_action("b_9_64_9", "off") == true)
assert(node_name(rcore, repair_pos) == "luantibridge:lever_off")

local lbm_button_pos = {x = 11, y = 64, z = 9}
rcore.set_node(lbm_button_pos, {name = "luantibridge:button_on", param2 = 6})
lbm.action(lbm_button_pos, {name = "luantibridge:button_on", param2 = 6})
local lbm_button_node = rcore.get_node(lbm_button_pos)
assert(lbm_button_node.name == "luantibridge:button_off", "LBM must reset stuck button_on")
assert(lbm_button_node.param2 == 6, "LBM button reset must preserve param2")
local lbm_button_entry = find_entry(rcontrols2:snapshot(), "b_11_64_9")
assert(lbm_button_entry ~= nil and lbm_button_entry.kind == "button" and lbm_button_entry.state == nil)
local lbm_button_store = rstore:get_blocks()["b_11_64_9"]
assert(lbm_button_store ~= nil and lbm_button_store.kind == "button" and lbm_button_store.state == false)


-- Sweep prunes stored blocks missing from loaded chunks, but keeps unloaded, ignore, and live nodes
local sc, ss, sctrl, sblocks = make_world()
local placed_stale = {x = 30, y = 64, z = 5}
sc.set_node(placed_stale, {name = "luantibridge:lever_off", param2 = 0})
sc.registered_nodes["luantibridge:lever_off"].after_place_node(placed_stale, nil, nil, nil)
local placed_replaced = {x = 31, y = 64, z = 5}
sc.set_node(placed_replaced, {name = "luantibridge:lamp_off", param2 = 0})
sc.registered_nodes["luantibridge:lamp_off"].after_place_node(placed_replaced, nil, nil, nil)
local placed_unloaded = {x = 32, y = 64, z = 5}
sc.set_node(placed_unloaded, {name = "luantibridge:lever_on", param2 = 0})
sc.registered_nodes["luantibridge:lever_on"].after_place_node(placed_unloaded, nil, nil, nil)
local placed_ignore = {x = 33, y = 64, z = 5}
sc.set_node(placed_ignore, {name = "luantibridge:lamp_on", param2 = 0})
sc.registered_nodes["luantibridge:lamp_on"].after_place_node(placed_ignore, nil, nil, nil)
local placed_live = {x = 34, y = 64, z = 5}
sc.set_node(placed_live, {name = "luantibridge:lever_on", param2 = 0})
sc.registered_nodes["luantibridge:lever_on"].after_place_node(placed_live, nil, nil, nil)

sc.set_node(placed_stale, {name = "air", param2 = 0})
sc.set_node(placed_replaced, {name = "other:block", param2 = 0})
sc.nodes[pos_key(placed_unloaded)] = nil
sc.set_node(placed_ignore, {name = "ignore", param2 = 0})

assert(type(sblocks.sweep_loaded_blocks) == "function", "blocks must expose loaded-block sweep")
assert(sblocks:sweep_loaded_blocks() == 2, "sweep must prune only two loaded missing blocks")
assert(find_entry(sctrl:snapshot(), "b_30_64_5") == nil, "air-replaced block must be unregistered")
assert(ss:get_blocks()["b_30_64_5"] == nil, "air-replaced block must be removed from storage")
assert(find_entry(sctrl:snapshot(), "b_31_64_5") == nil, "node-replaced block must be unregistered")
assert(ss:get_blocks()["b_31_64_5"] == nil, "node-replaced block must be removed from storage")
assert(find_entry(sctrl:snapshot(), "b_32_64_5") ~= nil, "unloaded chunk block must stay registered")
assert(ss:get_blocks()["b_32_64_5"] ~= nil, "unloaded chunk block must stay stored")
assert(find_entry(sctrl:snapshot(), "b_33_64_5") ~= nil, "ignore node block must stay registered")
assert(ss:get_blocks()["b_33_64_5"] ~= nil, "ignore node block must stay stored")
assert(find_entry(sctrl:snapshot(), "b_34_64_5") ~= nil, "live bridge block must stay registered")
assert(ss:get_blocks()["b_34_64_5"] ~= nil, "live bridge block must stay stored")

-- Periodic globalstep runs the sweep after the throttling interval
assert(#sc.globalsteps >= 1, "blocks must register a globalstep sweep")
local tick_stale = {x = 35, y = 64, z = 5}
sc.set_node(tick_stale, {name = "luantibridge:lamp_off", param2 = 0})
sc.registered_nodes["luantibridge:lamp_off"].after_place_node(tick_stale, nil, nil, nil)
sc.set_node(tick_stale, {name = "air", param2 = 0})
for _, step in ipairs(sc.globalsteps) do
    step(0)
    step(100)
end
assert(find_entry(sctrl:snapshot(), "b_35_64_5") == nil, "periodic sweep must prune stale control")
assert(ss:get_blocks()["b_35_64_5"] == nil, "periodic sweep must prune stale store entry")
