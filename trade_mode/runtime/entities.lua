local constants = require("trade_mode.runtime.constants")
local format = require("trade_mode.runtime.format")
local ledger = require("trade_mode.core.ledger")
local orders = require("trade_mode.core.orders")
local pricing = require("trade_mode.core.pricing")
local runtime_state = require("trade_mode.runtime.state")
local util = require("trade_mode.core.util")

local entities = {}

local function is_trade_box(entity)
  return entity and entity.valid and entity.name == constants.entity_name
end

local function is_inserter(entity)
  return entity and entity.valid and entity.type == "inserter"
end

local function box_key(entity_or_id)
  if type(entity_or_id) == "table" then
    return util.id_key(entity_or_id.unit_number)
  end
  return util.id_key(entity_or_id)
end

local function inserter_key(entity_or_id)
  if type(entity_or_id) == "table" then
    return util.id_key(entity_or_id.unit_number)
  end
  return util.id_key(entity_or_id)
end

local function track_destruction(record, entity, runtime, kind, id)
  if not record.destroy_registration then
    local registration = script.register_on_object_destroyed(entity)
    record.destroy_registration = registration
    runtime.tracked_destructions[registration] = {kind = kind, id = id}
  end
end

local function ensure_box_record(entity)
  local runtime = runtime_state.runtime()
  local key = box_key(entity)
  local record = runtime.trade_boxes[key]
  if record == nil then
    record = {
      box_id = key,
      entity = entity,
      tracked_item_count = 0,
      last_known_item_name = nil,
      synced_filter_item_name = nil,
    }
    runtime.trade_boxes[key] = record
  end

  record.entity = entity
  track_destruction(record, entity, runtime, "box", key)
  return record
end

local function ensure_inserter_record(entity)
  local runtime = runtime_state.runtime()
  local key = inserter_key(entity)
  local record = runtime.inserters[key]
  if record == nil then
    record = {
      inserter_id = key,
      entity = entity,
      owner_player_index = nil,
      pending_box_id = nil,
      pending_item_name = nil,
      pending_count = 0,
      pending_unit_price = nil,
      last_seen_tick = 0,
      min_unit_price = nil,
      natural_stack_size = 1,
      original_stack_override = entity.inserter_stack_size_override,
    }
    runtime.inserters[key] = record
  end

  record.pending_count = record.pending_count or 0
  record.last_seen_tick = record.last_seen_tick or 0
  record.natural_stack_size = record.natural_stack_size or 1
  if record.min_unit_price ~= nil and not util.is_positive_integer(record.min_unit_price) then
    record.min_unit_price = nil
  end
  if record.pending_unit_price ~= nil and not util.is_positive_integer(record.pending_unit_price) then
    record.pending_unit_price = nil
  end

  record.entity = entity
  track_destruction(record, entity, runtime, "inserter", key)
  if entity.last_user and entity.last_user.valid then
    record.owner_player_index = entity.last_user.index
  end
  local previous_override = entity.inserter_stack_size_override
  entity.inserter_stack_size_override = 0
  local target_pickup_count = entity.inserter_target_pickup_count
  entity.inserter_stack_size_override = previous_override
  if util.is_positive_integer(target_pickup_count) then
    record.natural_stack_size = math.max(record.natural_stack_size, target_pickup_count)
  end
  return record
end

local function lookup_inserter_record(entity_or_id)
  local runtime = runtime_state.runtime()
  if type(entity_or_id) == "table" then
    if entity_or_id.inserter_id ~= nil then
      local key = util.id_key(entity_or_id.inserter_id)
      return runtime.inserters[key] or entity_or_id
    end
    if not entity_or_id.valid or not entity_or_id.unit_number then
      return nil
    end
    return ensure_inserter_record(entity_or_id)
  end

  return runtime.inserters[inserter_key(entity_or_id)]
end

local function box_inventory(entity)
  return entity.get_inventory(defines.inventory.chest)
end

