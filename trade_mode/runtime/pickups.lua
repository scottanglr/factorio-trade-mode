-- Index pickup tiles, including long-handed inserters. Only topology changes
-- need a spatial lookup. Private foreign sources need protection too.
local state = require("trade_mode.runtime.state")
local pickups = {}
local audit_period = 600

local function tile(surface, x, y)
  return surface .. "/" .. math.floor(x) .. "/" .. math.floor(y)
end

local function remove(index, id)
  local key = index.keys[id]
  if not key then return end
  local bucket = index.tiles[key]
  bucket[id] = nil
  if not next(bucket) then index.tiles[key] = nil end
  index.keys[id] = nil
  index.audit[id % audit_period][id] = nil
  index.dirty[id] = nil
end

local function track(index, arm)
  local id, pos = arm.unit_number, arm.pickup_position
  local key = tile(arm.surface.index, pos.x, pos.y)
  if index.keys[id] ~= key then
    remove(index, id)
    index.keys[id] = key
    index.tiles[key] = index.tiles[key] or {}
    index.tiles[key][id] = arm
    local slot = id % audit_period
    index.audit[slot] = index.audit[slot] or {}
    index.audit[slot][id] = arm
  end
  index.dirty[id] = arm
end

local function wake(index, entity)
  local box, surface = entity.bounding_box, entity.surface.index
  for x = math.floor(box.left_top.x), math.floor(box.right_bottom.x) do
    for y = math.floor(box.left_top.y), math.floor(box.right_bottom.y) do
      local bucket = index.tiles[tile(surface, x, y)]
      if bucket then
        for id, arm in pairs(bucket) do index.dirty[id] = arm end
      end
    end
  end
end

function pickups.changed(entity)
  local index = state.runtime().pickup_index
  if not index or not entity or not entity.valid then return end
  if entity.type == "inserter" then
    track(index, entity)
  elseif entity.type == "cargo-wagon" then
    index.wagons[entity.unit_number] = {entity = entity}
  elseif entity.type == "container" then
    wake(index, entity)
  end
end

local function rebuild(runtime)
  local index = {keys={}, tiles={}, audit={}, dirty={}, wagons={}}
  runtime.pickup_index = index
  for _, record in pairs(runtime.inserters) do
    if record.entity.valid then track(index, record.entity) end
  end
  for _, surface in pairs(game.surfaces) do
    for _, wagon in pairs(surface.find_entities_filtered{type="cargo-wagon"}) do
      index.wagons[wagon.unit_number] = {entity=wagon}
    end
  end
  return index
end

function pickups.pending(runtime, tick)
  local index = runtime.pickup_index or rebuild(runtime)
  -- Covers script changes that raised no build, rotate or teleport event.
  -- Spread these checks over ten seconds instead of scanning the factory.
  local bucket = index.audit[tick % audit_period]
  if bucket then
    for id, arm in pairs(bucket) do
      if arm.valid then track(index, arm) else remove(index, id) end
    end
  end
  -- Manual trains can stop without changing train state. Check speed only
  -- while moving and wake pickup tiles once at each new stationary position.
  for id, record in pairs(index.wagons) do
    local wagon = record.entity
    if not wagon.valid then
      index.wagons[id] = nil
    elseif wagon.speed ~= 0 then
      record.x = nil
    else
      local p = wagon.position
      if record.x ~= p.x or record.y ~= p.y or record.surface ~= wagon.surface.index then
        record.x, record.y, record.surface = p.x, p.y, wagon.surface.index
        wake(index, wagon)
      end
    end
  end
  local pending = index.dirty
  index.dirty = {}
  return pending
end

return pickups
