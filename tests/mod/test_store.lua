local Stub = dofile("tests/mod/stub_core.lua")
local Store = dofile("mod/mqttbridge/store.lua")

local UUID_PATTERN = "^[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]"
    .. "%-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]"
    .. "%-4[0-9a-f][0-9a-f][0-9a-f]"
    .. "%-[89ab][0-9a-f][0-9a-f][0-9a-f]"
    .. "%-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]$"

local function assert_uuid(value, label)
    assert(type(value) == "string", label .. ": UUID must be a string")
    assert(#value == 36, label .. ": UUID length must be 36, got " .. #value)
    assert(value:match(UUID_PATTERN) ~= nil, label .. ": invalid UUID " .. tostring(value))
end

-- UUID generation format and change per call
local core = Stub.new()
local made = Store.make_uuid(core)
assert_uuid(made, "make_uuid")
assert(Store.make_uuid(core) ~= made, "make_uuid must change between calls")

-- get_uuid persists and is shared across Store instances
local store1 = Store.new(core)
local id1 = store1:get_uuid()
assert_uuid(id1, "get_uuid")
local store2 = Store.new(core)
assert(store2:get_uuid() == id1, "stored UUID must persist across Store instances")
assert(core.storage.uuid == id1, "UUID must be persisted in mod storage")

-- empty storage generates a different UUID
local fresh_core = Stub.new()
local other = Store.new(fresh_core):get_uuid()
assert_uuid(other, "fresh get_uuid")
assert(other ~= id1, "empty storage UUID must differ")
assert(fresh_core.storage.uuid == other)

local cleared_core = Stub.new()
local first = Store.new(cleared_core):get_uuid()
cleared_core.storage.uuid = nil
local second = Store.new(cleared_core):get_uuid()
assert_uuid(second, "regenerated get_uuid")
assert(second ~= first, "cleared storage must generate a new UUID")

-- reset_uuid returns old and new values and persists the new one
local old, new = store1:reset_uuid()
assert(old == id1, "reset_uuid must return the previous UUID")
assert_uuid(new, "reset_uuid new")
assert(new ~= old, "reset_uuid must return different UUIDs")
assert(store1:get_uuid() == new, "reset_uuid must persist the new UUID")
assert(core.storage.uuid == new, "storage must contain the reset UUID")

-- Block registry persists across Store instances
local blocks_core = Stub.new()
local store = Store.new(blocks_core)
assert(type(store:get_blocks()) == "table")
assert(next(store:get_blocks()) == nil, "fresh block registry must be empty")

store:set_block("b_1_2_m3", "lever", true)
local blocks = store:get_blocks()
assert(type(blocks["b_1_2_m3"]) == "table", "block entry must be stored")
assert(blocks["b_1_2_m3"].kind == "lever")
assert(blocks["b_1_2_m3"].state == true)

assert(store:set_block_state("b_1_2_m3", false) == true, "set_block_state must update existing block")
local persisted = Store.new(blocks_core)
assert(persisted:get_blocks()["b_1_2_m3"].state == false, "block state must persist")

store:set_block("b_4_5_6", "lamp", false)
local copy = store:get_blocks()
copy["b_4_5_6"].state = true
copy["b_fake"] = {kind = "lever", state = true}
local fresh = Store.new(blocks_core):get_blocks()
assert(fresh["b_4_5_6"].state == false, "get_blocks must return an independent copy")
assert(fresh["b_fake"] == nil, "mutating returned blocks must not affect storage")

store:set_block("b_4_5_6", "button", true)
local updated = store:get_blocks()["b_4_5_6"]
assert(updated.kind == "button" and updated.state == true, "set_block must update existing entries")

assert(store:set_block_state("missing", true) == false, "set_block_state must reject missing blocks")
assert(store:get_blocks()["missing"] == nil)

store:remove_block("b_1_2_m3")
assert(store:get_blocks()["b_1_2_m3"] == nil, "remove_block must delete entry")
assert(Store.new(blocks_core):get_blocks()["b_1_2_m3"] == nil, "removal must persist")
assert(store:remove_block("missing") == false, "remove_block must report missing blocks")

-- Corrupt serialized blocks fall back to an empty table
local corrupt_core = Stub.new()
corrupt_core.storage.blocks = "this is not lua {{{"
local corrupt_store = Store.new(corrupt_core)
local recovered = corrupt_store:get_blocks()
assert(type(recovered) == "table" and next(recovered) == nil, "corrupt blocks must fall back to empty table")

corrupt_core.storage.blocks = "5"
assert(next(corrupt_store:get_blocks()) == nil, "non-table deserialized blocks must fall back to empty table")

corrupt_store:set_block("b_1_1_1", "lever", false)
assert(corrupt_store:get_blocks()["b_1_1_1"].state == false, "store must work after corrupt storage")

-- One-time UUID migration from world.mt survives rename, then reset wins
local migrate_dir = "/tmp/mqttbridge-test-migrate"
os.execute("mkdir -p '" .. migrate_dir .. "'")
local world_mt = io.open(migrate_dir .. "/world.mt", "w")
world_mt:write("gameid = minetest\nmqttbridge.world_uuid = 805593d3-3a00-4e81-b984-c8d7a9493ed5\n")
world_mt:close()
local migrate_core = Stub.new()
migrate_core.storage.uuid = "11111111-1111-4111-8111-111111111111"
migrate_core.get_worldpath = function()
    return migrate_dir
end
local migrate_store = Store.new(migrate_core)
assert(migrate_store:get_uuid() == "805593d3-3a00-4e81-b984-c8d7a9493ed5",
    "world.mt UUID override must replace an already generated UUID")
assert(migrate_core.storage.uuid == "805593d3-3a00-4e81-b984-c8d7a9493ed5",
    "migrated UUID must persist in new mod storage")
os.remove(migrate_dir .. "/world.mt")
local migrate_old, migrate_new = migrate_store:reset_uuid()
assert(migrate_old == "805593d3-3a00-4e81-b984-c8d7a9493ed5")
assert_uuid(migrate_new, "migrated reset UUID")
assert(migrate_new ~= migrate_old)
assert(Store.new(migrate_core):get_uuid() == migrate_new,
    "stored UUID must be used after removing the world.mt override")
