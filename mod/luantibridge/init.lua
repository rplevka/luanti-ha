-- Entry point for the luantibridge Luanti mod.

local modname = "luantibridge"
if type(core.get_current_modname) == "function" then
    local ok, value = pcall(core.get_current_modname)
    if ok and type(value) == "string" and value ~= "" then
        modname = value
    end
end

local modpath = nil
if type(core.get_modpath) == "function" then
    local ok, value = pcall(core.get_modpath, modname)
    if ok and type(value) == "string" and value ~= "" then
        modpath = value
    end
end
if modpath == nil then
    local source = ""
    if debug ~= nil and type(debug.getinfo) == "function" then
        local info = debug.getinfo(1, "S")
        if type(info) == "table" and type(info.source) == "string" then
            source = info.source
        end
    end
    if source:sub(1, 1) == "@" then
        modpath = source:sub(2):match("^(.*)[/\\][^/\\]+$")
    end
    modpath = modpath or "."
end

local DIR_DELIM = rawget(_G, "DIR_DELIM") or "/"

local function load_module(filename)
    return dofile(modpath .. DIR_DELIM .. filename)
end

local Store = load_module("store.lua")
local Controls = load_module("controls.lua")
local Blocks = load_module("blocks.lua")
local Mesecons = load_module("mesecons.lua")
local Api = load_module("api.lua")
local Sync = load_module("sync.lua")

-- Must be called directly from the mod's main file scope, not through pcall or
-- a helper function. Luanti inspects the Lua call stack to authorize the mod.
local http = nil
if type(core.request_http_api) == "function" then
    http = core.request_http_api()
end

local function setting(name, default)
    local value = nil
    if core.settings ~= nil and type(core.settings.get) == "function" then
        value = core.settings:get(name)
    end
    if value == nil or value == "" then
        return default
    end
    return value
end

local store = Store.new(core)
local controls = Controls.new(core)
local mesecons = Mesecons.detect(core)
local blocks = Blocks.new(core, controls, store, modpath, mesecons)

local public = rawget(_G, "luantibridge")
if type(public) ~= "table" then
    public = {}
    rawset(_G, "luantibridge", public)
end
function public.register_switch(id, def)
    return controls:register_switch(id, def)
end
function public.unregister_switch(id)
    return controls:unregister_switch(id)
end

local sync = nil
local service_url = setting("luantibridge.url", "")
local token = setting("luantibridge.token", "")

if service_url == "" or token == "" then
    core.log("error", "[luantibridge] luantibridge.url and luantibridge.token are required.")
else
    if http == nil then
        core.log("error", "[luantibridge] HTTP API unavailable; add luantibridge to secure.http_mods to enable bridge sync.")
    else
        local raw_interval = setting("luantibridge.interval", "2")
        local interval = tonumber(raw_interval) or 2
        if interval < 0.25 then
            interval = 0.25
        elseif interval > 10 then
            interval = 10
        end

        local world_path = "world"
        if type(core.get_worldpath) == "function" then
            local ok, value = pcall(core.get_worldpath)
            if ok and type(value) == "string" then
                world_path = value
            end
        end
        local world_name = world_path:gsub("[/\\]+$", "")
        world_name = world_name:match("([^/\\]+)$") or "world"
        if #world_name < 1 then
            world_name = "world"
        elseif #world_name > 64 then
            world_name = world_name:sub(1, 64)
        end

        local api = Api.new(core, http, service_url, token)
        sync = Sync.new(core, api, controls, {
            world_uuid = store:get_uuid(),
            session_id = Store.make_uuid(core),
            world_name = world_name,
            mod_version = "0.1.4",
            interval = interval,
        })
        sync:start()
    end
end

if type(core.register_chatcommand) == "function" then
    core.register_chatcommand("luantibridge_reset_uuid", {
        params = "",
        description = "Assign a new bridge UUID to this world",
        privs = {server = true},
        func = function(name, param)
            local old_uuid, new_uuid = store:reset_uuid()
            if sync ~= nil then
                sync:set_world_uuid(new_uuid)
            end
            local message = "[luantibridge] UUID reset: " .. old_uuid .. " -> " .. new_uuid
            if type(core.chat_send_player) == "function" then
                pcall(core.chat_send_player, name, message)
            end
            if type(core.log) == "function" then
                core.log("action", message)
            end
            return true, message
        end,
    })
end
