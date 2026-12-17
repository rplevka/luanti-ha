-- Callback-driven sync loop for the mqttbridge Luanti mod.

local M = {}

local MAX_PLAYERS = 64
local MIN_INTERVAL = 0.25
local MAX_INTERVAL = 10

local Sync = {}
Sync.__index = Sync

local function finite_number(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

function M.new(core, api, controls, options)
    options = options or {}
    local interval = tonumber(options.interval) or 2
    if interval < MIN_INTERVAL then
        interval = MIN_INTERVAL
    elseif interval > MAX_INTERVAL then
        interval = MAX_INTERVAL
    end
    local self = setmetatable({
        core = core,
        api = api,
        controls = controls,
        world_uuid = tostring(options.world_uuid or ""),
        session_id = tostring(options.session_id or ""),
        world_name = tostring(options.world_name or "world"),
        mod_version = tostring(options.mod_version or "0.1.0"),
        interval = interval,
        stopped = false,
        in_flight = false,
        pending_job = nil,
        backoff = 2,
        acks = {},
        seen = {},
        seen_order = {},
        logged_error = nil,
    }, Sync)
    return self
end

function Sync:_schedule(delay)
    if self.stopped or self.pending_job ~= nil then
        return
    end
    self.pending_job = self.core.after(delay, function()
        self.pending_job = nil
        if self.stopped then
            return
        end
        local ok = pcall(function()
            self:run_once()
        end)
        if not ok then
            self.in_flight = false
            self:_on_response(nil, "network")
        end
    end)
end

function Sync:_schedule_backoff()
    local delay = self.backoff
    local next_backoff = self.backoff * 2
    if next_backoff > 60 then
        next_backoff = 60
    end
    self.backoff = next_backoff
    self:_schedule(delay)
end

function Sync:_add_ack(id)
    for i = 1, #self.acks do
        if self.acks[i] == id then
            return
        end
    end
    self.acks[#self.acks + 1] = id
end

function Sync:_process_commands(data)
    if type(data) ~= "table" or type(data.commands) ~= "table" then
        return
    end
    for _, command in ipairs(data.commands) do
        if type(command) == "table"
            and type(command.id) == "string"
            and #command.id > 0
            and type(command.control) == "string"
            and #command.control > 0
            and type(command.action) == "string"
            and #command.action > 0 then
            local id = command.id
            if self.seen[id] then
                self:_add_ack(id)
            else
                local ok, applied = pcall(function()
                    return self.controls:apply_action(command.control, command.action)
                end)
                if ok and applied then
                    self.seen[id] = true
                    self.seen_order[#self.seen_order + 1] = id
                    if #self.seen_order > 128 then
                        local oldest = table.remove(self.seen_order, 1)
                        if oldest ~= nil then
                            self.seen[oldest] = nil
                        end
                    end
                    self:_add_ack(id)
                end
            end
        end
    end
end

function Sync:_on_response(data, err)
    self.in_flight = false
    if self.stopped then
        return
    end
    if err == nil then
        self.backoff = 2
        self.logged_error = nil
        self.acks = {}
        self:_process_commands(data)
        self:_schedule(self.interval)
    else
        local reason = tostring(err)
        if self.logged_error ~= reason then
            local message = "[mqttbridge] sync failed: " .. reason .. "; retrying with backoff."
            if reason == "world_blocked" then
                message = "[mqttbridge] sync rejected: world_blocked; retrying with backoff."
            end
            if type(self.core.log) == "function" then
                pcall(self.core.log, "warning", message)
            end
            self.logged_error = reason
        end
        self:_schedule_backoff()
    end
end

function Sync:build_payload()
    local time_of_day = 0
    local time_ok, raw_time = pcall(self.core.get_timeofday)
    if time_ok and finite_number(raw_time) then
        local wrapped = raw_time - math.floor(raw_time)
        if finite_number(wrapped) and wrapped >= 0 and wrapped < 1 then
            if wrapped == 0 then
                wrapped = 0
            end
            time_of_day = wrapped
        end
    end

    local function read_light(pos, method_name)
        local method = self.core[method_name]
        if type(method) ~= "function" then
            return nil
        end
        local ok, value = pcall(function()
            return method(pos)
        end)
        if ok
            and type(value) == "number"
            and value == math.floor(value)
            and value >= 0
            and value <= 15 then
            return value
        end
        return nil
    end

    local players = {}
    local players_ok, player_list = pcall(self.core.get_connected_players)
    if players_ok and type(player_list) == "table" then
        for _, player in ipairs(player_list) do
            if #players >= MAX_PLAYERS then
                break
            end
            local name_ok, name = pcall(function()
                return player:get_name()
            end)
            local hp_ok, hp = pcall(function()
                return player:get_hp()
            end)
            if name_ok
                and hp_ok
                and type(name) == "string"
                and #name > 0
                and #name <= 64
                and finite_number(hp) then
                local entry = {name = name, hp = hp}
                local pos_ok, pos = pcall(function()
                    return player:get_pos()
                end)
                if pos_ok and type(pos) == "table" then
                    local natural_light = read_light(pos, "get_natural_light")
                    local light_level = read_light(pos, "get_node_light")
                    if natural_light ~= nil then
                        entry.natural_light = natural_light
                    end
                    if light_level ~= nil then
                        entry.light_level = light_level
                    end
                end
                players[#players + 1] = entry
            end
        end
    end

    local controls = {}
    local controls_ok, snapshot = pcall(function()
        return self.controls:snapshot()
    end)
    if controls_ok and type(snapshot) == "table" then
        controls = snapshot
    end

    local payload = {
        name = self.world_name,
        session_id = self.session_id,
        mod_version = self.mod_version,
        time_of_day = time_of_day,
    }
    -- Luanti's write_json serializes an empty Lua table as JSON null. Omit
    -- empty lists; the bridge treats missing/null lists as empty arrays.
    if #players > 0 then
        payload.players = players
    end
    if #controls > 0 then
        payload.controls = controls
    end
    if #self.acks > 0 then
        local acks = {}
        for i = 1, #self.acks do
            acks[i] = self.acks[i]
        end
        payload.acks = acks
    end
    return payload
end

function Sync:run_once()
    if self.in_flight or self.stopped then
        return false
    end
    local payload = self:build_payload()
    local handled = false
    local function callback(data, err)
        if handled then
            return
        end
        handled = true
        self:_on_response(data, err)
    end
    self.in_flight = true
    local ok = pcall(self.api.sync, self.api, self.world_uuid, payload, callback)
    if not ok and not handled then
        callback(nil, "network")
    end
    return true
end

function Sync:start()
    self.stopped = false
    if self.pending_job ~= nil or self.in_flight then
        return
    end
    self:_schedule(self.interval)
end

function Sync:stop()
    self.stopped = true
    if self.pending_job ~= nil then
        if self.core.cancel ~= nil then
            pcall(self.core.cancel, self.pending_job)
        end
        self.pending_job = nil
    end
end

function Sync:set_world_uuid(uuid)
    self.world_uuid = tostring(uuid or "")
end

return M
