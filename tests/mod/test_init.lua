local Stub = dofile("tests/mod/stub_core.lua")

local function make_http(capture)
    local http = {}
    function http.fetch(request, callback)
        capture.requests[#capture.requests + 1] = request
        callback({
            succeeded = true,
            code = 200,
            data = '{"commands":[]}',
        })
    end
    return http
end

local function make_core(settings_map, http)
    local core = Stub.new()
    core.settings_map = settings_map or {}
    local settings = {}
    function settings:get(name)
        return core.settings_map[name]
    end
    core.settings = settings
    core.http = http
    core.request_http_api = function()
        return core.http
    end
    core.registered_commands = {}
    core.register_chatcommand = function(name, def)
        core.registered_commands[name] = def
    end
    core.get_current_modname = function()
        return "luantibridge"
    end
    core.get_modpath = function()
        return "mod/luantibridge"
    end
    core.get_worldpath = function()
        return "/tmp/init-test-world"
    end
    core.chat_messages = {}
    core.chat_send_player = function(name, message)
        core.chat_messages[#core.chat_messages + 1] = {name = name, message = message}
    end
    core.jobs = {}
    core.next_job_id = 0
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

local function load_init(core)
    rawset(_G, "core", core)
    rawset(_G, "luantibridge", nil)
    dofile("mod/luantibridge/init.lua")
    return rawget(_G, "luantibridge")
end

local function has_log(core, needle)
    for _, entry in ipairs(core.logs) do
        if type(entry.message) == "string" and entry.message:find(needle, 1, true) then
            return true
        end
    end
    return false
end

-- Missing URL/token logs the required setting and schedules nothing
local missing_capture = {requests = {}}
local missing_core = make_core({}, make_http(missing_capture))
local missing_public = load_init(missing_core)
assert(has_log(missing_core, "luantibridge.url"), "missing URL must log the setting name")
assert(#missing_core.jobs == 0, "missing URL must not schedule HTTP")
assert(type(missing_public) == "table" and type(missing_public.register_switch) == "function")
local registered = missing_public.register_switch("porch", {
    label = "Porch",
    get = function() return true end,
    set = function(v) end,
})
assert(registered == true, "controls must be usable even without bridge config")
missing_public.unregister_switch("porch")
assert(type(missing_core.registered_commands["luantibridge_reset_uuid"]) == "table")

-- Missing token also logs the required setting
local missing_token_core = make_core({
    ["luantibridge.url"] = "http://bridge:8080",
}, make_http({requests = {}}))
load_init(missing_token_core)
assert(has_log(missing_token_core, "luantibridge.url"))
assert(#missing_token_core.jobs == 0)

-- Unavailable HTTP API logs secure.http_mods guidance and does not start sync
local no_http_core = make_core({
    ["luantibridge.url"] = "http://bridge:8080",
    ["luantibridge.token"] = "secret",
}, nil)
load_init(no_http_core)
assert(has_log(no_http_core, "secure.http_mods"), "missing HTTP API must mention secure.http_mods")
assert(#no_http_core.jobs == 0)
assert(type(no_http_core.registered_commands["luantibridge_reset_uuid"]) == "table")

-- Valid settings start sync and register the server-only reset command
local capture = {requests = {}}
local core = make_core({
    ["luantibridge.url"] = "http://bridge:8080/",
    ["luantibridge.token"] = "secret",
    ["luantibridge.interval"] = "5",
}, make_http(capture))
load_init(core)
assert(#core.jobs == 1, "valid config must schedule first sync")
assert(core.jobs[1].delay == 5, "configured interval must be used")

local command = core.registered_commands["luantibridge_reset_uuid"]
assert(type(command) == "table")
assert(command.privs ~= nil and command.privs.server == true, "reset command must require server priv")
assert(command.params == "")
assert(type(command.func) == "function")

local old_uuid = core.storage.uuid
assert(type(old_uuid) == "string" and #old_uuid == 36, "sync init must persist a world UUID")

-- First scheduled sync targets the old UUID
core.jobs[#core.jobs].fn()
assert(#capture.requests == 1)
local first_request = capture.requests[1]
assert(first_request.method == "POST")
assert(first_request.url == "http://bridge:8080/v1/worlds/" .. old_uuid .. "/sync")

-- Invoking the chat command resets UUID, updates sync, and reports old/new
local ok, message = command.func("admin", "")
assert(ok == true)
assert(type(message) == "string")
local new_uuid = core.storage.uuid
assert(type(new_uuid) == "string" and #new_uuid == 36)
assert(new_uuid ~= old_uuid, "reset command must persist a different UUID")
assert(message:find(old_uuid, 1, true) ~= nil, "chat message must contain old UUID")
assert(message:find(new_uuid, 1, true) ~= nil, "chat message must contain new UUID")
assert(#core.chat_messages == 1)
assert(core.chat_messages[1].name == "admin")
assert(core.chat_messages[1].message == message)

-- Next request uses the reset UUID
core.jobs[#core.jobs].fn()
assert(#capture.requests == 2)
local second_request = capture.requests[2]
assert(second_request.url == "http://bridge:8080/v1/worlds/" .. new_uuid .. "/sync")
assert(second_request.url:find(old_uuid, 1, true) == nil)

-- Interval defaults and clamping
local function first_delay(settings)
    local interval_capture = {requests = {}}
    local interval_core = make_core(settings, make_http(interval_capture))
    load_init(interval_core)
    assert(#interval_core.jobs == 1)
    return interval_core.jobs[1].delay
end

local base = {
    ["luantibridge.url"] = "http://bridge:8080",
    ["luantibridge.token"] = "secret",
}
assert(first_delay(base) == 2, "default interval must be 2")
assert(first_delay({
    ["luantibridge.url"] = base["luantibridge.url"],
    ["luantibridge.token"] = base["luantibridge.token"],
    ["luantibridge.interval"] = "1",
}) == 1)
assert(first_delay({
    ["luantibridge.url"] = base["luantibridge.url"],
    ["luantibridge.token"] = base["luantibridge.token"],
    ["luantibridge.interval"] = "0.5",
}) == 0.5, "sub-second interval must be accepted")
assert(first_delay({
    ["luantibridge.url"] = base["luantibridge.url"],
    ["luantibridge.token"] = base["luantibridge.token"],
    ["luantibridge.interval"] = "10",
}) == 10)
assert(first_delay({
    ["luantibridge.url"] = base["luantibridge.url"],
    ["luantibridge.token"] = base["luantibridge.token"],
    ["luantibridge.interval"] = "0",
}) == 0.25, "below-range interval must clamp to 0.25")
assert(first_delay({
    ["luantibridge.url"] = base["luantibridge.url"],
    ["luantibridge.token"] = base["luantibridge.token"],
    ["luantibridge.interval"] = "99",
}) == 10, "above-range interval must clamp to 10")
assert(first_delay({
    ["luantibridge.url"] = base["luantibridge.url"],
    ["luantibridge.token"] = base["luantibridge.token"],
    ["luantibridge.interval"] = "bogus",
}) == 2, "non-numeric interval must fall back to 2")

-- World folder names strip trailing separators and clamp to 1-64 characters
local function payload_world_name(path)
    local world_capture = {requests = {}}
    local world_core = make_core({
        ["luantibridge.url"] = "http://bridge:8080",
        ["luantibridge.token"] = "secret",
    }, make_http(world_capture))
    world_core.get_worldpath = function() return path end
    load_init(world_core)
    assert(#world_core.jobs >= 1)
    world_core.jobs[1].fn()
    assert(#world_capture.requests == 1)
    local payload, parse_error = world_core.parse_json(world_capture.requests[1].data)
    assert(parse_error == nil and type(payload) == "table")
    return payload.name
end
assert(payload_world_name("/tmp/My World/") == "My World",
    "trailing slash must be stripped from world name")
assert(payload_world_name("/tmp/My World///") == "My World",
    "multiple trailing slashes must be stripped from world name")
assert(payload_world_name("/") == "world", "root path must fall back to world")
assert(payload_world_name("/tmp/" .. string.rep("a", 70)) == string.rep("a", 64),
    "long world folder name must be clamped to 64 characters")
assert(payload_world_name("/tmp/" .. string.rep("b", 64)) == string.rep("b", 64),
    "64-character world folder name must be preserved")

-- HTTP API authorization requires a direct call from the mod's main file scope.
local scope_capture = {requests = {}}
local scope_core = make_core({
    ["luantibridge.url"] = "http://bridge:8080",
    ["luantibridge.token"] = "secret",
}, make_http(scope_capture))
local seen_what = nil
scope_core.request_http_api = function()
    local info = debug.getinfo(2, "S")
    seen_what = info and info.what or "nil"
    if seen_what ~= "main" then
        return nil
    end
    return scope_core.http
end
load_init(scope_core)
assert(seen_what == "main", "request_http_api must be called directly from main scope")
assert(#scope_core.jobs == 1, "main-scope HTTP API must allow sync to start")
assert(not has_log(scope_core, "secure.http_mods"))
