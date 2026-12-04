local constants = require("trade_mode.runtime.constants")
local contracts = require("trade_mode.core.contracts")
local entities = require("trade_mode.runtime.entities")
local inserter_stats = require("trade_mode.core.inserter_stats")
local ledger = require("trade_mode.core.ledger")
local metrics = require("trade_mode.core.metrics")
local notifications = require("trade_mode.runtime.notifications")
local orders = require("trade_mode.core.orders")
local runtime_state = require("trade_mode.runtime.state")
local util = require("trade_mode.core.util")

local trade = {}

local function reconcile_runtime()
  local runtime = runtime_state.runtime()
  runtime.dirty_trade_boxes = runtime.dirty_trade_boxes or {}
  runtime.dirty_trade_box_ids = runtime.dirty_trade_box_ids or {}
  runtime.reconcile_stats = runtime.reconcile_stats or {
    processed_total = 0,
    last_tick = nil,
    last_processed_count = 0,
    last_processed_box_ids = {},
    processed_by_box_id = {},
  }
  return runtime
end

local function player_record(player_index)
  local runtime = runtime_state.runtime()
  runtime.players[player_index] = runtime.players[player_index] or {
    player_index = player_index,
    name = "Player " .. tostring(player_index),
  }
  return runtime.players[player_index]
end

local function box_inventory(box_record)
  return entities.box_inventory(box_record.entity)
end

local function set_manual_hint(box_id, hint)
  local all = runtime_state.runtime().manual_insertions
  if not all[box_id] or all[box_id].item_name then all[box_id] = {} end
  all[box_id][hint.item_name] = hint
end

local function find_manual_source(box_id, order, tick)
  local hints = runtime_state.runtime().manual_insertions[box_id] or {}
  local hint = hints[order.item_name] or (hints.item_name and hints)
  if hint and hint.tick >= (tick - 2) and hint.item_name == order.item_name then
    hints[order.item_name] = nil
    if hints == hint then runtime_state.runtime().manual_insertions[box_id] = nil end
    return {
      kind = "manual",
      player_index = hint.player_index,
    }
  end

  return nil
end

local function find_automated_source(order, tick, candidates)
  local pending = entities.find_pending_inserter_owner(order, tick, candidates)
  if pending and pending.owner_player_index then
    return {
      kind = "inserter",
      player_index = pending.owner_player_index,
      inserter_record = pending,
    }
  end
  return nil
end

local function refund_stacks(box_record, item_name, quantity, target, position)
  local inventory = box_inventory(box_record)
  local temporary = game.create_inventory(1)
  local available = {}
  for slot = 1, #inventory do
    local stack = inventory[slot]
    if entities.matches_order_item(stack, item_name) then
      local key = entities.stack_signature(stack)
      available[key] = (available[key] or 0) + stack.count
    end
  end
  for key, count in pairs(available) do
    available[key] = math.max(0, count - ((box_record.inventory_baseline or {})[key] or 0))
  end
  for slot = #inventory, 1, -1 do
    local original = inventory[slot]
    if quantity > 0 and entities.matches_order_item(original, item_name) then
      local key = entities.stack_signature(original)
      local count = math.min(quantity, original.count, available[key] or 0)
      if count > 0 then
        available[key] = available[key] - count
        temporary[1].set_stack(original)
        temporary[1].count = count
        original.count = original.count - count
        quantity = quantity - count
        local inserted = target and target.insert(temporary[1]) or 0
        if inserted < count then
          temporary[1].count = count - inserted
          box_record.entity.surface.spill_item_stack({position = position, stack = temporary[1], enable_looted = false})
        end
        temporary[1].clear()
      end
    end
  end
  temporary.destroy()
end

local function refund_to_player(box_record, item_name, quantity, player_index)
  local player = game.players[player_index]
  local valid = player and player.valid
  refund_stacks(box_record, item_name, quantity, valid and player or nil,
    valid and player.surface == box_record.entity.surface and player.position or box_record.entity.position)
end

local function refund_unknown_source(box_record, item_name, quantity)
  refund_stacks(box_record, item_name, quantity, nil, box_record.entity.position)
end

local function refund_to_inserter_source(box_record, item_name, quantity, record)
  local inserter = record and record.entity
  local target = inserter and inserter.valid and inserter.pickup_target
  local inventory = target and target.valid and (target.get_output_inventory() or target.get_inventory(defines.inventory.chest))
  refund_stacks(box_record, item_name, quantity, inventory,
    inserter and inserter.valid and inserter.pickup_position or box_record.entity.position)
end

local function refund_excess(box_record, source, item_name, quantity)
  if quantity <= 0 then
    return
  end

  if source.kind == "manual" then
    refund_to_player(box_record, item_name, quantity, source.player_index)
  else
    refund_to_inserter_source(box_record, item_name, quantity, source.inserter_record)
  end
