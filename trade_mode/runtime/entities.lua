local constants = require("trade_mode.runtime.constants")
local format = require("trade_mode.runtime.format")
local ledger = require("trade_mode.core.ledger")
local orders = require("trade_mode.core.orders")
local runtime_state = require("trade_mode.runtime.state")
local util = require("trade_mode.core.util")

local entities = {}
local arm_neighborhoods = setmetatable({}, {__mode = "k"})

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

local function refresh_inserter_capacity(record, entity)
  local force = entity.force
  local regular, bulk = force.inserter_stack_size_bonus, force.bulk_inserter_capacity_bonus
  local behavior = entity.get_control_behavior()
  local circuit_controlled = behavior and behavior.circuit_set_stack_size
  if not circuit_controlled and record.capacity_regular_bonus == regular and record.capacity_bulk_bonus == bulk then
    return
  end

  -- Read the engine's pickup limit without the economic cap. A circuit can
  -- change that limit on any tick, so it always takes the live path.
  local previous = entity.inserter_stack_size_override
  if previous ~= 0 then entity.inserter_stack_size_override = 0 end
  local target = entity.inserter_target_pickup_count
  if previous ~= 0 then entity.inserter_stack_size_override = previous end
  local valid_target = util.is_positive_integer(target)
  if valid_target then
    record.natural_stack_size = math.max(record.natural_stack_size, target)
  end
  -- Persist the last probe so a joining client makes the same decisions about
  -- when to touch the engine override as a peer that has been running already.
  local cache_limit = valid_target and not circuit_controlled
  record.capacity_regular_bonus = cache_limit and regular or nil
  record.capacity_bulk_bonus = cache_limit and bulk or nil
end

local function ensure_inserter_record(entity, runtime, key)
  runtime = runtime or runtime_state.runtime()
  key = key or util.id_key(entity.unit_number)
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
      natural_stack_size = 1,
      original_stack_override = entity.inserter_stack_size_override,
    }
    runtime.inserters[key] = record
  end

  record.pending_count = record.pending_count or 0
  record.last_seen_tick = record.last_seen_tick or 0
  record.natural_stack_size = record.natural_stack_size or 1
  if record.pending_unit_price ~= nil and not util.is_positive_integer(record.pending_unit_price) then
    record.pending_unit_price = nil
  end

  record.entity = entity
  track_destruction(record, entity, runtime, "inserter", key)
  local user = entity.last_user
  if user and user.valid then
    record.owner_player_index = user.index
  end
  refresh_inserter_capacity(record, entity)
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

local function add_missing_chart_tag(tags, force, surface, tag_spec, buyer)
  local tag = tags[force.name]
  if tag and tag.valid then
    return
  end

  tag_spec.last_user = buyer and buyer.valid and buyer.force == force and buyer or nil
  tags[force.name] = force.add_chart_tag(surface, tag_spec)
end

