local Stub = dofile("tests/mod/stub_core.lua")
local Controls = dofile("mod/luantibridge/controls.lua")

local function count_warnings(core)
    local count = 0
    for _, entry in ipairs(core.logs) do
        if entry.level == "warning" or entry.level == "error" then
            count = count + 1
        end
    end
    return count
end

local function find_entry(snapshot, id)
    for _, entry in ipairs(snapshot) do
        if entry.id == id then
            return entry
        end
    end
    return nil
end

-- Basic registration, validation order, and snapshot shape
local core = Stub.new()
local c = Controls.new(core)
assert(c:count() == 0)
local ok, err = c:register_switch("porch", {
    label = "Porch",
    get = function() return true end,
    set = function(v) end,
})
assert(ok and err == nil)
assert(c:count() == 1)
assert(select(2, c:register_switch("Porch", {})) == "invalid_id")
assert(select(2, c:register_switch("porch", {})) == "duplicate")
assert(select(2, c:register_switch("ok", {get = function() return true end})) == "invalid_callbacks")
assert(select(2, c:register_switch("ok", {label = 5, get = function() end, set = function() end})) == "invalid_label")

-- Invalid switch ids: uppercase, too long, bad characters, non-string
assert(select(2, c:register_switch("Bad", {get = function() end, set = function() end})) == "invalid_id")
assert(select(2, c:register_switch(string.rep("a", 41), {get = function() end, set = function() end})) == "invalid_id")
assert(select(2, c:register_switch("a-b", {get = function() end, set = function() end})) == "invalid_id")
assert(select(2, c:register_switch("", {get = function() end, set = function() end})) == "invalid_id")
assert(select(2, c:register_switch(7, {get = function() end, set = function() end})) == "invalid_id")
assert(select(2, c:register_switch("valid1", nil)) == "invalid_callbacks")

