-- HTTP client for the luantibridge sync endpoint.

local M = {}

local Api = {}
Api.__index = Api

function M.new(core, http, base_url, token)
    local trimmed = tostring(base_url or ""):gsub("/+$", "")
    local self = setmetatable({
        core = core,
        http = http,
        base_url = trimmed,
        token = tostring(token or ""),
    }, Api)
    return self
end

function Api:sync(world_uuid, payload, callback)
    local request = {
        url = self.base_url .. "/v1/worlds/" .. tostring(world_uuid) .. "/sync",
        method = "POST",
        extra_headers = {
            "Authorization: Bearer " .. self.token,
            "Content-Type: application/json",
        },
        timeout = 5,
    }
    if payload ~= nil then
        request.data = self.core.write_json(payload)
    end
    self.http.fetch(request, function(response)
        if not response or not response.succeeded then
            local err = (response and response.timeout) and "timeout" or "network"
            callback(nil, err)
            return
        end
        local success = type(response.code) == "number"
            and response.code >= 200
            and response.code < 300
        local body = response.data
        if body == nil or body == "" then
            if success then
                callback({}, nil)
            else
                callback(nil, "http_" .. tostring(response.code))
            end
            return
        end
        local parsed, parse_error = self.core.parse_json(body, nil, true)
        if parse_error or parsed == nil then
            if success then
                callback(nil, "invalid_response")
            else
                callback(nil, "http_" .. tostring(response.code))
            end
            return
        end
        if success then
            callback(parsed, nil)
            return
        end
        local code = nil
        if type(parsed) == "table" and type(parsed.error) == "string" and parsed.error ~= "" then
            code = parsed.error
        end
        callback(parsed, code or ("http_" .. tostring(response.code)))
    end)
end

return M
