-- Optional Mesecons integration helpers for bridge blocks.

local M = {}

local function is_function(value)
    return type(value) == "function"
end

function M.detect(core)
    if type(core) ~= "table" or not is_function(core.get_modpath) then
        return nil
    end
    if not core.get_modpath("mesecons") then
        return nil
    end
    local m = rawget(_G, "mesecon")
    if type(m) ~= "table" then
        return nil
    end
    if not is_function(m.receptor_on) or not is_function(m.receptor_off) then
        return nil
    end
    if type(m.rules) ~= "table" then
        return nil
    end
    local has_default = type(m.rules.default) == "table"
    local has_buttonlike = is_function(m.rules.buttonlike_get)
    if not has_default and not has_buttonlike then
        return nil
    end
    if type(m.state) ~= "table" or m.state.on == nil or m.state.off == nil then
        return nil
    end

    local function warn(message)
        if is_function(core.log) then
            pcall(core.log, "warning", "[luantibridge] mesecons " .. message)
        end
    end

    local function resolve_rules(node)
        if type(m.rules.default) == "table" then
            return m.rules.default
        end
        local ok, rules = pcall(m.rules.buttonlike_get, node)
        if not ok then
            warn("rules lookup failed: " .. tostring(rules))
            return nil
        end
        return rules
    end

    local function call_receptor(method, pos, node)
        local rules = resolve_rules(node)
        if rules == nil then
            return false
        end
        local ok, result = pcall(method, pos, rules)
        if not ok then
            warn("call failed: " .. tostring(result))
            return false
        end
        return result
    end

    local adapter = {}
    function adapter.receptor_on(first, second, third)
        local pos, node
        if first == adapter then
            pos, node = second, third
        else
            pos, node = first, second
        end
        return call_receptor(m.receptor_on, pos, node)
    end
    function adapter.receptor_off(first, second, third)
        local pos, node
        if first == adapter then
            pos, node = second, third
        else
            pos, node = first, second
        end
        return call_receptor(m.receptor_off, pos, node)
    end
    function adapter.receptor_fields(first, second)
        local state = first
        if first == adapter then
            state = second
        end
        return {
            receptor = {
                state = m.state[state],
                rules = function(node)
                    return resolve_rules(node)
                end,
            },
        }
    end
    function adapter.effector_fields(first, second, third)
        local action_on, action_off
        if first == adapter then
            action_on, action_off = second, third
        else
            action_on, action_off = first, second
        end
        return {
            effector = {
                rules = function(node)
                    return resolve_rules(node)
                end,
                action_on = action_on,
                action_off = action_off,
            },
        }
    end
    return adapter
end

return M