local function position_in_area(position, area)
  if not area then
    return true
  end

  local left_top = area.left_top or area[1]
  local right_bottom = area.right_bottom or area[2]
  if not left_top or not right_bottom then
    return true
  end

  local left_x = left_top.x or left_top[1]
  local left_y = left_top.y or left_top[2]
  local right_x = right_bottom.x or right_bottom[1]
  local right_y = right_bottom.y or right_bottom[2]
  if left_x == nil or left_y == nil or right_x == nil or right_y == nil then
    return true
  end

  local min_x = math.min(left_x, right_x)
  local max_x = math.max(left_x, right_x)
  local min_y = math.min(left_y, right_y)
  local max_y = math.max(left_y, right_y)
  return position.x >= min_x and position.x <= max_x and position.y >= min_y and position.y <= max_y
end

local function destroy_tags_for_box(box_id)
  local runtime = runtime_state.runtime()
  local tags = runtime.market_tags[box_id]
  if tags == nil then
    return
  end

  for _, tag in pairs(tags) do
    if tag.valid then
      tag.destroy()
    end
  end
  runtime.market_tags[box_id] = nil
end

local function should_show_tags()
  return settings.global[constants.setting_enable_chart_tags].value
end

function entities.refresh_tags_for_box(box_id)
  local root = runtime_state.root()
  local record = root.runtime.trade_boxes[box_id]
  local order = orders.get_by_box_id(root.orders, box_id)
  if not record or not record.entity.valid or not order or order.status ~= "active" or not should_show_tags() then
    destroy_tags_for_box(box_id)
    return
  end

  destroy_tags_for_box(box_id)
  local tags = {}
  local buyer_player = game.get_player(order.buyer_id)
  local force = record.entity.force
  local tag_spec = {
    position = record.entity.position,
    icon = {type = "item", name = order.item_name},
    text = tostring(order.unit_price),
  }
  if buyer_player and buyer_player.valid then
    tag_spec.last_user = buyer_player
  end
  tags[force.name] = force.add_chart_tag(record.entity.surface, tag_spec)
  root.runtime.market_tags[box_id] = tags
end

function entities.refresh_all_tags()
  for box_id in pairs(runtime_state.runtime().trade_boxes) do
    entities.refresh_tags_for_box(box_id)
  end
end

function entities.refresh_tags_in_area(surface_index, force_name, area)
  for box_id, record in pairs(runtime_state.runtime().trade_boxes) do
    local entity = record.entity
    if
      entity and
      entity.valid and
      entity.surface.index == surface_index and
      entity.force.name == force_name and
      position_in_area(entity.position, area)
    then
      entities.refresh_tags_for_box(box_id)
    end
  end
end

function entities.stack_signature(stack)
  local function optional_property(name)
    local ok, value = pcall(function() return stack[name] end)
    if ok then return value end
  end
  return helpers.table_to_json({name=stack.name, quality=stack.quality.name,
    ammo=optional_property("ammo"), durability=optional_property("durability"), health=stack.health,
    tags=stack.is_item_with_tags and stack.tags or nil})
end

function entities.matches_order_item(stack, item_name)
  return stack.valid_for_read and stack.name == item_name and stack.quality.name == "normal"
end

function entities.snapshot_box_inventory(record)
  local counts = {}
  if record.entity.valid then
    local inventory = box_inventory(record.entity)
    for slot = 1, #inventory do
      local stack = inventory[slot]
      if stack.valid_for_read then
        local key = entities.stack_signature(stack)
        counts[key] = (counts[key] or 0) + stack.count
      end
    end
  end
  record.inventory_baseline = counts
end

function entities.register_trade_box(entity)
  if not is_trade_box(entity) or not entity.unit_number then
    return nil
  end

  local record = ensure_box_record(entity)
  local existing_order = orders.get_by_box_id(runtime_state.root().orders, record.box_id)
  if existing_order and not prototypes.item[existing_order.item_name] then
    orders.cancel_order(runtime_state.root().orders, existing_order.id, game.tick)
  end
  entities.sync_box_filters(record.box_id)
  local order = orders.get_by_box_id(runtime_state.root().orders, record.box_id)
  if order and record.last_known_item_name ~= order.item_name then
    record.last_known_item_name = order.item_name
    record.tracked_item_count = box_inventory(entity).get_item_count(order.item_name)
  elseif not order then
    record.last_known_item_name = nil
    record.tracked_item_count = 0
  end
  entities.refresh_tags_for_box(record.box_id)
  if not record.inventory_baseline then entities.snapshot_box_inventory(record) end
  return record
end

