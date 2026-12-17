-- Test stub for the Luanti core API used by the mqttbridge mod.
-- It keeps storage, logs and HTTP requests inspectable for Lua tests.

local M = {}

local function skip_ws(text, index)
    while index <= #text do
        local c = text:sub(index, index)
        if c == " " or c == "\t" or c == "\r" or c == "\n" then
            index = index + 1
        else
            break
        end
    end
    return index
end

local function parse_string(text, index)
    local out = {}
    index = index + 1
    while index <= #text do
        local c = text:sub(index, index)
        if c == '"' then
            return table.concat(out), index + 1
        elseif c == "\\" then
            local escape = text:sub(index + 1, index + 1)
            if escape == '"' or escape == "\\" or escape == "/" then
                out[#out + 1] = escape
                index = index + 2
            elseif escape == "b" then
                out[#out + 1] = "\b"
                index = index + 2
            elseif escape == "f" then
                out[#out + 1] = "\f"
                index = index + 2
            elseif escape == "n" then
                out[#out + 1] = "\n"
                index = index + 2
            elseif escape == "r" then
                out[#out + 1] = "\r"
                index = index + 2
            elseif escape == "t" then
                out[#out + 1] = "\t"
                index = index + 2
            elseif escape == "u" then
                local code = tonumber(text:sub(index + 2, index + 5), 16)
                if not code then
                    return nil
                end
                out[#out + 1] = utf8.char(code)
                index = index + 6
            else
                return nil
            end
        else
            out[#out + 1] = c
            index = index + 1
        end
    end
    return nil
end

local parse_value

local function parse_object(text, index)
    local result = {}
    index = skip_ws(text, index + 1)
    if text:sub(index, index) == "}" then
        return result, index + 1
    end
    while true do
        index = skip_ws(text, index)
        if text:sub(index, index) ~= '"' then
            return nil
        end
        local key
        key, index = parse_string(text, index)
        if key == nil then
            return nil
        end
        index = skip_ws(text, index)
        if text:sub(index, index) ~= ":" then
            return nil
        end
        local value
        value, index = parse_value(text, index + 1)
        if value == nil then
            return nil
        end
        result[key] = value
        index = skip_ws(text, index)
        local c = text:sub(index, index)
        if c == "}" then
            return result, index + 1
        elseif c ~= "," then
            return nil
        end
        index = index + 1
    end
end

local function parse_array(text, index)
    local result = {}
    index = skip_ws(text, index + 1)
    if text:sub(index, index) == "]" then
        return result, index + 1
    end
    while true do
        local value
        value, index = parse_value(text, index)
        if value == nil then
            return nil
        end
        result[#result + 1] = value
        index = skip_ws(text, index)
        local c = text:sub(index, index)
        if c == "]" then
            return result, index + 1
        elseif c ~= "," then
            return nil
        end
        index = index + 1
    end
end

parse_value = function(text, index)
    index = skip_ws(text, index)
    local c = text:sub(index, index)
    if c == '"' then
        return parse_string(text, index)
    elseif c == "{" then
        return parse_object(text, index)
    elseif c == "[" then
        return parse_array(text, index)
    elseif text:sub(index, index + 3) == "true" then
        return true, index + 4
    elseif text:sub(index, index + 4) == "false" then
        return false, index + 5
    elseif text:sub(index, index + 3) == "null" then
        return nil, index + 4
    end
    local number_text = text:sub(index):match("^%-?%d+%.?%d*[eE]?[+-]?%d*")
    if number_text and #number_text > 0 then
        local number = tonumber(number_text)
        if number ~= nil then
            return number, index + #number_text
        end
    end
    return nil
end

local function serialize_value(value)
    local kind = type(value)
    if kind == "string" then
        return string.format("%q", value)
    elseif kind == "number" or kind == "boolean" then
        return tostring(value)
    elseif kind == "nil" then
        return "nil"
    elseif kind == "table" then
        local parts = {}
        for key, item in pairs(value) do
            parts[#parts + 1] = "[" .. serialize_value(key) .. "]=" .. serialize_value(item)
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return string.format("%q", tostring(value))
end

function M.new()
    local core = {}
    core.dir = "/tmp/mqttbridge-test-world"
    core.storage = {}

    local storage = {}
    function storage:get_string(key)
        local value = core.storage[key]
        if value == nil then
            return ""
        end
        return tostring(value)
    end
    function storage:set_string(key, value)
        core.storage[key] = tostring(value or "")
    end
    core.get_mod_storage = function()
        return storage
    end
    core.aliases = {}
    core.register_alias = function(from, to)
        core.aliases[from] = to
    end

    core.logs = {}
    function core.log(level, message)
        if message == nil then
            message = level
            level = "action"
        end
        core.logs[#core.logs + 1] = {level = level, message = message}
    end

    core.sha256 = function(value)
        local text = tostring(value or "")
        local h1, h2 = 5381, 2166136261
        for i = 1, #text do
            local byte = text:byte(i)
            h1 = (h1 * 33 + byte) % 4294967296
            h2 = (h2 * 31 + byte * (i + 7)) % 4294967296
        end
        local parts = {}
        for i = 0, 7 do
            local word = (h1 + h2 * (i + 1) + i * 2654435761) % 4294967296
            parts[#parts + 1] = string.format("%08x", word)
        end
        return table.concat(parts)
    end

    core.serialize = function(data)
        return serialize_value(data)
    end
    core.deserialize = function(text)
        local chunk = assert(load("return " .. text))
        return chunk()
    end

    local clock = 1700000000000000
    core.get_us_time = function()
        clock = clock + 1
        return clock
    end

    core.json_writes = {}
    core.write_json = function(data)
        core.json_writes[#core.json_writes + 1] = data
        return data
    end

    core.parse_json = function(data)
        if type(data) ~= "string" then
            return data, nil
        end
        local index = skip_ws(data, 1)
        if index > #data then
            return nil, "empty_json"
        end
        local value
        value, index = parse_value(data, index)
        if value == nil then
            return nil, "invalid_json"
        end
        index = skip_ws(data, index)
        if index <= #data then
            return nil, "invalid_json"
        end
        return value, nil
    end

    core.http = nil
    core.request_http_api = function()
        return core.http
    end

    return core
end

return M
