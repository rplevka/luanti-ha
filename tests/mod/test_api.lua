local Stub = dofile("tests/mod/stub_core.lua")
local Api = dofile("mod/luantibridge/api.lua")

local function make_http(responder)
    local requests = {}
    local http = {}
    function http.fetch(request, callback)
        requests[#requests + 1] = request
        callback(responder(request))
    end
    return http, requests
end

-- Request shape, trailing slash trimming, and parsed success response
local core = Stub.new()
local written = {}
local original_write_json = core.write_json
core.write_json = function(data)
    written[#written + 1] = data
    return original_write_json(data)
end
local http, requests = make_http(function()
    return {succeeded = true, code = 200, data = '{"commands":[]}'}
end)
local api = Api.new(core, http, "http://svc///", "tok")
local payload = {name = "Test World", session_id = "s1", controls = {}}
local got_data, got_err = "unset", "unset"
api:sync("u1", payload, function(data, err)
    got_data = data
    got_err = err
end)
assert(#requests == 1)
local request = requests[1]
assert(request.method == "POST")
assert(request.url == "http://svc/v1/worlds/u1/sync")
assert(request.timeout == 5)
assert(request.headers == nil, "Luanti uses extra_headers, not headers")
assert(type(request.extra_headers) == "table" and #request.extra_headers == 2)
local saw_auth, saw_content_type = false, false
for _, header in ipairs(request.extra_headers) do
    if header == "Authorization: Bearer tok" then
        saw_auth = true
    elseif header == "Content-Type: application/json" then
        saw_content_type = true
    end
end
assert(saw_auth, "Authorization header missing")
assert(saw_content_type, "Content-Type header missing")
assert(written[1] == payload, "core.write_json must receive payload")
assert(request.data == payload, "request.data must carry write_json output")
assert(type(got_data) == "table" and type(got_data.commands) == "table")
assert(got_err == nil)

-- write_json output is sent verbatim when it is a string
local string_core = Stub.new()
string_core.write_json = function()
    return '{"encoded":true}'
end
local string_http, string_requests = make_http(function()
    return {succeeded = true, code = 200, data = '{"commands":{}}'}
end)
Api.new(string_core, string_http, "http://svc/", "tok"):sync("u1", {}, function(data, err)
    assert(type(data) == "table" and type(data.commands) == "table")
    assert(err == nil)
end)
assert(string_requests[1].url == "http://svc/v1/worlds/u1/sync")
assert(string_requests[1].data == '{"encoded":true}')

-- 204 with empty body returns an empty table
local empty_core = Stub.new()
local empty_http = make_http(function()
    return {succeeded = true, code = 204, data = ""}
end)
local empty_result, empty_err = "unset", "unset"
Api.new(empty_core, empty_http, "http://svc", "tok"):sync("u1", {}, function(data, err)
    empty_result = data
    empty_err = err
end)
assert(type(empty_result) == "table" and next(empty_result) == nil)
assert(empty_err == nil)

-- Non-2xx with JSON error body returns parsed data and service error code
local blocked_http = make_http(function()
    return {succeeded = true, code = 410, data = '{"error":"world_blocked"}'}
end)
local blocked_called = false
Api.new(Stub.new(), blocked_http, "http://svc", "tok"):sync("u1", {}, function(data, err)
    blocked_called = true
    assert(type(data) == "table" and data.error == "world_blocked")
    assert(err == "world_blocked")
end)
assert(blocked_called)

-- Non-2xx without JSON returns http_<code>
local server_http = make_http(function()
    return {succeeded = true, code = 500, data = ""}
end)
local server_result, server_err = "unset", "unset"
Api.new(Stub.new(), server_http, "http://svc", "tok"):sync("u1", {}, function(data, err)
    server_result = data
    server_err = err
end)
assert(server_result == nil and server_err == "http_500")

local malformed_error_http = make_http(function()
    return {succeeded = true, code = 500, data = "not json"}
end)
local malformed_error_err = "unset"
Api.new(Stub.new(), malformed_error_http, "http://svc", "tok"):sync("u1", {}, function(data, err)
    assert(data == nil)
    malformed_error_err = err
end)
assert(malformed_error_err == "http_500")

-- 422 validation error forwards body.error
local validation_http = make_http(function()
    return {succeeded = true, code = 422, data = '{"error":"validation_error"}'}
end)
Api.new(Stub.new(), validation_http, "http://svc", "tok"):sync("u1", {}, function(data, err)
    assert(type(data) == "table" and data.error == "validation_error")
    assert(err == "validation_error")
end)

-- Transport failures map to timeout or network
local timeout_http = make_http(function()
    return {succeeded = false, timeout = true}
end)
local timeout_result, timeout_err = "unset", "unset"
Api.new(Stub.new(), timeout_http, "http://svc", "tok"):sync("u1", {}, function(data, err)
    timeout_result = data
    timeout_err = err
end)
assert(timeout_result == nil and timeout_err == "timeout")

local network_http = make_http(function()
    return {succeeded = false, timeout = false}
end)
local network_result, network_err = "unset", "unset"
Api.new(Stub.new(), network_http, "http://svc", "tok"):sync("u1", {}, function(data, err)
    network_result = data
    network_err = err
end)
assert(network_result == nil and network_err == "network")

local network_nil_http = make_http(function()
    return {succeeded = false}
end)
local network_nil_err = "unset"
Api.new(Stub.new(), network_nil_http, "http://svc", "tok"):sync("u1", {}, function(data, err)
    assert(data == nil)
    network_nil_err = err
end)
assert(network_nil_err == "network")

-- Malformed JSON on success reports invalid_response
local bad_json_core = Stub.new()
local parse_input = nil
bad_json_core.parse_json = function(data, ...)
    parse_input = data
    return nil, "err"
end
local bad_json_http = make_http(function()
    return {succeeded = true, code = 200, data = "not json"}
end)
local bad_json_result, bad_json_err = "unset", "unset"
Api.new(bad_json_core, bad_json_http, "http://svc", "tok"):sync("u1", {}, function(data, err)
    bad_json_result = data
    bad_json_err = err
end)
assert(parse_input == "not json", "core.parse_json must receive response body")
assert(bad_json_result == nil and bad_json_err == "invalid_response")

-- parse_json returning nil without an error is also invalid
local nil_json_core = Stub.new()
nil_json_core.parse_json = function()
    return nil, nil
end
local nil_json_http = make_http(function()
    return {succeeded = true, code = 200, data = "..."}
end)
local nil_json_result, nil_json_err = "unset", "unset"
Api.new(nil_json_core, nil_json_http, "http://svc", "tok"):sync("u1", {}, function(data, err)
    nil_json_result = data
    nil_json_err = err
end)
assert(nil_json_result == nil and nil_json_err == "invalid_response")

-- Errors while handling an HTTP response must not escape into the game
local crash_core = Stub.new()
crash_core.parse_json = function()
    error("parse boom")
end
local crash_http = make_http(function()
    return {succeeded = true, code = 200, data = "{}"}
end)
local crash_result, crash_err = "unset", "unset"
local crash_ok, crash_throw = pcall(function()
    Api.new(crash_core, crash_http, "http://svc", "tok"):sync("u1", {}, function(data, err)
        crash_result, crash_err = data, err
    end)
end)
assert(crash_ok, "response handling errors must not escape: " .. tostring(crash_throw))
assert(crash_result == nil and crash_err == "invalid_response")

-- Errors inside the user callback must not escape into the game
local callback_http = make_http(function()
    return {succeeded = true, code = 200, data = "{}"}
end)
local callback_ok, callback_throw = pcall(function()
    Api.new(Stub.new(), callback_http, "http://svc", "tok"):sync("u1", {}, function()
        error("callback boom")
    end)
end)
assert(callback_ok, "callback errors must not escape: " .. tostring(callback_throw))