function entities.unregister_trade_box(entity_or_id)
  local key = box_key(entity_or_id)
  local runtime = runtime_state.runtime()
  local record = runtime.trade_boxes[key]
  if record then
    entities.release_trade_box_budget(record)
    if record.destroy_registration then
      runtime.tracked_destructions[record.destroy_registration] = nil
    end
  end
  local order = orders.get_by_box_id(runtime_state.root().orders, key)
  if order and order.status ~= "cancelled" then
    orders.cancel_order(runtime_state.root().orders, order.id, game.tick)
  end
  destroy_tags_for_box(key)
  runtime.trade_boxes[key] = nil
  runtime.manual_insertions[key] = nil
end

function entities.register_inserter(entity)
  if not is_inserter(entity) or not entity.unit_number then
    return nil
  end
  return ensure_inserter_record(entity)
end

function entities.unregister_inserter(id)
  local runtime = runtime_state.runtime()
  local record = runtime.inserters[id]
  if record then
    local box = runtime.trade_boxes[record.budget_box_id]
    if box then
      box.budget_inserters[id] = nil
    end
    if record.destroy_registration then
      runtime.tracked_destructions[record.destroy_registration] = nil
    end
    runtime.inserters[id] = nil
  end
end

function entities.prune_invalid_records()
  local runtime = runtime_state.runtime()
  for id, record in pairs(runtime.trade_boxes) do
    if not record.entity or not record.entity.valid then
      entities.unregister_trade_box(id)
    end
  end
  for id, record in pairs(runtime.inserters) do
    if not record.entity or not record.entity.valid then
      entities.unregister_inserter(id)
    end
  end
end

function entities.clear_inserter_pending(record_or_entity)
  local record = lookup_inserter_record(record_or_entity)
  if not record then
    return
  end
  record.pending_box_id = nil
  record.pending_item_name = nil
  record.pending_count = 0
  record.pending_unit_price = nil
  record.last_seen_tick = 0
end

function entities.inserter_min_unit_price(record_or_entity)
  local record = lookup_inserter_record(record_or_entity)
  if not record then
    return nil
  end
  return record.min_unit_price
end

function entities.set_inserter_min_price(record_or_entity, min_unit_price)
  local record = lookup_inserter_record(record_or_entity)
  if not record then
    return {
      ok = false,
      error = "inserter_not_found",
    }
  end

  if min_unit_price ~= nil then
    pricing.validate_unit_price(min_unit_price)
  end
  record.min_unit_price = min_unit_price
  return {
    ok = true,
    record = record,
  }
end

local function inserters_near_box(entity, distance)
  local position = entity.position
  return entity.surface.find_entities_filtered({
    area = {
      {position.x - distance, position.y - distance},
      {position.x + distance, position.y + distance},
    },
    type = "inserter",
  })
end

local function drops_into_box(inserter, box, position)
  if inserter.drop_target == box then
    return true
  end
  local drop_position = inserter.drop_position
  return math.abs(drop_position.x - position.x) <= 0.6
    and math.abs(drop_position.y - position.y) <= 0.6
end