end

local function finish_delivery(record)
  local held = record.entity.held_stack
  if entities.matches_order_item(held, record.pending_item_name) then
    record.pending_count = held.count
  else
    entities.clear_inserter_pending(record)
  end
end

local function notify_missing_box_for_pending_inserters(tick)
  local runtime = runtime_state.runtime()
  local freshness_window_ticks = constants.ticks.second * 2
  for id in pairs(runtime.pending_inserters) do
    local record = runtime.inserters[id]
    if not record or not record.entity or not record.entity.valid or not record.pending_box_id or not record.pending_item_name
      or (record.last_seen_tick or 0) < tick - freshness_window_ticks then
      runtime.pending_inserters[id] = nil
    else
      local box = runtime.trade_boxes[record.pending_box_id]
      if not box or not box.entity or not box.entity.valid then
        notifications.notify_inserter_delivery_missing_box(record, record.pending_item_name, record.pending_box_id, tick)
        entities.clear_inserter_pending(record)
      end
    end
  end
end

local function reconcile_listing(box_record, tick, order, counts, nearby_inserters, outgoing_inserters)
  local root = runtime_state.root()
  entities.capture_inserter_candidates(box_record, order, tick, nearby_inserters)
  local should_watch = order.status == "active" and #nearby_inserters > 0

  local inventory = box_inventory(box_record)
  local current_count = inventory.get_item_count(order.item_name)
  local delta = current_count - counts.count
  local outgoing_counts = {}
  local outgoing_pickups = 0
  local previous_outgoing = counts.outgoing or {}
  for _, arm in ipairs(outgoing_inserters) do
    local held = arm.held_stack
    local count = entities.matches_order_item(held, order.item_name) and held.count or 0
    local previous = previous_outgoing[arm.unit_number] or 0
    local picked_up = math.max(0, count - previous)
    outgoing_pickups = outgoing_pickups + picked_up
    -- Items leaving the box no longer belong to its refundable baseline.
    if picked_up > 0 and box_record.inventory_baseline then
      local key = entities.stack_signature(held)
      box_record.inventory_baseline[key] = math.max(0, (box_record.inventory_baseline[key] or 0) - picked_up)
    end
    outgoing_counts[arm.unit_number] = count
  end
  counts.outgoing = outgoing_counts
  delta = delta + outgoing_pickups
  if delta <= 0 then
    counts.count = current_count
    for _, record in ipairs(nearby_inserters) do
      if record.pending_order_id == order.id and not entities.matches_order_item(record.entity.held_stack, order.item_name) then
        entities.clear_inserter_pending(record)
      end
    end
    return should_watch
  end

  local source = find_automated_source(order, tick, nearby_inserters)
  if not source then source = find_manual_source(box_record.box_id, order, tick) end

  if not source then
    refund_unknown_source(box_record, order.item_name, delta)
    counts.count = inventory.get_item_count(order.item_name)
    return should_watch
  end

  local remaining_delta = 0
  local settled_unit_price = order.unit_price
  if source.kind == "inserter" then
    settled_unit_price = source.inserter_record.pending_unit_price
    local held = source.inserter_record.entity.held_stack
    local remaining_held = entities.matches_order_item(held, order.item_name) and held.count or 0
    local attributed = math.min(delta, math.max(0, (source.inserter_record.pending_count or 0) - remaining_held))
    remaining_delta = delta - attributed
    delta = attributed
  end
  local buyer_wallet_id = runtime_state.order_wallet_id(order) or order.buyer_id
  local affordable_quantity = math.floor(ledger.get_balance(root.ledger, buyer_wallet_id) / settled_unit_price)
  local settled_quantity = math.min(delta, affordable_quantity)
  local overflow_quantity = delta - settled_quantity

  if settled_quantity <= 0 then
    refund_excess(box_record, source, order.item_name, delta)
    if source.kind == "inserter" then
      finish_delivery(source.inserter_record)
    end
    counts.count = inventory.get_item_count(order.item_name) - remaining_delta
    if remaining_delta > 0 then return reconcile_listing(box_record, tick, order, counts, nearby_inserters, outgoing_inserters) end
    return should_watch
  end

  local was_first_fill = not order.first_fill_notified and (order.total_units_traded or 0) <= 0
  local was_first_fill_for_seller = orders.is_first_fill_for_seller(order, source.player_index)
  local result = orders.settle_insert(
    root.orders,
    root.ledger,
    order.id,
    source.player_index,
    settled_quantity,
    tick,
    runtime_state.wallet_id_for_player(source.player_index),
    settled_unit_price
  )
  if result.ok then
    local current_second = runtime_state.current_second(tick)
    metrics.record_trade(
      root.metrics,
      current_second,
      result.total,
      order.buyer_id,
      source.player_index,
      runtime_state.order_force_name(order) or box_record.entity.force.name,
      runtime_state.player_force_name(source.player_index)
    )
    metrics.set_snapshot_counts(
      root.metrics,
      orders.count_active(root.orders),
      contracts.count_openish(root.contracts)
    )
    if source.kind == "inserter" and source.inserter_record then
      inserter_stats.record_payout(
        root.inserter_stats,
        source.inserter_record.inserter_id,
        source.player_index,
        result.total,
        source.player_index,
        tick,
        box_record.box_id
      )
    end
    if was_first_fill then
      order.first_fill_notified = true
      notifications.notify_trade_box_first_fill(order, source.player_index, settled_quantity, box_record)
    end
    if was_first_fill_for_seller then
      orders.mark_first_fill_for_seller(order, source.player_index)
      notifications.notify_trade_box_new_seller(order, source.player_index, settled_quantity, box_record)
    end
    refund_excess(box_record, source, order.item_name, overflow_quantity)
  else
    refund_excess(box_record, source, order.item_name, delta)
  end

  if source.kind == "inserter" then
    finish_delivery(source.inserter_record)
  end

  counts.count = inventory.get_item_count(order.item_name) - remaining_delta
  if remaining_delta > 0 then return reconcile_listing(box_record, tick, order, counts, nearby_inserters, outgoing_inserters) end
  return should_watch
