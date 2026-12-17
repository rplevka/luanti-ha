local Sync = dofile("mod/mqttbridge/sync.lua")

local function new_core(opts)
    opts = opts or {}
    local core = {jobs = {}, logs = {}, next_job_id = 0}
    core.log = function(level, message)
        if message == nil then
            message = level
            level = "action"
        end
        core.logs[#core.logs + 1] = {level = level, message = message}
    end
    core.get_timeofday = opts.get_timeofday or function() return 0.375 end
    core.get_connected_players = opts.get_connected_players or function() return {} end
    core.get_worldpath = function() return "/tmp/payload-world" end
    core.after = function(delay, callback)
        core.next_job_id = core.next_job_id + 1
        local job = {
            id = core.next_job_id,
            delay = delay,
            fn = callback,
            cancelled = false,
        }
        core.jobs[#core.jobs + 1] = job
        return job
    end
    core.cancel = function(job)
        if type(job) == "table" then
            job.cancelled = true
        end
    end
    return core
end

local function new_api()
    local api = {calls = {}}
    function api:sync(world_uuid, payload, callback)
        local call = {
            world_uuid = world_uuid,
            payload = payload,
            callback = callback,
        }
        api.calls[#api.calls + 1] = call
        if api.auto then
            api.auto(call)
        end
    end
    return api
end

local function new_controls()
    local controls = {snapshot_value = {}, calls = {}, apply_func = nil}
    function controls:snapshot()
        return controls.snapshot_value
    end
    function controls:apply_action(id, action)
        controls.calls[#controls.calls + 1] = {id = id, action = action}
        if controls.apply_func then
            return controls.apply_func(id, action, #controls.calls)
        end
        return true
    end
    return controls
end

local function make_sync(core, api, controls, opts)
    opts = opts or {}
    return Sync.new(core, api, controls, {
        world_uuid = opts.world_uuid or "world-uuid-1",
        session_id = opts.session_id or "session-uuid-1",
        world_name = opts.world_name or "My World",
        mod_version = opts.mod_version or "0.1.0",
        interval = opts.interval or 2,
    })
end

local function fire_last(core)
    local job = core.jobs[#core.jobs]
    assert(job ~= nil, "expected a scheduled job")
    assert(not job.cancelled, "job must not be cancelled")
    job.fn()
    return job
end

local function count_logs(core)
    return #core.logs
end

-- Payload shape: world name from options, players, time, controls, acks absent
local player_core = new_core()
local players = {}
local p1 = {name = "kuba", hp = 20}
function p1:get_name() return self.name end
function p1:get_hp() return self.hp end
players[#players + 1] = p1
local p_bad_hp = {name = "nan_hp", hp = 0 / 0}
function p_bad_hp:get_name() return self.name end
function p_bad_hp:get_hp() return self.hp end
players[#players + 1] = p_bad_hp
local p_bad_name = {hp = 20}
function p_bad_name:get_name() return 42 end
function p_bad_name:get_hp() return 20 end
players[#players + 1] = p_bad_name
local p_error = {}
function p_error:get_name() error("no name") end
function p_error:get_hp() return 20 end
players[#players + 1] = p_error
player_core.get_connected_players = function() return players end
player_core.get_timeofday = function() return 0.425 end

local payload_api = new_api()
local payload_controls = new_controls()
local snapshot_value = {
    {id = "b_1_2_3", kind = "lever", label = "Lever (1, 2, 3)", state = true},
    {id = "s_porch", kind = "switch", label = "Porch", state = false},
}
payload_controls.snapshot_value = snapshot_value
local payload_sync = make_sync(player_core, payload_api, payload_controls, {
    world_name = "My World",
    session_id = "session-abc",
    mod_version = "0.1.0",
})
local payload = payload_sync:build_payload()
assert(payload.name == "My World")
assert(payload.name ~= "payload-world")
assert(payload.session_id == "session-abc")
assert(payload.mod_version == "0.1.0")
assert(payload.time_of_day == 0.425)
assert(type(payload.players) == "table")
assert(#payload.players == 1)
assert(payload.players[1].name == "kuba" and payload.players[1].hp == 20)
assert(payload.controls == snapshot_value)
assert(payload.acks == nil, "acks must be omitted when empty")

-- Fallbacks for bad core telemetry getters
local bad_telemetry_core = new_core()
bad_telemetry_core.get_timeofday = function() return "noon" end
bad_telemetry_core.get_connected_players = function() error("players boom") end
local bad_telemetry_sync = make_sync(bad_telemetry_core, new_api(), new_controls())
local degraded = bad_telemetry_sync:build_payload()
assert(degraded.time_of_day == 0)
assert(degraded.players == nil, "empty players must be omitted instead of serialized as null")
assert(degraded.controls == nil, "empty controls must be omitted instead of serialized as null")

-- Payload caps players at 64, preserving the first 64 valid players
local cap_core = new_core()
local cap_players = {}
for i = 1, 70 do
    local player = {name = "player" .. i, hp = i}
    function player:get_name() return self.name end
    function player:get_hp() return self.hp end
    cap_players[#cap_players + 1] = player
end
cap_core.get_connected_players = function() return cap_players end
local cap_sync = make_sync(cap_core, new_api(), new_controls())
local cap_payload = cap_sync:build_payload()
assert(#cap_payload.players == 64, "payload must cap players at 64, got " .. tostring(#cap_payload.players))
for i = 1, 64 do
    assert(cap_payload.players[i].name == "player" .. i)
    assert(cap_payload.players[i].hp == i)
end

-- Start schedules first tick; single flight; success schedules interval
local core = new_core()
local api = new_api()
local controls = new_controls()
local sync = make_sync(core, api, controls, {interval = 2})
assert(#core.jobs == 0)
sync:start()
assert(#core.jobs == 1)
assert(core.jobs[1].delay == 2)
sync:start()
assert(#core.jobs == 1, "start must not schedule a duplicate timer")

fire_last(core)
assert(#api.calls == 1)
assert(api.calls[1].world_uuid == "world-uuid-1")
assert(#core.jobs == 1, "no timer while request is in flight")
sync:run_once()
assert(#api.calls == 1, "run_once must not overlap an in-flight request")
assert(#core.jobs == 1)
api.calls[#api.calls].callback({commands = {}}, nil)
assert(#core.jobs == 2)
assert(core.jobs[2].delay == 2)

-- Sub-second intervals are supported down to 0.25 seconds
local fast_core = new_core()
local fast_api = new_api()
local fast_sync = make_sync(fast_core, fast_api, new_controls(), {interval = 0.5})
assert(fast_sync.interval == 0.5, "0.5 second interval must be preserved")
fast_sync:start()
assert(fast_core.jobs[1].delay == 0.5)
fast_core.jobs[1].fn()
assert(fast_api.calls[1].callback)
fast_api.calls[1].callback({commands = {}}, nil)
assert(fast_core.jobs[#fast_core.jobs].delay == 0.5, "success must reschedule at sub-second interval")
assert(make_sync(new_core(), new_api(), new_controls(), {interval = 0.1}).interval == 0.25,
    "below-range interval must clamp to 0.25 seconds")

-- Backoff sequence on failures: 2, 4, 8, 16, 32, 60, 60; success resets
local expected_delays = {2, 4, 8, 16, 32, 60, 60}
for i = 1, #expected_delays do
    fire_last(core)
    local call = api.calls[#api.calls]
    call.callback(nil, "network")
    local newest = core.jobs[#core.jobs]
    assert(newest.delay == expected_delays[i], "failure " .. i .. " delay " .. tostring(newest.delay) .. " ~= " .. expected_delays[i])
end
fire_last(core)
api.calls[#api.calls].callback({commands = {}}, nil)
assert(core.jobs[#core.jobs].delay == 2, "success must reset interval")
fire_last(core)
api.calls[#api.calls].callback(nil, "timeout")
assert(core.jobs[#core.jobs].delay == 2, "success must reset backoff")

-- Commands: apply, ack next payload, clear acks on success, dedupe repeated id
local cmd_core = new_core()
local cmd_api = new_api()
local cmd_controls = new_controls()
local cmd_sync = make_sync(cmd_core, cmd_api, cmd_controls)
cmd_sync:start()
fire_last(cmd_core)
local first_call = cmd_api.calls[#cmd_api.calls]
assert(first_call.payload.acks == nil)
first_call.callback({commands = {{id = "c1", control = "s_porch", action = "on"}}}, nil)
assert(#cmd_controls.calls == 1)
assert(cmd_controls.calls[1].id == "s_porch" and cmd_controls.calls[1].action == "on")
local ack_payload = cmd_sync:build_payload()
assert(type(ack_payload.acks) == "table" and #ack_payload.acks == 1 and ack_payload.acks[1] == "c1")

fire_last(cmd_core)
local second_call = cmd_api.calls[#cmd_api.calls]
assert(second_call.payload.acks ~= nil and second_call.payload.acks[1] == "c1")
second_call.callback({commands = {}}, nil)
local cleared_payload = cmd_sync:build_payload()
assert(cleared_payload.acks == nil, "successful sync must clear sent acks")

fire_last(cmd_core)
local third_call = cmd_api.calls[#cmd_api.calls]
third_call.callback({commands = {{id = "c1", control = "s_porch", action = "on"}}}, nil)
assert(#cmd_controls.calls == 1, "seen command id must not apply again")
local readded = cmd_sync:build_payload()
assert(readded.acks ~= nil and #readded.acks == 1 and readded.acks[1] == "c1")

-- Failed apply is not acked and is retried until success
local retry_core = new_core()
local retry_api = new_api()
local retry_controls = new_controls()
retry_controls.apply_func = function(id, action, call_number)
    return call_number >= 2
end
local retry_sync = make_sync(retry_core, retry_api, retry_controls)
retry_sync:start()
fire_last(retry_core)
local retry_call1 = retry_api.calls[#retry_api.calls]
retry_call1.callback({commands = {{id = "c2", control = "s_porch", action = "off"}}}, nil)
assert(#retry_controls.calls == 1)
assert(retry_sync:build_payload().acks == nil, "failed apply must not be acked")

fire_last(retry_core)
local retry_call2 = retry_api.calls[#retry_api.calls]
assert(retry_call2.payload.acks == nil)
retry_call2.callback({commands = {{id = "c2", control = "s_porch", action = "off"}}}, nil)
assert(#retry_controls.calls == 2)
local retry_acked = retry_sync:build_payload()
assert(retry_acked.acks ~= nil and #retry_acked.acks == 1 and retry_acked.acks[1] == "c2")

-- Malformed command entries are skipped without stopping valid commands
local malformed_core = new_core()
local malformed_api = new_api()
local malformed_controls = new_controls()
local malformed_sync = make_sync(malformed_core, malformed_api, malformed_controls)
malformed_sync:start()
fire_last(malformed_core)
local malformed_call = malformed_api.calls[#malformed_api.calls]
malformed_call.callback({commands = {
    "bad",
    {id = 5, control = "s_porch", action = "on"},
    {id = "good", control = "s_porch", action = "on"},
}}, nil)
assert(#malformed_controls.calls == 1)
assert(malformed_controls.calls[1].id == "s_porch")

-- 410 world_blocked logs once per blocked streak, applies nothing, backs off; success resets
local blocked_core = new_core()
local blocked_api = new_api()
local blocked_controls = new_controls()
local blocked_sync = make_sync(blocked_core, blocked_api, blocked_controls)
blocked_sync:start()
fire_last(blocked_core)
local blocked_call1 = blocked_api.calls[#blocked_api.calls]
blocked_call1.callback({
    error = "world_blocked",
    commands = {{id = "c9", control = "s_porch", action = "on"}},
}, "world_blocked")
assert(#blocked_controls.calls == 0, "blocked response must not apply commands")
assert(count_logs(blocked_core) == 1, "blocked response must log once")
assert(blocked_core.jobs[#blocked_core.jobs].delay == 2)

fire_last(blocked_core)
local blocked_call2 = blocked_api.calls[#blocked_api.calls]
blocked_call2.callback({error = "world_blocked"}, "world_blocked")
assert(#blocked_controls.calls == 0)
assert(count_logs(blocked_core) == 1, "repeated blocked responses must not log again")
assert(blocked_core.jobs[#blocked_core.jobs].delay == 4)
assert(blocked_sync:build_payload().acks == nil)

fire_last(blocked_core)
local blocked_call3 = blocked_api.calls[#blocked_api.calls]
blocked_call3.callback({commands = {}}, nil)
assert(blocked_core.jobs[#blocked_core.jobs].delay == 2, "success resets interval after block")

fire_last(blocked_core)
local blocked_call4 = blocked_api.calls[#blocked_api.calls]
blocked_call4.callback({error = "world_blocked"}, "world_blocked")
assert(count_logs(blocked_core) == 2, "success resets blocked log state")
assert(blocked_core.jobs[#blocked_core.jobs].delay == 2, "success resets blocked backoff")

-- set_world_uuid changes UUID for next request
local uuid_core = new_core()
local uuid_api = new_api()
local uuid_controls = new_controls()
local uuid_sync = make_sync(uuid_core, uuid_api, uuid_controls, {world_uuid = "old"})
uuid_sync:start()
fire_last(uuid_core)
local uuid_call1 = uuid_api.calls[#uuid_api.calls]
assert(uuid_call1.world_uuid == "old")
uuid_sync:set_world_uuid("new")
uuid_call1.callback({commands = {}}, nil)
fire_last(uuid_core)
local uuid_call2 = uuid_api.calls[#uuid_api.calls]
assert(uuid_call2.world_uuid == "new")

-- Synchronous callback during api.sync does not schedule duplicate timers
local sync_core = new_core()
local sync_api = new_api()
local sync_controls = new_controls()
sync_api.auto = function(call)
    call.callback({commands = {}}, nil)
end
local sync_sync = make_sync(sync_core, sync_api, sync_controls, {interval = 2})
sync_sync:start()
assert(#sync_core.jobs == 1)
fire_last(sync_core)
assert(#sync_api.calls == 1)
assert(#sync_core.jobs == 2)
assert(sync_core.jobs[2].delay == 2)

-- stop cancels pending timer and ignores callbacks/run_once
local stop_core = new_core()
local stop_api = new_api()
local stop_controls = new_controls()
local stop_sync = make_sync(stop_core, stop_api, stop_controls)
stop_sync:start()
local pending = stop_core.jobs[1]
stop_sync:stop()
assert(pending.cancelled == true)
stop_sync:run_once()
assert(#stop_api.calls == 0)
stop_sync:start()
assert(#stop_core.jobs == 2)
fire_last(stop_core)
local stop_call = stop_api.calls[#stop_api.calls]
stop_sync:stop()
stop_call.callback({commands = {{id = "c1", control = "s_porch", action = "on"}}}, nil)
assert(#stop_core.jobs == 2, "stopped sync must not schedule after callback")
assert(#stop_controls.calls == 0, "stopped sync must not apply commands")

-- time_of_day is wrapped into [0, 1) so finite out-of-range values never cause 422 loops
local function wrapped_time(raw)
    local time_core = new_core()
    time_core.get_timeofday = function() return raw end
    local time_sync = make_sync(time_core, new_api(), new_controls())
    return time_sync:build_payload().time_of_day
end
assert(wrapped_time(1.0) == 0, "time_of_day 1.0 must wrap to 0")
assert(wrapped_time(1.25) == 0.25, "time_of_day 1.25 must wrap to 0.25")
assert(wrapped_time(-0.25) == 0.75, "time_of_day -0.25 must wrap to 0.75")
assert(wrapped_time(2.0) == 0, "time_of_day 2.0 must wrap to 0")
assert(wrapped_time(0 / 0) == 0, "NaN time_of_day must fall back to 0")
assert(wrapped_time(math.huge) == 0, "infinite time_of_day must fall back to 0")

-- Error responses log a throttled warning once per error streak; success resets
local log_core = new_core()
local log_api = new_api()
local log_controls = new_controls()
local log_sync = make_sync(log_core, log_api, log_controls)
log_sync:start()
local logged_errors = {"invalid_token", "validation_error", "http_500", "timeout", "network"}
for _, err in ipairs(logged_errors) do
    fire_last(log_core)
    local call = log_api.calls[#log_api.calls]
    local before = count_logs(log_core)
    call.callback({error = err, secret = "secret-token-value"}, err)
    assert(count_logs(log_core) == before + 1, "missing warning for " .. err)
    local entry = log_core.logs[#log_core.logs]
    assert(entry.level == "warning", "sync error must log at warning level")
    assert(entry.message:find(err, 1, true) ~= nil, "warning must name error " .. err)
    assert(entry.message:find("secret-token-value", 1, true) == nil, "warning must not log payload secrets")
    fire_last(log_core)
    call = log_api.calls[#log_api.calls]
    call.callback(nil, err)
    assert(count_logs(log_core) == before + 1, "repeated " .. err .. " must not log again")
end
fire_last(log_core)
local before_switch = count_logs(log_core)
log_api.calls[#log_api.calls].callback(nil, "timeout")
assert(count_logs(log_core) == before_switch + 1, "distinct error must log a new warning")
fire_last(log_core)
log_api.calls[#log_api.calls].callback({commands = {}}, nil)
fire_last(log_core)
local before_reset = count_logs(log_core)
log_api.calls[#log_api.calls].callback(nil, "invalid_token")
assert(count_logs(log_core) == before_reset + 1, "success must reset error log streak")

-- Synchronous API exception logs one throttled warning without leaking details
local fail_core = new_core()
local fail_api = {}
function fail_api:sync()
    error("internal detail token=secret-token")
end
local fail_sync = make_sync(fail_core, fail_api, new_controls())
fail_sync:start()
fire_last(fail_core)
assert(count_logs(fail_core) == 1, "API exception must log exactly once")
local fail_entry = fail_core.logs[1]
assert(fail_entry.level == "warning")
assert(fail_entry.message:find("network", 1, true) ~= nil, "exception should log network reason")
assert(fail_entry.message:find("secret-token", 1, true) == nil, "exception log must not leak details")

-- Unexpected errors inside a timer tick must be caught and schedule backoff
local boom_core = new_core()
local boom_sync = make_sync(boom_core, new_api(), new_controls())
boom_sync.build_payload = function()
    error("payload boom")
end
boom_sync:start()
assert(#boom_core.jobs == 1)
local timer_ok, timer_err = pcall(boom_core.jobs[1].fn)
assert(timer_ok, "timer callback must not propagate errors into the game: " .. tostring(timer_err))
assert(#boom_core.jobs == 2, "caught timer error must schedule retry")
assert(boom_core.jobs[2].delay == 2, "caught timer error must use backoff")

-- Per-player lighting samples: valid 0..15 values attach; bad/missing omitted
local light_core = new_core()
local function light_player(name, pos_value)
    local p = {name = name, hp = 20, pos = pos_value}
    function p:get_name() return self.name end
    function p:get_hp() return self.hp end
    function p:get_pos()
        if self.pos == "error" then
            error("position boom")
        end
        return self.pos
    end
    return p
end
local lp_valid = light_player("lit", {x = 1, y = 2, z = 3})
local lp_pos_error = light_player("nopos", "error")
local lp_bad = light_player("badlight", {x = 4, y = 5, z = 6})
light_core.get_connected_players = function()
    return {lp_valid, lp_pos_error, lp_bad}
end
light_core.get_natural_light = function(pos)
    if pos.x == 4 then
        return 99
    end
    return 12
end
light_core.get_node_light = function(pos)
    if pos.x == 4 then
        error("light boom")
    end
    return 14
end
local light_payload = make_sync(light_core, new_api(), new_controls()):build_payload()
assert(#light_payload.players == 3)
assert(light_payload.players[1].natural_light == 12)
assert(light_payload.players[1].light_level == 14)
assert(light_payload.players[2].natural_light == nil and light_payload.players[2].light_level == nil)
assert(light_payload.players[3].natural_light == nil and light_payload.players[3].light_level == nil)
