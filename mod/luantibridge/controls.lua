-- Control registry for bridge-owned blocks and virtual switches.

local M = {}

local MAX_CONTROLS = 128
local MAX_LABEL_LENGTH = 80
local MAX_SWITCH_ID_LENGTH = 40
local BLOCK_KINDS = {
    lever = true,
    lamp = true,
    blinds = true,
    button = true,
}

-- Maps control kind to the actions it accepts and the boolean target for switches.
local STATE_ACTIONS = {
    switch = {on = true, off = false},
    lever = {on = true, off = false},
    lamp = {on = true, off = false},
    blinds = {open = true, close = false},
}
local BUTTON_ACTIONS = {press = true}

local Controls = {}
Controls.__index = Controls

function M.new(core)
    local self = setmetatable({
        core = core,
        records = {},
        count_value = 0,
    }, Controls)
    return self
end

local function is_valid_switch_id(id)
    if type(id) ~= "string" then
        return false
    end
    if #id < 1 or #id > MAX_SWITCH_ID_LENGTH then
        return false
    end
    if not id:match("^[a-z0-9_]+$") then
        return false
    end
    return true
end

local function valid_label(label, default)
    if label == nil or label == "" then
        if default == nil then
            return nil, "invalid_label"
        end
        return default
    end
    if type(label) ~= "string" or #label > MAX_LABEL_LENGTH then
        return nil, "invalid_label"
    end
    return label
end

function Controls:_log(level, message)
    if self.core ~= nil and type(self.core.log) == "function" then
        self.core.log(level, message)
    end
end

function Controls:_log_failure(operation, id, err)
    self:_log("error", "[luantibridge] " .. operation .. " failed (" .. err .. "): " .. tostring(id))
end

function Controls:count()
    return self.count_value
end

function Controls:register_switch(id, def)
    if not is_valid_switch_id(id) then
        self:_log_failure("register_switch", id, "invalid_id")
        return false, "invalid_id"
    end
    local full_id = "s_" .. id
    if self.records[full_id] ~= nil then
        self:_log_failure("register_switch", id, "duplicate")
        return false, "duplicate"
    end
    if type(def) ~= "table" then
        def = {}
    end
    local label, label_err = valid_label(def.label, id)
    if label == nil then
        self:_log_failure("register_switch", id, label_err)
        return false, label_err
    end
    if type(def.get) ~= "function" or type(def.set) ~= "function" then
        self:_log_failure("register_switch", id, "invalid_callbacks")
        return false, "invalid_callbacks"
    end
    if self.count_value >= MAX_CONTROLS then
        self:_log_failure("register_switch", id, "limit_reached")
        return false, "limit_reached"
    end
    self.records[full_id] = {
        id = full_id,
        raw_id = id,
        kind = "switch",
        label = label,
        is_switch = true,
        get = def.get,
        set = def.set,
        last_state = nil,
        warned = false,
    }
    self.count_value = self.count_value + 1
    return true
end

function Controls:unregister_switch(id)
    if type(id) ~= "string" then
        return false
    end
    local full_id = "s_" .. id
    local rec = self.records[full_id]
    if rec == nil or not rec.is_switch then
        return false
    end
    self.records[full_id] = nil
    self.count_value = self.count_value - 1
    return true
end

function Controls:register_block(id, kind, label, apply)
    if type(id) ~= "string" or #id < 1 or #id > 64 or id:sub(1, 2) ~= "b_" then
        self:_log_failure("register_block", id, "invalid_id")
        return false, "invalid_id"
    end
    if self.records[id] ~= nil then
        self:_log_failure("register_block", id, "duplicate")
        return false, "duplicate"
    end
    if type(kind) ~= "string" or not BLOCK_KINDS[kind] then
        self:_log_failure("register_block", id, "invalid_kind")
        return false, "invalid_kind"
    end
    local normalized_label, label_err = valid_label(label, nil)
    if normalized_label == nil then
        self:_log_failure("register_block", id, label_err)
        return false, label_err
    end
    if type(apply) ~= "function" then
        self:_log_failure("register_block", id, "invalid_callbacks")
        return false, "invalid_callbacks"
    end
    if self.count_value >= MAX_CONTROLS then
        self:_log_failure("register_block", id, "limit_reached")
        return false, "limit_reached"
    end
    self.records[id] = {
        id = id,
        kind = kind,
        label = normalized_label,
        is_switch = false,
        apply = apply,
        state = false,
    }
    self.count_value = self.count_value + 1
    return true
end

function Controls:unregister_block(id)
    if type(id) ~= "string" then
        return false
    end
    local rec = self.records[id]
    if rec == nil or rec.is_switch then
        return false
    end
    self.records[id] = nil
    self.count_value = self.count_value - 1
    return true
end

function Controls:set_block_state(id, state)
    local rec = self.records[id]
    if rec == nil or rec.is_switch then
        return false
    end
    if type(state) ~= "boolean" then
        return false
    end
    rec.state = state
    return true
end

function Controls:_switch_entry(rec)
    local ok, value = pcall(rec.get)
    if ok and type(value) == "boolean" then
        rec.last_state = value
        rec.warned = false
        return {
            id = rec.id,
            kind = "switch",
            label = rec.label,
            state = value,
        }
    end
    if not rec.warned then
        local reason = ok and ("returned " .. type(value) .. ", expected boolean") or tostring(value)
        self:_log("warning", "[luantibridge] switch '" .. tostring(rec.raw_id) .. "' getter failed: " .. reason)
        rec.warned = true
    end
    if rec.last_state ~= nil then
        return {
            id = rec.id,
            kind = "switch",
            label = rec.label,
            state = rec.last_state,
        }
    end
    return nil
end

function Controls:_block_entry(rec)
    local entry = {
        id = rec.id,
        kind = rec.kind,
        label = rec.label,
    }
    if rec.kind ~= "button" then
        entry.state = rec.state == true
    end
    return entry
end

function Controls:snapshot()
    local entries = {}
    local ids = {}
    for id in pairs(self.records) do
        ids[#ids + 1] = id
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local rec = self.records[id]
        local entry
        if rec.is_switch then
            entry = self:_switch_entry(rec)
        else
            entry = self:_block_entry(rec)
        end
        if entry ~= nil then
            entries[#entries + 1] = entry
        end
    end
    return entries
end

function Controls:apply_action(id, action)
    if type(id) ~= "string" or type(action) ~= "string" then
        return false
    end
    local rec = self.records[id]
    if rec == nil then
        return false
    end
    if rec.is_switch then
        local actions = STATE_ACTIONS["switch"]
        local target = actions[action]
        if target == nil then
            return false
        end
        local ok, result = pcall(rec.set, target)
        if not ok then
            return false
        end
        return result ~= false
    end
    if rec.kind == "button" then
        if not BUTTON_ACTIONS[action] then
            return false
        end
    else
        local actions = STATE_ACTIONS[rec.kind]
        if actions == nil or actions[action] == nil then
            return false
        end
    end
    local ok, result = pcall(rec.apply, action)
    if not ok then
        return false
    end
    return result ~= false
end

return M