local snapshot = c:snapshot()
assert(#snapshot == 1)
local entry = snapshot[1]
assert(entry.id == "s_porch")
assert(entry.kind == "switch")
assert(entry.label == "Porch")
assert(entry.state == true)

-- Snapshot sorted by full control id
local sorted = Controls.new(Stub.new())
assert(sorted:register_switch("b", {get = function() return true end, set = function() end}))
assert(sorted:register_switch("a", {get = function() return false end, set = function() end}))
local ordered = sorted:snapshot()
assert(#ordered == 2)
assert(ordered[1].id == "s_a")
assert(ordered[2].id == "s_b")
assert(ordered[1].state == false)

-- Label defaults, length limits, and unregister
local labels = Controls.new(Stub.new())
assert(labels:register_switch("raw", {get = function() return true end, set = function() end}))
assert(find_entry(labels:snapshot(), "s_raw").label == "raw")
assert(labels:register_switch("empty", {label = "", get = function() return true end, set = function() end}))
assert(find_entry(labels:snapshot(), "s_empty").label == "empty")
local max_label = string.rep("x", 80)
assert(labels:register_switch("max80", {label = max_label, get = function() return true end, set = function() end}))
assert(find_entry(labels:snapshot(), "s_max80").label == max_label)
assert(select(2, labels:register_switch("long", {
    label = string.rep("x", 81),
    get = function() return true end,
    set = function() end,
})) == "invalid_label")
assert(select(2, labels:register_switch("numlabel", {
    label = 5,
    get = function() return true end,
    set = function() end,
})) == "invalid_label")
labels:unregister_switch("raw")
labels:unregister_switch("missing")
assert(labels:count() == 2)
assert(find_entry(labels:snapshot(), "s_raw") == nil)
assert(labels:register_switch("raw", {get = function() return true end, set = function() end}) == true)

-- Getter failure fallback, throttled warnings, and recovery
local getter_core = Stub.new()
local getters = Controls.new(getter_core)
local mode = "bad"
assert(getters:register_switch("fallback", {
    get = function()
        if mode == "bad" then
            return "bad"
        elseif mode == "error" then
            error("getter boom")
        elseif mode == "false" then
            return false
        end
        return true
    end,
    set = function(v) end,
}))
assert(getters:count() == 1)

local first = getters:snapshot()
assert(#first == 0, "non-boolean getter with no last state must be omitted")
assert(count_warnings(getter_core) == 1, "invalid getter must warn once")
local second = getters:snapshot()
assert(#second == 0)
assert(count_warnings(getter_core) == 1, "repeated invalid gets must be throttled")

mode = "false"
local third = getters:snapshot()
assert(#third == 1 and third[1].state == false)
assert(count_warnings(getter_core) == 1)

mode = "error"
local fourth = getters:snapshot()
assert(#fourth == 1 and fourth[1].state == false, "error getter must report last valid state")
assert(count_warnings(getter_core) == 2, "new failure streak after valid get logs again")

mode = "true"
local fifth = getters:snapshot()
assert(#fifth == 1 and fifth[1].state == true)
assert(count_warnings(getter_core) == 2)

mode = "bad"
local sixth = getters:snapshot()
assert(#sixth == 1 and sixth[1].state == true)
assert(count_warnings(getter_core) == 3)
getters:snapshot()
assert(count_warnings(getter_core) == 3)
getters:unregister_switch("fallback")
assert(getters:count() == 0)

-- Switch setter semantics and action validation
local setter_core = Stub.new()
local setters = Controls.new(setter_core)
local switch_state = false
local last_set = "unset"
local set_mode = "false"
assert(setters:register_switch("porch", {
    label = "Porch",
    get = function() return switch_state end,
    set = function(value)
        last_set = value
        if set_mode == "error" then
            error("setter boom")
        end
        if set_mode == "false" then
            return false
        end
        switch_state = value
        if set_mode == "nil" then
            return nil
        end
        return true
    end,
}))

set_mode = "false"
assert(setters:apply_action("s_porch", "on") == false, "set returning false must fail")
assert(last_set == true)
assert(find_entry(setters:snapshot(), "s_porch").state == false)

set_mode = "nil"
assert(setters:apply_action("s_porch", "on") == true, "set returning nil must succeed")
assert(last_set == true)
assert(switch_state == true)
assert(find_entry(setters:snapshot(), "s_porch").state == true)

set_mode = "true"
assert(setters:apply_action("s_porch", "off") == true, "set returning true must succeed")
assert(last_set == false)
assert(switch_state == false)
assert(find_entry(setters:snapshot(), "s_porch").state == false)

-- Idempotent repeat applies again and stays same state
assert(setters:apply_action("s_porch", "off") == true)
assert(switch_state == false)

set_mode = "error"
assert(setters:apply_action("s_porch", "on") == false, "setter error must fail")
assert(switch_state == false)

assert(setters:apply_action("s_porch", "open") == false, "mismatched switch action must fail")
assert(setters:apply_action("s_unknown", "on") == false, "unknown control must fail")
assert(setters:apply_action("s_porch", 5) == false, "non-string action must fail")

-- Block registration, state snapshot, button omission, and apply callbacks
local block_core = Stub.new()
local blocks = Controls.new(block_core)
local applied = {}
local function record_apply(expected)
    return function(action)
        applied[#applied + 1] = action
        return action == expected
    end
end

assert(blocks:register_block("b_10_64_3", "lever", "Lever (10, 64, 3)", record_apply("on")))
assert(blocks:register_block("b_12_64_5", "blinds", "Blinds (12, 64, 5)", record_apply("open")))
assert(blocks:register_block("b_9_64_5", "button", "Button (9, 64, 5)", record_apply("press")))
assert(blocks:count() == 3)

local btn = find_entry(blocks:snapshot(), "b_9_64_5")
assert(btn ~= nil and btn.kind == "button" and btn.label == "Button (9, 64, 5)")
assert(btn.state == nil, "button snapshot must omit state")
local lever = find_entry(blocks:snapshot(), "b_10_64_3")
assert(lever.kind == "lever" and lever.state == false)
local blinds = find_entry(blocks:snapshot(), "b_12_64_5")
assert(blinds.kind == "blinds" and blinds.state == false)

blocks:set_block_state("b_10_64_3", true)
assert(find_entry(blocks:snapshot(), "b_10_64_3").state == true)
blocks:set_block_state("b_12_64_5", true)
assert(find_entry(blocks:snapshot(), "b_12_64_5").state == true)
blocks:set_block_state("b_missing", true)
blocks:set_block_state("s_missing", true)

assert(blocks:apply_action("b_10_64_3", "on") == true)
assert(applied[#applied] == "on")
assert(blocks:apply_action("b_10_64_3", "open") == false, "lever open action mismatch")
assert(blocks:apply_action("b_12_64_5", "open") == true)
assert(applied[#applied] == "open")
assert(blocks:apply_action("b_12_64_5", "on") == false, "blinds on action mismatch")
assert(blocks:apply_action("b_9_64_5", "press") == true)
assert(applied[#applied] == "press")
assert(blocks:apply_action("b_9_64_5", "on") == false, "button on action mismatch")
assert(blocks:apply_action("b_missing", "on") == false)
assert(#applied == 3, "mismatched or unknown actions must not call apply")

-- Block registration errors and unregister
assert(select(2, blocks:register_block("b_10_64_3", "lever", "Dup", function() return true end)) == "duplicate")
assert(select(2, blocks:register_block("b_1_1_1", "switch", "Bad kind", function() return true end)) == "invalid_kind")
assert(select(2, blocks:register_block("b_1_1_1", "lamp", "", function() return true end)) == "invalid_label")
assert(select(2, blocks:register_block("b_1_1_1", "lamp", nil, function() return true end)) == "invalid_label")
assert(select(2, blocks:register_block("b_1_1_1", "lamp", 7, function() return true end)) == "invalid_label")
assert(select(2, blocks:register_block("b_1_1_1", "lamp", string.rep("x", 81), function() return true end)) == "invalid_label")
assert(select(2, blocks:register_block("b_1_1_1", "lamp", "Lamp", nil)) == "invalid_callbacks")
assert(select(2, blocks:register_block("", "lamp", "Lamp", function() return true end)) == "invalid_id")
assert(select(2, blocks:register_block("s_porch", "lamp", "Lamp", function() return true end)) == "invalid_id")
assert(select(2, blocks:register_block(5, "lamp", "Lamp", function() return true end)) == "invalid_id")

blocks:unregister_block("b_10_64_3")
blocks:unregister_block("missing")
assert(blocks:count() == 2)
assert(find_entry(blocks:snapshot(), "b_10_64_3") == nil)

-- Total control limit of 128 including switches and blocks
local limit = Controls.new(Stub.new())
for i = 1, 127 do
    local ok_switch = limit:register_switch("sw" .. i, {
        get = function() return true end,
        set = function(v) end,
    })
    assert(ok_switch, "switch " .. i .. " must register under limit")
end
assert(limit:count() == 127)
local ok_block = limit:register_block("b_10_64_3", "lever", "Lever (10, 64, 3)", function() return true end)
assert(ok_block and limit:count() == 128)
local extra_switch, extra_switch_err = limit:register_switch("sw128", {
    get = function() return true end,
    set = function(v) end,
})
assert(extra_switch == false and extra_switch_err == "limit_reached")
local extra_block, extra_block_err = limit:register_block("b_11_64_3", "lamp", "Lamp", function() return true end)
assert(extra_block == false and extra_block_err == "limit_reached")
assert(limit:count() == 128)
assert(#limit:snapshot() == 128)