end

local function reconcile_order_box(box_record, tick)
  if not box_record.entity.valid then
    entities.unregister_trade_box(box_record.box_id)
    return false
  end
  local listings = orders.for_box(runtime_state.root().orders, box_record.box_id)
  entities.sync_box_filters(box_record.box_id, listings)
  if #listings == 0 then
    entities.release_trade_box_budget(box_record)
    box_record.listing_counts = {}
    box_record.tracked_item_count, box_record.last_known_item_name = 0, nil
    return false
  end
  local incoming, outgoing = entities.box_arms(box_record)
  local watch = false
  local current = {}
  for _, order in ipairs(listings) do
    local counts = entities.listing_counts(box_record, order)
    current[order.id] = counts
    if reconcile_listing(box_record, tick, order, counts, incoming, outgoing) then watch = true end
  end
  box_record.listing_counts = current
  box_record.tracked_item_count = current[listings[1].id].count
  box_record.last_known_item_name = listings[1].item_name
  entities.set_inserter_budget(box_record, listings, incoming)
  entities.snapshot_box_inventory(box_record)
  return watch
end

function trade.mark_box_dirty(box_or_id)
  local box_id = util.id_key(box_or_id)
  local runtime = reconcile_runtime()
  if not runtime.trade_boxes[box_id] then
    return false
  end
  if runtime.dirty_trade_box_ids[box_id] then
    return true
  end

  runtime.dirty_trade_box_ids[box_id] = true
  runtime.dirty_trade_boxes[#runtime.dirty_trade_boxes + 1] = box_id
  return true
end

function trade.mark_all_trade_boxes_dirty()
  for box_id in pairs(runtime_state.runtime().trade_boxes) do
    trade.mark_box_dirty(box_id)
  end
end

function trade.mark_nearby_trade_boxes_dirty(inserter)
  for _, box_record in ipairs(entities.find_trade_box_records_near_inserter(inserter)) do
    trade.mark_box_dirty(box_record.box_id)
  end
end

function trade.mark_trade_boxes_in_inserter_area_dirty(inserter)
  for _, box_record in ipairs(entities.find_trade_box_records_in_inserter_area(inserter)) do
    trade.mark_box_dirty(box_record.box_id)
  end
end

function trade.mark_orders_for_wallet_dirty(wallet_id)
  for _, order in ipairs(orders.list_current(runtime_state.root().orders)) do
    if order.status == "active" and runtime_state.order_wallet_id(order) == wallet_id then
      trade.mark_box_dirty(order.box_id)
    end
  end
end

function trade.reset_reconcile_stats()
  local runtime = reconcile_runtime()
  runtime.reconcile_stats = {
    processed_total = 0,
    last_tick = nil,
    last_processed_count = 0,
    last_processed_box_ids = {},
    processed_by_box_id = {},
  }
end

function trade.clear_reconcile_queue()
  local runtime = reconcile_runtime()
  runtime.dirty_trade_boxes = {}
  runtime.dirty_trade_box_ids = {}
end

local function carried_count(player, inventory, item)
  local cursor = player.cursor_stack
  local held = cursor and entities.matches_order_item(cursor, item) and cursor.count or 0
  return inventory.get_item_count(item) + held
end

function trade.note_inventory_change(player_index, tick)
  local record = player_record(player_index)
  record.last_inventory_change_tick = tick
  if record.opened_trade_box_id then
    local box = runtime_state.runtime().trade_boxes[record.opened_trade_box_id]
    local player = game.get_player(player_index)
    if player and player.controller_type == defines.controllers.remote then return end
    local inventory = player and player.valid and player.get_main_inventory()
    if inventory and box and box.entity.valid then
      record.context_counts = record.context_counts or {}
      for _, order in ipairs(orders.for_box(runtime_state.root().orders, box.box_id)) do
        local count = carried_count(player, inventory, order.item_name)
        local previous = record.context_counts[order.item_name]
        if previous and previous > count then
          trade.note_manual_insertion(player_index, box.entity, order.item_name, previous - count, tick)
        end
        record.context_counts[order.item_name] = count
      end
    end
    trade.mark_box_dirty(record.opened_trade_box_id)
  end
end

function trade.note_trade_box_context(player_index, box_entity)
  local record = player_record(player_index)
  if box_entity and box_entity.valid and box_entity.name == constants.entity_name then
    record.opened_trade_box_id = util.id_key(box_entity.unit_number)
    local player = game.get_player(player_index)
    local inventory = player and player.valid and player.get_main_inventory()
    record.context_counts = {}
    for _, order in ipairs(orders.for_box(runtime_state.root().orders, record.opened_trade_box_id)) do
      record.context_counts[order.item_name] = inventory and carried_count(player, inventory, order.item_name)
    end
  else
    record.opened_trade_box_id = nil
    record.context_counts = nil
  end
end

function trade.note_manual_insertion(player_index, box_entity, item_name, quantity, tick)
  if not box_entity or not box_entity.valid or box_entity.name ~= constants.entity_name then
    return
  end

  set_manual_hint(
    util.id_key(box_entity.unit_number),
    {
      player_index = player_index,
      item_name = item_name,
      quantity = quantity,
      tick = tick,
    }
  )
  trade.mark_box_dirty(box_entity.unit_number)
end

local function handle_manual_transfer(event, deposit, single)
  if not event.entity or not event.entity.valid or event.entity.name ~= constants.entity_name then
    return
  end

  local box_id = util.id_key(event.entity.unit_number)
  local root = runtime_state.root()
  local existing = root.runtime.trade_boxes[box_id]
  local record = existing or entities.register_trade_box(event.entity)
  local inventory = box_inventory(record)
  if deposit then
    for _, order in ipairs(orders.for_box(root.orders, box_id)) do
      local counts = entities.listing_counts(record, order)
      local quantity = inventory.get_item_count(order.item_name)
      if not existing then counts.count = single and math.max(0, quantity - 1) or 0 end
      local delta = quantity - counts.count
      if delta > 0 then trade.note_manual_insertion(event.player_index, event.entity, order.item_name, delta, event.tick) end
    end
  end
  trade.note_inventory_change(event.player_index, event.tick)
  reconcile_order_box(record, event.tick)
end

function trade.handle_player_drop_into_entity(event)
  handle_manual_transfer(event, true, true)
end

function trade.handle_player_fast_transfer(event)
  handle_manual_transfer(event, event.from_player, false)
end

function trade.reconcile_all_boxes(tick)
  trade.mark_all_trade_boxes_dirty()
  return trade.process_reconcile_queue(tick)
end

function trade.process_reconcile_queue(tick)
  local runtime = reconcile_runtime()
  local queue = runtime.dirty_trade_boxes
  runtime.dirty_trade_boxes = {}
  runtime.dirty_trade_box_ids = {}

  local processed_ids = {}
  for _, box_id in ipairs(queue) do
    local box_record = runtime.trade_boxes[box_id]
    if box_record then
      processed_ids[#processed_ids + 1] = box_id
      local should_watch = reconcile_order_box(box_record, tick)
      if should_watch then
        trade.mark_box_dirty(box_id)
      end
    end
  end

  runtime.reconcile_stats.processed_total = (runtime.reconcile_stats.processed_total or 0) + #processed_ids
  runtime.reconcile_stats.last_tick = tick
  runtime.reconcile_stats.last_processed_count = #processed_ids
  runtime.reconcile_stats.last_processed_box_ids = processed_ids
  runtime.reconcile_stats.processed_by_box_id = runtime.reconcile_stats.processed_by_box_id or {}
  for _, box_id in ipairs(processed_ids) do
    runtime.reconcile_stats.processed_by_box_id[box_id] = (runtime.reconcile_stats.processed_by_box_id[box_id] or 0) + 1
  end

  if tick % constants.ticks.second == 0 then
    notify_missing_box_for_pending_inserters(tick)
  end

  return #processed_ids
end

return trade
