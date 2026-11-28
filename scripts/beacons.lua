-- Beacons for a whole scan at once.
--
-- sw-rates-lib finds the beacons on a building (util.collect_beacons) with two area searches per
-- building (beacons, beacon ghosts) and reads each beacon's modules again for every building it
-- reaches: about half the scan on a large base with beacons. During a scan, model.scan swaps in
-- beacons.collect: every beacon on the surface is read once into a grid by the area it supplies,
-- and each building looks up the cells it covers. The answer is the library's: the same beacons
-- in range (same search area and range test), the same modules, cleaned up by the library.

local cutil = require("__sw-rates-lib__.scripts.configuration-util")

local beacons = {}

--- Grid cell size in tiles.
local CELL = 16

local all_module_effects = { "consumption", "speed", "productivity", "pollution", "quality" }
local positive_module_effect = { consumption = false, speed = true, productivity = true, pollution = false, quality = true }

--- Whether any module could go in both the building and the beacon (the library's is_beacon_compatible).
---@param entity LuaEntityPrototype
---@param beacon LuaEntityPrototype
local function is_beacon_compatible(entity, beacon)
    local cats_e, cats_b = entity.allowed_module_categories, beacon.allowed_module_categories
    local fx_e, fx_b = entity.allowed_effects or {}, beacon.allowed_effects or {}
    local forbidden = {}
    for _, p in ipairs(all_module_effects) do
        if (not fx_e[p] or not fx_b[p]) then
            forbidden[#forbidden + 1] = p
        end
    end
    for _, module in pairs(prototypes.get_item_filtered { { filter = "type", type = "module" } }) do
        local c = module.category
        if ((not cats_e or cats_e[c]) and (not cats_b or cats_b[c])) then
            local allowed = true
            for _, p in ipairs(forbidden) do
                local x = module.module_effects and module.module_effects[p] or 0
                if (positive_module_effect[p] and x > 0 or not positive_module_effect[p] and x < 0) then
                    allowed = false
                    break
                end
            end
            if (allowed) then
                return true
            end
        end
    end
    return false
end

local range_cache = {} ---@type table<string, number>

--- The furthest a compatible beacon of any quality reaches (the library's get_max_beacon_range_for_entity).
---@param prototype LuaEntityPrototype
local function max_range(prototype)
    local r = range_cache[prototype.name]
    if (r) then
        return r
    end
    local list = {}
    for _, b in pairs(prototypes.get_entity_filtered { { filter = "type", type = "beacon" } }) do
        local m = 0
        for _, q in pairs(prototypes.quality) do
            m = math.max(m, b.get_supply_area_distance(q))
        end
        list[#list + 1] = { beacon = b, range = m }
    end
    table.sort(list, function(a, b) return a.range > b.range end)
    r = 0
    for _, e in ipairs(list) do
        if (is_beacon_compatible(prototype, e.beacon)) then
            r = e.range
            break
        end
    end
    range_cache[prototype.name] = r
    return r
end

local function collide(a, b)
    return a.left_top.x <= b.right_bottom.x and b.left_top.x <= a.right_bottom.x
        and a.left_top.y <= b.right_bottom.y and b.left_top.y <= a.right_bottom.y
end

local function cell_key(cx, cy)
    return (cx + 1048576) * 2097152 + (cy + 1048576)
end

---@class BCE.BeaconIndex
---@field list { box: BoundingBox, supply: BoundingBox, prototype: LuaEntityPrototype, quality: LuaQualityPrototype, modules: table[] }[]
---@field grid table<number, integer[]>
---@field surface_index integer

--- Every beacon and beacon ghost on the surface, any force (as the library searches), read once.
---@param surface LuaSurface
---@return BCE.BeaconIndex
function beacons.index(surface)
    local found = surface.find_entities_filtered { type = "beacon" }
    for _, g in ipairs(surface.find_entities_filtered { type = "entity-ghost", ghost_type = "beacon" }) do
        found[#found + 1] = g
    end
    local list, grid = {}, {}
    for _, b in ipairs(found) do
        local data = cutil.get_useful_entity_data(b, true)
        if (data) then
            local box = b.bounding_box
            local d = data.entity.get_supply_area_distance(data.quality)
            local supply = {
                left_top = { x = box.left_top.x - d, y = box.left_top.y - d },
                right_bottom = { x = box.right_bottom.x + d, y = box.right_bottom.y + d },
            }
            local map, modules = {}, {}
            for _, m in pairs(cutil.collect_modules(b, true)) do
                local key = m.module.name .. "/" .. m.quality.name
                local e = map[key]
                if (not e) then
                    e = { module = m.module, quality = m.quality, count = 0 }
                    map[key] = e
                    modules[#modules + 1] = e
                end
                e.count = e.count + 1
            end
            cutil.sort_modules(modules)
            list[#list + 1] = { box = box, supply = supply, prototype = data.entity, quality = data.quality, modules = modules }
            local n = #list
            for cx = math.floor(supply.left_top.x / CELL), math.floor(supply.right_bottom.x / CELL) do
                for cy = math.floor(supply.left_top.y / CELL), math.floor(supply.right_bottom.y / CELL) do
                    local k = cell_key(cx, cy)
                    local cell = grid[k]
                    if (not cell) then
                        cell = {}
                        grid[k] = cell
                    end
                    cell[#cell + 1] = n
                end
            end
        end
    end
    return { list = list, grid = grid, surface_index = surface.index }
end

--- The library's util.collect_beacons(entity, use_ghosts), from an index of the entity's surface.
---@param index BCE.BeaconIndex
---@param entity LuaEntity
---@param use_ghosts boolean
---@return Rates.Configuration.Beacon[]
function beacons.collect(index, entity, use_ghosts)
    local prototype = cutil.get_useful_entity_data(entity, use_ghosts).entity
    local receiver = prototype.effect_receiver
    if (receiver and not receiver.uses_beacon_effects) then
        return {}
    end
    local bbox = entity.bounding_box
    local dist = max_range(prototype) + 1
    local search = {
        left_top = { x = bbox.left_top.x - dist, y = bbox.left_top.y - dist },
        right_bottom = { x = bbox.right_bottom.x + dist, y = bbox.right_bottom.y + dist },
    }
    local list, grid = index.list, index.grid
    local hits, seen = {}, {}
    for cx = math.floor(bbox.left_top.x / CELL), math.floor(bbox.right_bottom.x / CELL) do
        for cy = math.floor(bbox.left_top.y / CELL), math.floor(bbox.right_bottom.y / CELL) do
            for _, n in ipairs(grid[cell_key(cx, cy)] or {}) do
                if (not seen[n]) then
                    seen[n] = true
                    local b = list[n]
                    -- in the library's search area, and supplying the building
                    if (collide(search, b.box) and collide(b.supply, bbox)) then
                        hits[#hits + 1] = n
                    end
                end
            end
        end
    end
    if (not hits[1]) then
        return cutil.cleanup_beacons({})
    end
    table.sort(hits)
    local result = {}
    for _, n in ipairs(hits) do
        local b = list[n]
        result[#result + 1] = { beacon = b.prototype, quality = b.quality, count = 1, per_beacon_modules = b.modules }
    end
    return cutil.cleanup_beacons(result)
end

--- Whether the library is a version this copies (0.5.x): another one may find beacons differently.
local function known_library()
    local v = script.active_mods["sw-rates-lib"]
    return v ~= nil and v:match("^0%.5%.") ~= nil and type(cutil.collect_beacons) == "function"
end

--- Runs fn with the library's collect_beacons answered from an index of the surface; puts the
--- library's own back afterwards, also on an error. With a library version this doesn't know,
--- just runs fn.
---@param surface LuaSurface
---@param fn fun()
function beacons.with_index(surface, fn)
    if (not known_library()) then
        fn()
        return
    end
    local index = beacons.index(surface)
    local original = cutil.collect_beacons
    cutil.collect_beacons = function(entity, use_ghosts)
        if (entity.surface_index ~= index.surface_index) then
            return original(entity, use_ghosts)
        end
        return beacons.collect(index, entity, use_ghosts)
    end
    local ok, err = pcall(fn)
    cutil.collect_beacons = original
    if (not ok) then
        error(err, 0)
    end
end

return beacons