function entities.find_nearby_inserter_records(box_record)
  local entity = box_record.entity
  if not entity.valid then
    return {}
  end

  local results = {}
  local position = entity.position
  for _, inserter in ipairs(inserters_near_box(entity, 2)) do
    if drops_into_box(inserter, entity, position) then
      results[#results + 1] = ensure_inserter_record(inserter)
    end
  end

  table.sort(results, function(left, right)
    return left.inserter_id < right.inserter_id
  end)
  return results
end

function entities.find_trade_box_records_near_inserter(inserter)
  if not is_inserter(inserter) then
    return {}
  end

  local results = {}
  local area = {
    {inserter.position.x - 2, inserter.position.y - 2},
    {inserter.position.x + 2, inserter.position.y + 2},
  }
  local found = inserter.surface.find_entities_filtered({area = area, name = constants.entity_name})
  for _, box in ipairs(found) do
    local targets_box = inserter.drop_target == box
    local drop_position = inserter.drop_position
    if not targets_box then
      targets_box =
        math.abs(drop_position.x - box.position.x) <= 0.6 and
        math.abs(drop_position.y - box.position.y) <= 0.6
    end

    if targets_box then
      results[#results + 1] = ensure_box_record(box)
    end
  end

  table.sort(results, function(left, right)
    return left.box_id < right.box_id
  end)
  return results
end

function entities.find_trade_box_records_in_inserter_area(inserter)
  if not is_inserter(inserter) then
    return {}
  end

  -- Reconfiguration events need a broader wake-up than the current drop target:
  -- boxes that were previously affected by this inserter may no longer be the
  -- active target after a rotate/flip, but they still need one reconcile pass to
  -- release stale budget/disabled state.
  local results = {}
  local area = {
    {inserter.position.x - 2, inserter.position.y - 2},
    {inserter.position.x + 2, inserter.position.y + 2},
  }
  local found = inserter.surface.find_entities_filtered({area = area, name = constants.entity_name})
  for _, box in ipairs(found) do
    results[#results + 1] = ensure_box_record(box)
  end

  table.sort(results, function(left, right)
    return left.box_id < right.box_id
  end)
  return results
end

function entities.capture_inserter_candidates(box_record, order, tick)
  local box = box_record.entity
  local position = box.position
  local candidates = {}
  local outgoing = {}
  -- One query covers the incoming search area and the outgoing pickup radius.
  for _, inserter in ipairs(inserters_near_box(box, 3)) do
    if drops_into_box(inserter, box, position) then
      local bounds = inserter.bounding_box
      if bounds.left_top.x <= position.x + 2 and bounds.right_bottom.x >= position.x - 2
        and bounds.left_top.y <= position.y + 2 and bounds.right_bottom.y >= position.y - 2 then
        candidates[#candidates + 1] = ensure_inserter_record(inserter)
      end
    end
    local arm_position = inserter.position
    local dx, dy = arm_position.x - position.x, arm_position.y - position.y
    if dx * dx + dy * dy <= 9 then
      local pickup = inserter.pickup_position
      if inserter.pickup_target == box
        or (math.abs(pickup.x - position.x) < 0.6 and math.abs(pickup.y - position.y) < 0.6) then
        outgoing[#outgoing + 1] = inserter
      end
    end
  end
  table.sort(candidates, function(left, right)
    return left.inserter_id < right.inserter_id
  end)

  for _, inserter_record in ipairs(candidates) do
    local inserter = inserter_record.entity
    if inserter.valid and entities.matches_order_item(inserter.held_stack, order.item_name) then
      local held_count = inserter.held_stack.count
      local should_lock_price =
        inserter_record.pending_box_id ~= box_record.box_id or
        inserter_record.pending_item_name ~= order.item_name or
        inserter_record.pending_unit_price == nil

      inserter_record.pending_box_id = box_record.box_id
      inserter_record.pending_item_name = order.item_name
      if should_lock_price or held_count > (inserter_record.pending_count or 0) then
        inserter_record.pending_count = held_count
      end
      if should_lock_price then
        inserter_record.pending_unit_price = order.unit_price
      end
      inserter_record.last_seen_tick = tick
    end
  end
  return candidates, outgoing
end

function entities.find_pending_inserter_owner(box_record, order, tick, candidates)
  local chosen = nil
  for _, record in ipairs(candidates) do
    if
      record.pending_box_id == box_record.box_id and
      record.pending_item_name == order.item_name and
      record.last_seen_tick >= (tick - 2) and
      (record.pending_count or 0) > (entities.matches_order_item(record.entity.held_stack, order.item_name) and record.entity.held_stack.count or 0)
    then
      if chosen == nil or record.last_seen_tick > chosen.last_seen_tick then
        chosen = record
      end
    end
  end
  return chosen
end

function entities.release_inserter_budget(record)
  if not record.budget_applied then
    return
  end
  local inserter = record.entity
  if inserter.valid then
    inserter.disabled_by_script = record.original_disabled_by_script or false
    inserter.inserter_stack_size_override = record.original_stack_override or 0
  end
  local box = runtime_state.runtime().trade_boxes[record.budget_box_id]
  if box then
    box.budget_inserters[record.inserter_id] = nil
  end
  record.budget_applied = nil
  record.budget_box_id = nil
  record.original_disabled_by_script = nil
end

function entities.set_inserter_budget(box_record, order, nearby)
  local buyer_wallet_id = runtime_state.order_wallet_id(order) or order.buyer_id
  local buyer_balance = ledger.get_balance(runtime_state.root().ledger, buyer_wallet_id)
  local previous = box_record.budget_inserters or {}
  local managed = {}

  for _, inserter_record in ipairs(nearby) do
    local inserter = inserter_record.entity
    if inserter_record.budget_applied and inserter_record.budget_box_id ~= box_record.box_id then
      entities.release_inserter_budget(inserter_record)
    end
    if not inserter_record.budget_applied then
      inserter_record.original_stack_override = inserter.inserter_stack_size_override
      inserter_record.original_disabled_by_script = inserter.disabled_by_script
      inserter_record.budget_applied = true
      inserter_record.budget_box_id = box_record.box_id
    end
    managed[inserter_record.inserter_id] = true
    if order.status ~= "active" then
      inserter.disabled_by_script = true
    else
      local held_matching_order_item = entities.matches_order_item(inserter.held_stack, order.item_name)
      local min_unit_price = inserter_record.min_unit_price
      local has_locked_in_flight_price =
        min_unit_price ~= nil and
        held_matching_order_item and
        inserter_record.pending_box_id == box_record.box_id and
        inserter_record.pending_item_name == order.item_name and
        util.is_positive_integer(inserter_record.pending_unit_price) and
        inserter_record.pending_unit_price >= min_unit_price
      local effective_unit_price = has_locked_in_flight_price and inserter_record.pending_unit_price or order.unit_price
      local affordable_units = math.floor(buyer_balance / effective_unit_price)
      local has_valid_floor =
        min_unit_price ~= nil and
        (order.unit_price >= min_unit_price or has_locked_in_flight_price)
      if not has_valid_floor or affordable_units <= 0 then
        inserter.disabled_by_script = true
        inserter.inserter_stack_size_override = 0
      else
        -- Let inserters move as much as the buyer can currently afford, up to the
        -- inserter's observed natural pickup size. Regular inserters therefore stay
        -- at 1, while bulk inserters can move full or partial stacks.
        local natural_stack_size = inserter_record.natural_stack_size or inserter.inserter_target_pickup_count or 1
        local original_limit = inserter_record.original_stack_override
        if original_limit > 0 then
          natural_stack_size = math.min(natural_stack_size, original_limit)
        end
        local stack_limit = math.max(1, math.min(affordable_units, natural_stack_size))
        inserter.disabled_by_script = inserter_record.original_disabled_by_script
        inserter.inserter_stack_size_override = stack_limit
      end
    end
  end
  local inserters = runtime_state.runtime().inserters
  for id in pairs(previous) do
    local record = inserters[id]
    if not managed[id] and record and record.budget_box_id == box_record.box_id then
      entities.release_inserter_budget(record)
    end
  end
  box_record.budget_inserters = managed
end

function entities.release_trade_box_budget(box_record)
  local inserters = runtime_state.runtime().inserters
  for id in pairs(box_record.budget_inserters or {}) do
    local record = inserters[id]
    if record and record.budget_box_id == box_record.box_id then
      entities.release_inserter_budget(record)
    end
  end
  box_record.budget_inserters = nil
end

function entities.restore_legacy_inserter_budgets()
  for _, record in pairs(runtime_state.runtime().inserters) do
    if record.budget_applied and not record.budget_box_id then
      entities.release_inserter_budget(record)
    end
  end
end

function entities.sync_box_filters(box_id)
  local root = runtime_state.root()
  local box_record = root.runtime.trade_boxes[box_id]
  if not box_record or not box_record.entity.valid then
    return
  end

  local inventory = box_inventory(box_record.entity)
  if not inventory.supports_filters() then
    return
  end

  local order = orders.get_by_box_id(root.orders, box_id)
  local item_name = order and order.item_name or nil
  if box_record.synced_filter_item_name == item_name then
    return
  end

  local all_slots_synced = true
  for slot = 1, #inventory do
    if item_name == nil or inventory.can_set_filter(slot, item_name) then
      inventory.set_filter(slot, item_name)
    else
      all_slots_synced = false
    end
  end
  box_record.synced_filter_item_name = all_slots_synced and item_name or nil
end

function entities.describe_box(box_id)
  local record = runtime_state.runtime().trade_boxes[box_id]
  if not record or not record.entity.valid then
    return "Missing box"
  end
  return format.position(record.entity)
end

function entities.box_inventory(entity)
  return box_inventory(entity)
end

return entities
