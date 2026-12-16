local Stub = dofile("tests/mod/stub_core.lua")
local Store = dofile("mod/luantibridge/store.lua")
local Controls = dofile("mod/luantibridge/controls.lua")
local Blocks = dofile("mod/luantibridge/blocks.lua")
local Mesecons = dofile("mod/luantibridge/mesecons.lua")

local ALL_NAMES = {
    "luantibridge:lever_off",
    "luantibridge:lever_on",
    "luantibridge:lamp_off",
    "luantibridge:lamp_on",
    "luantibridge:blinds_closed",
    "luantibridge:blinds_open",
    "luantibridge:button_off",
    "luantibridge:button_on",
}

local RECEPTOR_NAMES = {
    "luantibridge:lever_off",
    "luantibridge:lever_on",
    "luantibridge:button_off",
    "luantibridge:button_on",
}

local EFFECTOR_NAMES = {
    "luantibridge:lamp_off",
    "luantibridge:lamp_on",
    "luantibridge:blinds_closed",
    "luantibridge:blinds_open",
}

local function pos_key(pos)
    return tostring(pos.x) .. "," .. tostring(pos.y) .. "," .. tostring(pos.z)
end

local function make_core()
    local core = Stub.new()
    core.nodes = {}
    core.registered_nodes = {}
    core.register_node = function(name, def)
        core.registered_nodes[name] = def
    end
    core.get_node_or_nil = function(pos)
        local node = core.nodes[pos_key(pos)]
        if node == nil then
            return nil
        end
        return {name = node.name, param2 = node.param2 or 0}
    end
    core.get_node = function(pos)
        local node = core.nodes[pos_key(pos)]
        if node == nil then
            return {name = "air", param2 = 0}
        end
        return {name = node.name, param2 = node.param2 or 0}
    end
    core.set_node = function(pos, node)
        core.nodes[pos_key(pos)] = {name = node.name, param2 = node.param2 or 0}
        return true
    end
    core.swap_count = 0
    core.swap_node = function(pos, node)
        core.swap_count = core.swap_count + 1
        core.nodes[pos_key(pos)] = {name = node.name, param2 = node.param2 or 0}
        return true
    end
    core.remove_node = function(pos)
        core.nodes[pos_key(pos)] = nil
        return true
    end
    core.jobs = {}
    core.after = function(delay, fn)
        local job = {delay = delay, fn = fn, cancelled = false}
        core.jobs[#core.jobs + 1] = job
        return job
    end
    core.cancel = function(job)
        if type(job) == "table" then
            job.cancelled = true
        end
    end
    core.lbms = {}
    core.register_lbm = function(def)
        core.lbms[def.name] = def
    end
    core.mesecons_path = "/mods/mesecons"
    core.get_modpath = function(name)
        if name == "mesecons" then
            return core.mesecons_path
        end
        return "mod/luantibridge"
    end
    return core
end

local DEFAULT_RULES = {
    {x = 0, y = -1, z = 0},
    {x = 1, y = 0, z = 0},
}
local BUTTONLIKE_RULES = {{x = 1, y = 0, z = 0}}

local function make_mesecon(capture, opts)
    capture = capture or {}
    opts = opts or {}
    capture.receptor_on_calls = capture.receptor_on_calls or {}
    capture.receptor_off_calls = capture.receptor_off_calls or {}
    capture.rules_nodes = capture.rules_nodes or {}
    local m = {
        state = {on = "on", off = "off"},
        rules = {},
        receptor_on = function(pos, rules)
            capture.receptor_on_calls[#capture.receptor_on_calls + 1] = {
                pos = pos,
                rules = rules,
            }
        end,
        receptor_off = function(pos, rules)
            capture.receptor_off_calls[#capture.receptor_off_calls + 1] = {
                pos = pos,
                rules = rules,
            }
        end,
    }
    if opts.default ~= false then
        m.rules.default = opts.default or DEFAULT_RULES
    end
    if opts.buttonlike ~= false then
        m.rules.buttonlike_get = function(node)
            capture.rules_nodes[#capture.rules_nodes + 1] = node
            return opts.buttonlike_rules or BUTTONLIKE_RULES
        end
    end
    return m
end

local function with_global_mesecon(value, fn)
    local old = rawget(_G, "mesecon")
    rawset(_G, "mesecon", value)
    local ok, err = pcall(fn)
    rawset(_G, "mesecon", old)
    if not ok then
        error(err, 0)
    end
end

local function assert_buttonlike_rules(rules)
    assert(type(rules) == "table" and #rules == 1, "expected one buttonlike rule")
    assert(rules[1].x == 1 and rules[1].y == 0 and rules[1].z == 0,
        "unexpected buttonlike rule coordinates")
end

local function assert_default_rules(rules)
    assert(type(rules) == "table" and #rules == 2, "expected mesecons.rules.default")
    assert(rules[1].x == 0 and rules[1].y == -1 and rules[1].z == 0,
        "unexpected default rule 1")
    assert(rules[2].x == 1 and rules[2].y == 0 and rules[2].z == 0,
        "unexpected default rule 2")
end

local function warning_count(core, needle)
    local count = 0
    for _, entry in ipairs(core.logs) do
        if entry.level == "warning" and type(entry.message) == "string"
            and entry.message:find(needle, 1, true) then
            count = count + 1
        end
    end
    return count
end

local function make_world(adapter)
    local core = make_core()
    local store = Store.new(core)
    local controls = Controls.new(core)
    local blocks = Blocks.new(core, controls, store, "mod/luantibridge", adapter)
    return core, store, controls, blocks
end

local function find_entry(snapshot, id)
    for _, entry in ipairs(snapshot) do
        if entry.id == id then
            return entry
        end
    end
    return nil
end

local function node_name(core, pos)
    local node = core.get_node_or_nil(pos)
    if node == nil then
        return nil
    end
    return node.name
end

-- Detection fails when mesecons mod, global API, or required fields are missing
with_global_mesecon(nil, function()
    local core = make_core()
    assert(Mesecons.detect(core) == nil, "missing global mesecon must disable hooks")
end)

with_global_mesecon(make_mesecon({}), function()
    local core = make_core()
    core.mesecons_path = nil
    assert(Mesecons.detect(core) == nil, "missing mesecons mod path must disable hooks")
    assert(Mesecons.detect(nil) == nil, "missing core must disable hooks")
end)

local missing_cases = {
    {label = "receptor_on", mutate = function(m) m.receptor_on = nil end},
    {label = "receptor_off", mutate = function(m) m.receptor_off = nil end},
    {label = "rules", mutate = function(m) m.rules = nil end},
    {label = "rules entries", mutate = function(m)
        m.rules.default = nil
        m.rules.buttonlike_get = nil
    end},
    {label = "state.on", mutate = function(m) m.state.on = nil end},
    {label = "state.off", mutate = function(m) m.state.off = nil end},
}
for _, case in ipairs(missing_cases) do
    local m = make_mesecon({})
    case.mutate(m)
    with_global_mesecon(m, function()
        assert(Mesecons.detect(make_core()) == nil,
            "missing " .. case.label .. " must disable hooks")
    end)
end

-- rules.default alone is enough; buttonlike_get alone still works as fallback
with_global_mesecon(make_mesecon({}, {buttonlike = false}), function()
    assert(Mesecons.detect(make_core()) ~= nil,
        "rules.default without buttonlike_get must be sufficient")
end)
with_global_mesecon(make_mesecon({}, {default = false}), function()
    assert(Mesecons.detect(make_core()) ~= nil,
        "buttonlike_get without rules.default must remain supported")
end)

-- Adapter exposes receptor/effector helpers using mesecon API
local adapter_capture = {}
with_global_mesecon(make_mesecon(adapter_capture), function()
    local m = rawget(_G, "mesecon")
    local adapter = Mesecons.detect(make_core())
    assert(adapter ~= nil, "valid mesecons stub must produce adapter")
    assert(type(adapter.receptor_on) == "function")
    assert(type(adapter.receptor_off) == "function")
    assert(type(adapter.receptor_fields) == "function")
    assert(type(adapter.effector_fields) == "function")

    local receptor_fields = adapter.receptor_fields("on")
    assert(receptor_fields.receptor ~= nil)
    assert(receptor_fields.receptor.state == m.state.on)
    assert(type(receptor_fields.receptor.rules) == "function")
    assert_default_rules(receptor_fields.receptor.rules({name = "node_on"}))
    assert(adapter.receptor_fields("off").receptor.state == m.state.off)

    local action_on = function() end
    local action_off = function() end
    local effector_fields = adapter.effector_fields(action_on, action_off)
    assert(effector_fields.effector ~= nil)
    assert(type(effector_fields.effector.rules) == "function")
    assert(effector_fields.effector.action_on == action_on)
    assert(effector_fields.effector.action_off == action_off)
    assert_default_rules(effector_fields.effector.rules({name = "node_effector"}))

    local pos = {x = 2, y = 3, z = 4}
    adapter.receptor_on(pos, {name = "receptor_on_node"})
    adapter.receptor_off(pos, {name = "receptor_off_node"})
    assert(#adapter_capture.receptor_on_calls == 1, "adapter receptor_on must call mesecon")
    assert(#adapter_capture.receptor_off_calls == 1, "adapter receptor_off must call mesecon")
    local on_call = adapter_capture.receptor_on_calls[1]
    assert(on_call.pos == pos)
    assert_default_rules(on_call.rules)
    local off_call = adapter_capture.receptor_off_calls[1]
    assert(off_call.pos == pos)
    assert_default_rules(off_call.rules)
    assert(#adapter_capture.rules_nodes == 0,
        "full-cube blocks must prefer rules.default over buttonlike_get")
end)

-- Fallback uses buttonlike_get when rules.default is absent
local fallback_capture = {}
with_global_mesecon(make_mesecon(fallback_capture, {default = false}), function()
    local adapter = Mesecons.detect(make_core())
    assert(adapter ~= nil)
    local receptor_fields = adapter.receptor_fields("on")
    assert_buttonlike_rules(receptor_fields.receptor.rules({name = "node_on"}))
    local effector_fields = adapter.effector_fields(function() end, function() end)
    assert_buttonlike_rules(effector_fields.effector.rules({name = "node_effector"}))
    local pos = {x = 2, y = 3, z = 4}
    adapter.receptor_on(pos, {name = "receptor_on_node"})
    adapter.receptor_off(pos, {name = "receptor_off_node"})
    assert_buttonlike_rules(fallback_capture.receptor_on_calls[1].rules)
    assert_buttonlike_rules(fallback_capture.receptor_off_calls[1].rules)
    assert(#fallback_capture.rules_nodes == 4)
    assert(fallback_capture.rules_nodes[1].name == "node_on")
    assert(fallback_capture.rules_nodes[2].name == "node_effector")
    assert(fallback_capture.rules_nodes[3].name == "receptor_on_node")
    assert(fallback_capture.rules_nodes[4].name == "receptor_off_node")
end)

-- Failed external mesecon calls are guarded with warning logs
local guard_core = make_core()
local failing_mesecon = make_mesecon({})
failing_mesecon.receptor_on = function() error("receptor_on boom") end
failing_mesecon.receptor_off = function() error("receptor_off boom") end
with_global_mesecon(failing_mesecon, function()
    local adapter = Mesecons.detect(guard_core)
    assert(adapter ~= nil)
    local ok_on, result_on = pcall(adapter.receptor_on, {x = 1, y = 2, z = 3}, {name = "lever"})
    assert(ok_on, "adapter receptor_on must not throw")
    assert(result_on == false)
    local ok_off, result_off = pcall(adapter.receptor_off, {x = 1, y = 2, z = 3}, {name = "lever"})
    assert(ok_off, "adapter receptor_off must not throw")
    assert(result_off == false)
end)
assert(warning_count(guard_core, "receptor_on boom") >= 1,
    "receptor_on failure must log warning")
assert(warning_count(guard_core, "receptor_off boom") >= 1,
    "receptor_off failure must log warning")

local buttonlike_error_core = make_core()
local bad_buttonlike = make_mesecon({}, {default = false})
bad_buttonlike.rules.buttonlike_get = function() error("buttonlike boom") end
with_global_mesecon(bad_buttonlike, function()
    local adapter = Mesecons.detect(buttonlike_error_core)
    assert(adapter ~= nil)
    local ok_call, result_call = pcall(
        adapter.receptor_on, {x = 1, y = 2, z = 3}, {name = "lever"}
    )
    assert(ok_call and result_call == false, "buttonlike_get error must be guarded")
    local ok_rules, rules = pcall(adapter.receptor_fields("on").receptor.rules, {name = "lever"})
    assert(ok_rules and rules == nil, "buttonlike_get rules error must be guarded")
end)
assert(warning_count(buttonlike_error_core, "buttonlike boom") >= 1,
    "buttonlike_get failure must log warning")

-- Node definitions and in-game hooks with adapter present
local capture = {}
local mesecon_stub = make_mesecon(capture)
with_global_mesecon(mesecon_stub, function()
    local adapter = Mesecons.detect(make_core())
    assert(adapter ~= nil)

    local core, store, controls, blocks = make_world(adapter)
    for _, name in ipairs(ALL_NAMES) do
        assert(core.registered_nodes[name] ~= nil, "missing node definition " .. name)
    end

    local expected_receptor_state = {
        ["luantibridge:lever_off"] = mesecon_stub.state.off,
        ["luantibridge:lever_on"] = mesecon_stub.state.on,
        ["luantibridge:button_off"] = mesecon_stub.state.off,
        ["luantibridge:button_on"] = mesecon_stub.state.on,
    }
    for _, name in ipairs(RECEPTOR_NAMES) do
        local def = core.registered_nodes[name]
        assert(type(def.mesecons) == "table", name .. " missing mesecons field")
        assert(type(def.mesecons.receptor) == "table", name .. " missing receptor field")
        assert(def.mesecons.effector == nil, name .. " must not have effector")
        assert(def.mesecons.receptor.state == expected_receptor_state[name],
            name .. " receptor state mismatch")
        assert(type(def.mesecons.receptor.rules) == "function",
            name .. " receptor rules must be function")
        assert_default_rules(def.mesecons.receptor.rules({name = name}))
    end

    for _, name in ipairs(EFFECTOR_NAMES) do
        local def = core.registered_nodes[name]
        assert(type(def.mesecons) == "table", name .. " missing mesecons field")
        assert(type(def.mesecons.effector) == "table", name .. " missing effector field")
        assert(def.mesecons.receptor == nil, name .. " must not have receptor")
        assert(type(def.mesecons.effector.rules) == "function",
            name .. " effector rules must be function")
        assert(type(def.mesecons.effector.action_on) == "function",
            name .. " effector action_on must be function")
        assert(type(def.mesecons.effector.action_off) == "function",
            name .. " effector action_off must be function")
        assert_default_rules(def.mesecons.effector.rules({name = name}))
    end

    -- Lever right-click and action call receptor_on/receptor_off with new node
    local lever_pos = {x = 10, y = 64, z = 3}
    core.set_node(lever_pos, {name = "luantibridge:lever_off", param2 = 5})
    local lever_def = core.registered_nodes["luantibridge:lever_off"]
    lever_def.after_place_node(lever_pos, nil, nil, nil)
    local itemstack = {name = "hand"}
    local on_before = #capture.receptor_on_calls
    local off_before = #capture.receptor_off_calls
    lever_def.on_rightclick(lever_pos, core.get_node_or_nil(lever_pos), nil, itemstack, nil)
    assert(node_name(core, lever_pos) == "luantibridge:lever_on")
    assert(#capture.receptor_on_calls == on_before + 1, "lever on must call receptor_on")
    local on_call = capture.receptor_on_calls[#capture.receptor_on_calls]
    assert(on_call.pos.x == lever_pos.x and on_call.pos.y == lever_pos.y
        and on_call.pos.z == lever_pos.z)
    assert_default_rules(on_call.rules)
    assert(#capture.rules_nodes == 0,
        "default-rules mode must not query buttonlike_get")

    lever_def.on_rightclick(lever_pos, core.get_node_or_nil(lever_pos), nil, itemstack, nil)
    assert(node_name(core, lever_pos) == "luantibridge:lever_off")
    assert(#capture.receptor_off_calls == off_before + 1, "lever off must call receptor_off")
    local off_call = capture.receptor_off_calls[#capture.receptor_off_calls]
    assert(off_call.pos.x == lever_pos.x and off_call.pos.y == lever_pos.y
        and off_call.pos.z == lever_pos.z)
    assert_default_rules(off_call.rules)

    -- Lever command path also triggers receptor hooks
    on_before = #capture.receptor_on_calls
    assert(controls:apply_action("b_10_64_3", "on") == true)
    assert(#capture.receptor_on_calls == on_before + 1,
        "lever apply_action on must call receptor_on")
    off_before = #capture.receptor_off_calls
    assert(controls:apply_action("b_10_64_3", "off") == true)
    assert(#capture.receptor_off_calls == off_before + 1,
        "lever apply_action off must call receptor_off")

    -- Button right-click calls receptor_on, then timer off calls receptor_off
    local button_pos = {x = 3, y = 64, z = 1}
    core.set_node(button_pos, {name = "luantibridge:button_off", param2 = 2})
    local button_def = core.registered_nodes["luantibridge:button_off"]
    button_def.after_place_node(button_pos, nil, nil, nil)
    on_before = #capture.receptor_on_calls
    off_before = #capture.receptor_off_calls
    local jobs_before = #core.jobs
    button_def.on_rightclick(button_pos, core.get_node_or_nil(button_pos), nil, itemstack, nil)
    assert(node_name(core, button_pos) == "luantibridge:button_on")
    assert(#core.jobs == jobs_before + 1)
    assert(core.jobs[#core.jobs].delay == 1)
    assert(#capture.receptor_on_calls == on_before + 1,
        "button press must call receptor_on")
    assert(#capture.receptor_off_calls == off_before, "button press must not call receptor_off")
    local button_on_call = capture.receptor_on_calls[#capture.receptor_on_calls]
    assert_default_rules(button_on_call.rules)

    core.jobs[#core.jobs].fn()
    assert(node_name(core, button_pos) == "luantibridge:button_off")
    assert(#capture.receptor_off_calls == off_before + 1,
        "button timer must call receptor_off")
    local button_off_call = capture.receptor_off_calls[#capture.receptor_off_calls]
    assert_default_rules(button_off_call.rules)

    -- LBM reset of stuck button_on calls receptor_off after swap
    local lbm_pos = {x = 4, y = 64, z = 9}
    core.set_node(lbm_pos, {name = "luantibridge:button_on", param2 = 3})
    off_before = #capture.receptor_off_calls
    local lbm = core.lbms["luantibridge:refresh"]
    assert(lbm ~= nil, "refresh LBM must be registered")
    lbm.action(lbm_pos, {name = "luantibridge:button_on", param2 = 3})
    assert(node_name(core, lbm_pos) == "luantibridge:button_off")
    assert(#capture.receptor_off_calls == off_before + 1,
        "LBM button reset must call receptor_off")

    -- Effector callbacks switch lamp/blinds and update controls/store without receptor calls
    local ecore, estore, econtrols, eblocks = make_world(adapter)
    on_before = #capture.receptor_on_calls
    off_before = #capture.receptor_off_calls

    local lamp_pos = {x = 12, y = 64, z = 5}
    ecore.set_node(lamp_pos, {name = "luantibridge:lamp_off", param2 = 0})
    ecore.registered_nodes["luantibridge:lamp_off"].after_place_node(lamp_pos, nil, nil, nil)
    assert(find_entry(econtrols:snapshot(), "b_12_64_5").state == false)
    local lamp_off_effect = ecore.registered_nodes["luantibridge:lamp_off"].mesecons.effector
    lamp_off_effect.action_on(lamp_pos, ecore.get_node_or_nil(lamp_pos))
    assert(node_name(ecore, lamp_pos) == "luantibridge:lamp_on",
        "lamp effector action_on must switch lamp on")
    assert(find_entry(econtrols:snapshot(), "b_12_64_5").state == true,
        "lamp action_on must update controls snapshot")
    assert(estore:get_blocks()["b_12_64_5"].state == true,
        "lamp action_on must update store")
    local lamp_on_effect = ecore.registered_nodes["luantibridge:lamp_on"].mesecons.effector
    lamp_on_effect.action_off(lamp_pos, ecore.get_node_or_nil(lamp_pos))
    assert(node_name(ecore, lamp_pos) == "luantibridge:lamp_off",
        "lamp effector action_off must switch lamp off")
    assert(find_entry(econtrols:snapshot(), "b_12_64_5").state == false,
        "lamp action_off must update controls snapshot")
    assert(estore:get_blocks()["b_12_64_5"].state == false,
        "lamp action_off must update store")

    local blinds_pos = {x = 5, y = 64, z = -2}
    ecore.set_node(blinds_pos, {name = "luantibridge:blinds_closed", param2 = 0})
    ecore.registered_nodes["luantibridge:blinds_closed"].after_place_node(blinds_pos, nil, nil, nil)
    assert(find_entry(econtrols:snapshot(), "b_5_64_m2").state == false)
    local blinds_closed_effect = ecore.registered_nodes["luantibridge:blinds_closed"].mesecons.effector
    blinds_closed_effect.action_on(blinds_pos, ecore.get_node_or_nil(blinds_pos))
    assert(node_name(ecore, blinds_pos) == "luantibridge:blinds_open",
        "blinds effector action_on must open blinds")
    assert(find_entry(econtrols:snapshot(), "b_5_64_m2").state == true,
        "blinds action_on must update controls snapshot")
    assert(estore:get_blocks()["b_5_64_m2"].state == true,
        "blinds action_on must update store")
    local blinds_open_effect = ecore.registered_nodes["luantibridge:blinds_open"].mesecons.effector
    blinds_open_effect.action_off(blinds_pos, ecore.get_node_or_nil(blinds_pos))
    assert(node_name(ecore, blinds_pos) == "luantibridge:blinds_closed",
        "blinds effector action_off must close blinds")
    assert(find_entry(econtrols:snapshot(), "b_5_64_m2").state == false,
        "blinds action_off must update controls snapshot")
    assert(estore:get_blocks()["b_5_64_m2"].state == false,
        "blinds action_off must update store")

    assert(#capture.receptor_on_calls == on_before,
        "effector action_on must not call receptor_on")
    assert(#capture.receptor_off_calls == off_before,
        "effector action_off must not call receptor_off")
end)

-- Without mesecons detection node defs omit mesecons and blocks still work
with_global_mesecon(nil, function()
    local core = make_core()
    local store = Store.new(core)
    local controls = Controls.new(core)
    assert(Mesecons.detect(core) == nil)
    local blocks = Blocks.new(core, controls, store, "mod/luantibridge", Mesecons.detect(core))
    for _, name in ipairs(ALL_NAMES) do
        assert(core.registered_nodes[name].mesecons == nil,
            name .. " must have no mesecons field without adapter")
    end
    local pos = {x = 1, y = 64, z = 1}
    core.set_node(pos, {name = "luantibridge:lever_off", param2 = 0})
    local def = core.registered_nodes["luantibridge:lever_off"]
    def.after_place_node(pos, nil, nil, nil)
    local itemstack = {name = "hand"}
    def.on_rightclick(pos, core.get_node_or_nil(pos), nil, itemstack, nil)
    assert(node_name(core, pos) == "luantibridge:lever_on",
        "blocks must still toggle without mesecons")
    assert(find_entry(controls:snapshot(), "b_1_64_1").state == true)
end)

-- init.lua loads mesecons.lua, detects adapter, and passes it to Blocks.new
with_global_mesecon(make_mesecon({}), function()
    local init_core = Stub.new()
    init_core.registered_nodes = {}
    init_core.register_node = function(name, def)
        init_core.registered_nodes[name] = def
    end
    init_core.lbms = {}
    init_core.register_lbm = function(def)
        init_core.lbms[def.name] = def
    end
    init_core.get_modpath = function(name)
        if name == "mesecons" then
            return "/mods/mesecons"
        end
        return "mod/luantibridge"
    end
    rawset(_G, "core", init_core)
    rawset(_G, "luantibridge", nil)
    dofile("mod/luantibridge/init.lua")
    local lever_def = init_core.registered_nodes["luantibridge:lever_off"]
    assert(lever_def ~= nil and lever_def.mesecons ~= nil and lever_def.mesecons.receptor ~= nil,
        "init must pass detected mesecons adapter to Blocks.new")
    local lamp_def = init_core.registered_nodes["luantibridge:lamp_off"]
    assert(lamp_def ~= nil and lamp_def.mesecons ~= nil and lamp_def.mesecons.effector ~= nil,
        "init must register effector fields when mesecons detected")
end)