function entities.refresh_tags_for_box(box_id, charting_force)
  local root = runtime_state.root()
  local record = root.runtime.trade_boxes[box_id]
  local entity = record and record.entity
  local active = {}
  for _, listing in ipairs(orders.for_box(root.orders, box_id)) do
    if listing.status == "active" then active[#active + 1] = listing end
  end
  local order = active[1]
  if not entity or not entity.valid or not order or order.status ~= "active" or not should_show_tags() then
    destroy_tags_for_box(box_id)
    return
  end

  if not charting_force then
    destroy_tags_for_box(box_id)
  end
  local tags = root.runtime.market_tags[box_id] or {}
  local buyer = game.get_player(order.buyer_id)
  local tag_spec = {
    position = entity.position,
    icon = {type = "item", name = order.item_name},
    text = tostring(order.unit_price),
  }
  if #active > 1 then
    local labels = {}
    for _, listing in ipairs(active) do
      labels[#labels + 1] = "[item=" .. listing.item_name .. "] " .. listing.unit_price
    end
    tag_spec.text = table.concat(labels, "  ")
  end
  if charting_force then
    add_missing_chart_tag(tags, charting_force, entity.surface, tag_spec, buyer)
  else
    for force_name, force in pairs(game.forces) do
      if runtime_state.wallet_id_for_force(force_name) then
        add_missing_chart_tag(tags, force, entity.surface, tag_spec, buyer)
      end
    end
  end
  root.runtime.market_tags[box_id] = next(tags) and tags or nil
end

function entities.refresh_all_tags()
  for box_id in pairs(runtime_state.runtime().trade_boxes) do
    entities.refresh_tags_for_box(box_id)
  end
end

function entities.refresh_tags_in_area(surface_index, force, area)
  if not runtime_state.wallet_id_for_force(force.name) then
    return
  end

  for box_id, record in pairs(runtime_state.runtime().trade_boxes) do
    local entity = record.entity
    if
      entity and
      entity.valid and
      entity.surface.index == surface_index and
      position_in_area(entity.position, area)
    then
      entities.refresh_tags_for_box(box_id, force)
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
    if not inventory.is_empty() then
      for slot = 1, #inventory do
        local stack = inventory[slot]
        if stack.valid_for_read then
          local key = entities.stack_signature(stack)
          counts[key] = (counts[key] or 0) + stack.count
        end
      end
    end
  end
  record.inventory_baseline = counts
end

function entities.listing_counts(record, order)
  record.listing_counts = record.listing_counts or {}
  local counts = record.listing_counts[order.id]
  if not counts or counts.item ~= order.item_name then
    local legacy = not counts and record.last_known_item_name == order.item_name
    counts = {item = order.item_name, count = legacy and record.tracked_item_count or box_inventory(record.entity).get_item_count(order.item_name),
      outgoing = legacy and record.outgoing_counts or nil}
    record.listing_counts[order.id] = counts
  end
  return counts
end

function entities.register_trade_box(entity)
  if not is_trade_box(entity) or not entity.unit_number then
    return nil
  end

  local record = ensure_box_record(entity)
  for _, existing in ipairs(orders.for_box(runtime_state.root().orders, record.box_id)) do
    if not prototypes.item[existing.item_name] then
      orders.cancel_order(runtime_state.root().orders, existing.id, game.tick)
    else
      entities.listing_counts(record, existing)
    end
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
  for _, order in ipairs(orders.for_box(runtime_state.root().orders, key)) do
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
  runtime.pending_inserters[id] = nil
  local record = runtime.inserters[id]
  if record then
    local box = runtime.trade_boxes[record.budget_box_id]
    if box and box.budget_inserters then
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
  runtime_state.runtime().pending_inserters[record.inserter_id] = nil
  record.pending_box_id = nil
  record.pending_order_id = nil
  record.pending_item_name = nil
  record.pending_count = 0
  record.pending_unit_price = nil
  record.last_seen_tick = 0
end

local function nearby_arm_filter(position, distance)
  return {
    area = {
      {position.x - distance, position.y - distance},
      {position.x + distance, position.y + distance},
    },
    type = "inserter",
  }
end

local function drops_into_box(inserter, box, position)
  local target = inserter.drop_target
  if target then
    return target == box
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
  for _, inserter in ipairs(entity.surface.find_entities_filtered(nearby_arm_filter(position, 2))) do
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
  local target = inserter.drop_target
  if target then
    if is_trade_box(target) then
      results[1] = ensure_box_record(target)
    end
    return results
  end

  local drop = inserter.drop_position
  local area = {
    {drop.x - 0.6, drop.y - 0.6},
    {drop.x + 0.6, drop.y + 0.6},
  }
  if not prototypes.entity[constants.entity_name] then return results end
  local found = inserter.surface.find_entities_filtered({area = area, name = constants.entity_name})
  for _, box in ipairs(found) do
    if drops_into_box(inserter, box, box.position) then
      results[#results + 1] = ensure_box_record(box)
    end
  end

  table.sort(results, function(left, right)
    return left.box_id < right.box_id
  end)
  return results
end

local function store_accepted_price(record, order)
  record.accepted_items[order.item_name] = {id = order.id, price = order.unit_price}
  record.accepted_unit_price = order.unit_price
end

local function sync_inserter_price(record, box_id, order)
  if record.price_box_id ~= box_id then
    record.price_box_id = box_id
    record.accepted_items = {}
    record.accepted_unit_price = nil
  elseif not record.accepted_items then
    record.accepted_items = {}
    if record.accepted_item_name and record.accepted_order_id and record.accepted_unit_price then
      record.accepted_items[record.accepted_item_name] = {id = record.accepted_order_id, price = record.accepted_unit_price}
    end
  end
  if order and not record.accepted_items[order.item_name] then
    -- A renamed order needs approval even when its new item has never been seen.
    local renamed = false
    for _, prior in pairs(record.accepted_items) do
      if prior.id == order.id then renamed = true end
    end
    if not renamed then store_accepted_price(record, order) end
  end
  -- Carry forward deliveries that were authorized under the old minimum-price rule.
  if order and not record.pending_order_id and record.pending_box_id == box_id
    and record.pending_item_name == order.item_name and util.is_positive_integer(record.pending_unit_price) then
    if util.is_positive_integer(record.min_unit_price) and record.pending_unit_price >= record.min_unit_price then
      record.pending_order_id = order.id
    else
      entities.clear_inserter_pending(record)
    end
  end
  record.min_unit_price = nil
end

function entities.inserter_trade_context(record, item_name)
  local box = entities.find_trade_box_records_near_inserter(record.entity)[1]
  local order = box and orders.get_by_box_id(runtime_state.root().orders, box.box_id, item_name)
  sync_inserter_price(record, box and box.box_id, order)
  return box, order
end

function entities.initialize_box_inserter_prices(box)
  local listings = orders.for_box(runtime_state.root().orders, box.box_id)
  for _, record in ipairs(entities.find_nearby_inserter_records(box)) do
    for _, order in ipairs(listings) do sync_inserter_price(record, box.box_id, order) end
  end
end

function entities.inserter_accepts_order(record, order)
  local entry = record.accepted_items and record.accepted_items[order.item_name]
  return record.price_box_id == order.box_id and entry and entry.id == order.id and order.unit_price >= entry.price
end

function entities.accept_inserter_price(record, expected)
  local box, order = entities.inserter_trade_context(record, expected.item_name)
  if not order or order.id ~= expected.order_id or order.item_name ~= expected.item_name
    or order.unit_price ~= expected.unit_price then
    return nil
  end
  if not entities.inserter_accepts_order(record, order) then
    store_accepted_price(record, order)
  end
  return box.box_id
end

local function has_locked_price(record, order)
  return record.pending_box_id == order.box_id and record.pending_order_id == order.id
    and record.pending_item_name == order.item_name and util.is_positive_integer(record.pending_unit_price)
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
  if not prototypes.entity[constants.entity_name] then return results end
  local found = inserter.surface.find_entities_filtered({area = area, name = constants.entity_name})
  for _, box in ipairs(found) do
    results[#results + 1] = ensure_box_record(box)
  end

  table.sort(results, function(left, right)
    return left.box_id < right.box_id
  end)
  return results
end

local function cached_arm_is_in_place(entry, surface_index)
  local arm = entry.entity
  if not arm.valid or arm.surface_index ~= surface_index or arm.direction ~= entry.direction
    or arm.mirroring ~= entry.mirroring or arm.orientation ~= entry.orientation then return false end
  local position = arm.position
  return position.x == entry.x and position.y == entry.y
end

local function nearby_box_arms(box_record, position)
  local box = box_record.entity
  local surface = box.surface
  local surface_index = surface.index
  local cached = arm_neighborhoods[box_record]
  if cached and cached.surface_index == surface_index and cached.x == position.x and cached.y == position.y
    and surface.count_entities_filtered(cached.filter) == #cached.arms then
    -- A matching count also needs matching members. Scripts can teleport one
    -- arm out and another in during the same tick without raising an event.
    local same_arms = true
    for _, entry in ipairs(cached.arms) do
      if not cached_arm_is_in_place(entry, surface_index) then
        same_arms = false
        break
      end
    end
    if same_arms then return cached.arms end
  end

  -- One query covers the incoming search area and the outgoing pickup radius.
  local filter = nearby_arm_filter(position, 3)
  local arms = {}
  for _, arm in ipairs(surface.find_entities_filtered(filter)) do
    local center = arm.position
    local bounds = arm.bounding_box
    local dx, dy = center.x - position.x, center.y - position.y
    arms[#arms + 1] = {
      id = util.id_key(arm.unit_number),
      entity = arm,
      x = center.x, y = center.y,
      direction = arm.direction, mirroring = arm.mirroring, orientation = arm.orientation,
      can_deliver = bounds.left_top.x <= position.x + 2 and bounds.right_bottom.x >= position.x - 2
        and bounds.left_top.y <= position.y + 2 and bounds.right_bottom.y >= position.y - 2,
      can_pick_up = dx * dx + dy * dy <= 9,
    }
  end
  table.sort(arms, function(left, right) return left.id < right.id end)
  arm_neighborhoods[box_record] = {surface_index = surface_index, x = position.x, y = position.y, filter = filter, arms = arms}
  return arms
end

function entities.box_arms(box_record)
  local box = box_record.entity
  local position = box.position
  local runtime = runtime_state.runtime()
  local incoming, outgoing = {}, {}
  for _, entry in ipairs(nearby_box_arms(box_record, position)) do
    local arm = entry.entity
    -- Targets can change between ticks even while an arm stays in place.
    if entry.can_deliver and drops_into_box(arm, box, position) then
      incoming[#incoming + 1] = ensure_inserter_record(arm, runtime, entry.id)
    end
    if entry.can_pick_up then
      local picks_up = arm.pickup_target == box
      if not picks_up then
        local pickup = arm.pickup_position
        picks_up = math.abs(pickup.x - position.x) < 0.6 and math.abs(pickup.y - position.y) < 0.6
      end
      if picks_up then outgoing[#outgoing + 1] = arm end
    end
  end
  return incoming, outgoing
end

function entities.capture_inserter_candidates(box_record, order, tick, candidates)
  local pending = runtime_state.runtime().pending_inserters
  for _, inserter_record in ipairs(candidates) do
    local inserter = inserter_record.entity
    sync_inserter_price(inserter_record, box_record.box_id, order)
    local locked = has_locked_price(inserter_record, order)
    if (locked or (order.status == "active" and entities.inserter_accepts_order(inserter_record, order)))
      and entities.matches_order_item(inserter.held_stack, order.item_name) then
      local held_count = inserter.held_stack.count
      inserter_record.pending_box_id = box_record.box_id
      inserter_record.pending_order_id = order.id
      inserter_record.pending_item_name = order.item_name
      if not locked or held_count > (inserter_record.pending_count or 0) then
        inserter_record.pending_count = held_count
      end
      if not locked then
        inserter_record.pending_unit_price = order.unit_price
      end
      inserter_record.last_seen_tick = tick
      pending[inserter_record.inserter_id] = true
    end
  end
end

function entities.find_pending_inserter_owner(order, tick, candidates)
  local chosen = nil
  for _, record in ipairs(candidates) do
    if
      has_locked_price(record, order) and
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

-- Keep the player's filter choices while an offer is paused, unaffordable or below its minimum.
-- Restore the full selection when all eligible offers recover or the arm disconnects.
function entities.restore_delivery_filters(record)
  local saved = record.delivery_filters
  local arm = record.entity
  if saved and arm.valid then
    for slot = 1, arm.filter_slot_count do arm.set_filter(slot, saved.slots[slot]) end
    arm.inserter_filter_mode = saved.mode
    arm.use_filters = saved.enabled
  end
  record.delivery_filters = nil
end

local function restrict_deliveries(record, allowed, blocked)
  local arm = record.entity
  if not blocked or #allowed == 0 or arm.filter_slot_count == 0 then
    entities.restore_delivery_filters(record)
    return
  end
  local behavior = arm.get_control_behavior()
  if behavior and behavior.circuit_set_filters then return end
  local saved = record.delivery_filters
  if not saved then
    saved = {enabled = arm.use_filters, mode = arm.inserter_filter_mode or "whitelist", slots = {}}
    for slot = 1, arm.filter_slot_count do saved.slots[slot] = arm.get_filter(slot) end
    record.delivery_filters = saved
  end
  local key = table.concat(allowed, "|")
  if key == saved.applied then return end
  local selected = {}
  for _, item in ipairs(allowed) do
    local match
    for _, filter in pairs(saved.slots) do
      if filter.name == item then match = filter end
    end
    if not saved.enabled or (saved.mode == "blacklist" and not match) then
      selected[#selected + 1] = item
    elseif saved.mode == "whitelist" and match then
      selected[#selected + 1] = match
    end
  end
  arm.use_filters = true
  arm.inserter_filter_mode = "whitelist"
  for slot = 1, arm.filter_slot_count do arm.set_filter(slot, selected[slot]) end
  saved.applied = key
end

function entities.release_inserter_budget(record)
  if not record or not record.budget_applied then
    return
  end
  local inserter = record.entity
  if inserter.valid then
    entities.restore_delivery_filters(record)
    inserter.disabled_by_script = record.original_disabled_by_script or false
    inserter.inserter_stack_size_override = record.original_stack_override or 0
  end
  local box = runtime_state.runtime().trade_boxes[record.budget_box_id]
  if box and box.budget_inserters then
    box.budget_inserters[record.inserter_id] = nil
  end
  record.budget_applied = nil
  record.budget_box_id = nil
  record.original_disabled_by_script = nil
end

function entities.set_inserter_budget(box_record, listings, nearby)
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
    local allowed = {}
    local limit = inserter_record.natural_stack_size
    if inserter_record.original_stack_override > 0 then
      limit = math.min(limit, inserter_record.original_stack_override)
    end
    local holding = inserter.held_stack.valid_for_read
    for _, order in ipairs(listings) do
      local locked = has_locked_price(inserter_record, order)
      local matches = not holding or entities.matches_order_item(inserter.held_stack, order.item_name)
      if matches and order.status == "active" and (locked or entities.inserter_accepts_order(inserter_record, order)) then
        local wallet = runtime_state.order_wallet_id(order) or order.buyer_id
        local price = locked and inserter_record.pending_unit_price or order.unit_price
        local affordable = math.floor(ledger.get_balance(runtime_state.root().ledger, wallet) / price)
        if affordable > 0 then
          allowed[#allowed + 1] = order.item_name
          limit = math.min(limit, affordable)
        end
      end
    end
    if not holding then restrict_deliveries(inserter_record, allowed, #allowed < #listings) end
    local disabled = inserter_record.original_disabled_by_script or #allowed == 0
    if inserter.disabled_by_script ~= disabled then inserter.disabled_by_script = disabled end
    local override = #allowed > 0 and limit or 0
    if inserter.inserter_stack_size_override ~= override then inserter.inserter_stack_size_override = override end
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

function entities.refresh_inserters_on_configuration_change()
  for _, record in pairs(runtime_state.runtime().inserters) do
    -- A prototype update can change the pickup limit without changing research.
    record.capacity_regular_bonus = nil
    record.capacity_bulk_bonus = nil
    if record.budget_applied and not record.budget_box_id then
      entities.release_inserter_budget(record)
    end
  end
end

function entities.sync_box_filters(box_id, listings)
  local root = runtime_state.root()
  local box_record = root.runtime.trade_boxes[box_id]
  if not box_record or not box_record.entity.valid then
    return
  end

  local inventory = box_inventory(box_record.entity)
  if not inventory.supports_filters() then
    return
  end

  listings = listings or orders.for_box(root.orders, box_id)
  local names = {}
  for _, order in ipairs(listings) do names[#names + 1] = order.item_name end
  local key = table.concat(names, "|")
  if box_record.filter_key == key then
    return
  end

  -- Count occupied slots first so a new listing gets space even if the chest
  -- already holds many stacks of its first item.
  local used = {}
  for _, name in ipairs(names) do used[name] = 0 end
  local retry = false
  for slot = 1, #inventory do
    local stack = inventory[slot]
    if stack.valid_for_read and used[stack.name] then
      used[stack.name] = used[stack.name] + 1
    elseif stack.valid_for_read and #names > 0 then
      retry = true
    end
  end
  local fair_share = math.ceil(#inventory / math.max(1, #names))
  for _, count in pairs(used) do
    if count > fair_share then retry = true end
  end
  for slot = 1, #inventory do
    local stack = inventory[slot]
    local item = stack.valid_for_read and used[stack.name] and stack.name or nil
    if not stack.valid_for_read then
      for _, name in ipairs(names) do
        if not item or used[name] < used[item] then item = name end
      end
      if item then used[item] = used[item] + 1 end
    end
    if item or #names == 0 then
      local current = inventory.get_filter(slot)
      if (current and current.name) ~= item or (current and current.quality ~= "normal") then
        inventory.set_filter(slot, item)
      end
    end
  end
  box_record.filter_key = nil
  if not retry then box_record.filter_key = key end
  box_record.synced_filter_item_name = #names == 1 and names[1] or nil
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
