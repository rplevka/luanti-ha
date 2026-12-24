-- Persistent world state for the mqttbridge Luanti mod.

local M = {}

local UUID_PATTERN = "^[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]"
    .. "%-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]"
    .. "%-4[0-9a-f][0-9a-f][0-9a-f]"
    .. "%-[89ab][0-9a-f][0-9a-f][0-9a-f]"
    .. "%-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]$"

local function hex_only(value)
    local filtered = tostring(value or ""):lower():gsub("[^0-9a-f]", "")
    return filtered
end

local function hex_encode(text)
    local encoded = tostring(text or ""):gsub(".", function(char)
        return string.format("%02x", char:byte())
    end)
    return encoded
end

local function digest_hex(core, seed)
    local ok, digest = pcall(core.sha256, seed)
    if not ok or digest == nil then
        return ""
    end
    return hex_only(digest)
end

local function normalize_hex(core, seed)
    local hex = digest_hex(core, seed)
    if #hex < 32 then
        local extra_seed = seed .. ":" .. tostring(math.random()) .. ":" .. tostring(core.get_us_time())
        hex = hex .. digest_hex(core, extra_seed)
    end
    if #hex < 32 then
        hex = hex .. hex_encode(seed)
    end
    return hex:sub(1, 32)
end

function M.make_uuid(core)
    local seed = tostring(core.get_us_time()) .. tostring(os.time()) .. tostring(math.random())
    local hex = normalize_hex(core, seed)
    local variant_index = ((tonumber(hex:sub(17, 17), 16) or 0) % 4) + 1
    local variant = string.sub("89ab", variant_index, variant_index)
    hex = hex:sub(1, 12) .. "4" .. hex:sub(14, 16) .. variant .. hex:sub(18, 32)
    return hex:sub(1, 8)
        .. "-"
        .. hex:sub(9, 12)
        .. "-"
        .. hex:sub(13, 16)
        .. "-"
        .. hex:sub(17, 20)
        .. "-"
        .. hex:sub(21, 32)
end

local Store = {}
Store.__index = Store

local function read_world_uuid_override(core)
    if type(core.get_worldpath) ~= "function" then
        return nil
    end
    local ok, worldpath = pcall(core.get_worldpath)
    if not ok or type(worldpath) ~= "string" or worldpath == "" then
        return nil
    end
    local sep = rawget(_G, "DIR_DELIM") or "/"
    local file = io.open(worldpath .. sep .. "world.mt", "r")
    if file == nil then
        return nil
    end
    local content = file:read("*a")
    file:close()
    if type(content) ~= "string" then
        return nil
    end
    for line in content:gmatch("[^\r\n]+") do
        local key, value = line:match("^%s*([%w%._%-]+)%s*=%s*(.-)%s*$")
        if key == "mqttbridge.world_uuid" and type(value) == "string" then
            value = value:gsub('^"', ""):gsub('"$', "")
            if value:match(UUID_PATTERN) then
                return value
            end
        end
    end
    return nil
end

function M.new(core)
    local self = setmetatable({
        core = core,
        storage = core.get_mod_storage(),
    }, Store)
    return self
end

function Store:get_uuid()
    local existing = self.storage:get_string("uuid")
    -- A valid world.mt override is authoritative while present. This lets an
    -- existing world migrate even if the new mod already generated a UUID.
    local override = read_world_uuid_override(self.core)
    if override ~= nil then
        if existing ~= override then
            self.storage:set_string("uuid", override)
        end
        return override
    end
    if type(existing) == "string" and existing:match(UUID_PATTERN) then
        return existing
    end
    local uuid = M.make_uuid(self.core)
    self.storage:set_string("uuid", uuid)
    return uuid
end

function Store:reset_uuid()
    local old_uuid = self:get_uuid()
    local new_uuid = M.make_uuid(self.core)
    local attempts = 0
    while new_uuid == old_uuid and attempts < 16 do
        new_uuid = M.make_uuid(self.core)
        attempts = attempts + 1
    end
    self.storage:set_string("uuid", new_uuid)
    return old_uuid, new_uuid
end

function Store:get_blocks()
    local raw = self.storage:get_string("blocks")
    if type(raw) ~= "string" or raw == "" then
        return {}
    end
    local ok, decoded = pcall(self.core.deserialize, raw)
    if not ok or type(decoded) ~= "table" then
        return {}
    end
    local blocks = {}
    for control_id, entry in pairs(decoded) do
        if type(control_id) == "string" and type(entry) == "table" then
            blocks[control_id] = {kind = entry.kind, state = entry.state}
        end
    end
    return blocks
end

function Store:_write_blocks(blocks)
    local ok, encoded = pcall(self.core.serialize, blocks)
    if not ok or type(encoded) ~= "string" then
        return false
    end
    self.storage:set_string("blocks", encoded)
    return true
end

function Store:set_block(control_id, kind, state)
    local blocks = self:get_blocks()
    blocks[control_id] = {kind = kind, state = state}
    return self:_write_blocks(blocks)
end

function Store:set_block_state(control_id, state)
    local blocks = self:get_blocks()
    local entry = blocks[control_id]
    if type(entry) ~= "table" then
        return false
    end
    entry.state = state
    self:_write_blocks(blocks)
    return true
end

function Store:remove_block(control_id)
    local blocks = self:get_blocks()
    if blocks[control_id] == nil then
        return false
    end
    blocks[control_id] = nil
    self:_write_blocks(blocks)
    return true
end

return M
