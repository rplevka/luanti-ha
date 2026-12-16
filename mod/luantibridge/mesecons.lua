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
    if type(m.rules) ~= "table" or not is_function(m.rules.buttonlike_get) then
        return nil
    end
    if type(m.state) ~= "table" or m.state.on == nil or m.state.off == nil then
        return nil
    end

    local adapter = {}
    function adapter.receptor_on(first, second, third)
        local pos, node
        if first == adapter then
            pos, node = second, third
        else
            pos, node = first, second
        end
        return m.receptor_on(pos, m.rules.buttonlike_get(node))
    end
    function adapter.receptor_off(first, second, third)
        local pos, node
        if first == adapter then
            pos, node = second, third
        else
            pos, node = first, second
        end
        return m.receptor_off(pos, m.rules.buttonlike_get(node))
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
                    return m.rules.buttonlike_get(node)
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
                    return m.rules.buttonlike_get(node)
                end,
                action_on = action_on,
                action_off = action_off,
            },
        }
    end
    return adapter
end

return M
