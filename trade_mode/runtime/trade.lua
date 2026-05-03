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

local function clear_manual_hint(box_id)
  runtime_state.runtime().manual_insertions[box_id] = nil
end

local function set_manual_hint(box_id, hint)
  runtime_state.runtime().manual_insertions[box_id] = hint
end

local function find_manual_source(box_id, order, tick)
  local hint = runtime_state.runtime().manual_insertions[box_id]
  if hint and hint.tick >= (tick - 2) and hint.item_name == order.item_name then
    clear_manual_hint(box_id)
    return {
      kind = "manual",
      player_index = hint.player_index,
    }
  end

  local matching = {}
  for player_index, record in pairs(runtime_state.runtime().players) do
    if record.opened_trade_box_id == box_id and record.last_inventory_change_tick and record.last_inventory_change_tick >= (tick - 2) then
      matching[#matching + 1] = player_index
    end
  end

  table.sort(matching)
  if #matching == 1 then
    return {
      kind = "manual",
      player_index = matching[1],
    }
  end

  return nil
end

local function find_automated_source(box_record, order, tick)
  local pending = entities.find_pending_inserter_owner(box_record, order, tick)
  if pending and pending.owner_player_index then
    return {
      kind = "inserter",
      player_index = pending.owner_player_index,
      inserter_record = pending,
    }
  end

  local nearby = entities.find_nearby_inserter_records(box_record)
  local owned = {}
  for _, inserter_record in ipairs(nearby) do
    if inserter_record.owner_player_index then
      owned[#owned + 1] = inserter_record
    end
  end

  if #owned == 1 then
    return {
      kind = "inserter",
      player_index = owned[1].owner_player_index,
      inserter_record = owned[1],
    }
  end

  return nil
end

local function refund_to_player(box_record, item_name, quantity, player_index)
  local inventory = box_inventory(box_record)
  inventory.remove({name = item_name, count = quantity})
  local player = game.players[player_index]
  if player and player.valid then
    local inserted = player.insert({name = item_name, count = quantity})
    if inserted < quantity then
      box_record.entity.surface.spill_item_stack({
        position = player.position,
        stack = {name = item_name, count = quantity - inserted},
        enable_looted = false,
      })
    end
  else
    box_record.entity.surface.spill_item_stack({
      position = box_record.entity.position,
      stack = {name = item_name, count = quantity},
      enable_looted = false,
    })
  end
end

local function refund_unknown_source(box_record, item_name, quantity)
  local inventory = box_inventory(box_record)
  inventory.remove({name = item_name, count = quantity})
  box_record.entity.surface.spill_item_stack({
    position = box_record.entity.position,
    stack = {name = item_name, count = quantity},
    enable_looted = false,
  })
end

local function refund_to_inserter_source(box_record, item_name, quantity, inserter_record)
  local inventory = box_inventory(box_record)
  inventory.remove({name = item_name, count = quantity})

  local inserter = inserter_record and inserter_record.entity
  if inserter and inserter.valid and inserter.pickup_target and inserter.pickup_target.valid then
    local target = inserter.pickup_target
    local target_inventory =
      target.get_inventory(defines.inventory.chest) or
      target.get_output_inventory() or
      target.get_inventory(defines.inventory.furnace_source) or
      target.get_inventory(defines.inventory.assembling_machine_input)

    if target_inventory and target_inventory.valid then
      local inserted = target_inventory.insert({name = item_name, count = quantity})
      if inserted == quantity then
        return
      end
      quantity = quantity - inserted
    end
  end

  local spill_position = inserter and inserter.valid and inserter.pickup_position or box_record.entity.position
  box_record.entity.surface.spill_item_stack({
    position = spill_position,
    stack = {name = item_name, count = quantity},
    enable_looted = false,
  })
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

local function settlement_unit_price(source, order)
  if source.kind ~= "inserter" then
    return order.unit_price
  end

  local locked_price = source.inserter_record and source.inserter_record.pending_unit_price
  if util.is_positive_integer(locked_price) then
    return locked_price
  end

  return order.unit_price
end

local function notify_missing_box_for_pending_inserters(tick)
  local runtime = runtime_state.runtime()
  local freshness_window_ticks = constants.ticks.second * 2
  for _, inserter_record in pairs(runtime.inserters) do
    if inserter_record.pending_box_id ~= nil and inserter_record.pending_item_name ~= nil then
      local last_seen_tick = inserter_record.last_seen_tick or 0
      if last_seen_tick >= (tick - freshness_window_ticks) then
        local box_record = runtime.trade_boxes[inserter_record.pending_box_id]
        if not box_record or not box_record.entity or not box_record.entity.valid then
          notifications.notify_inserter_delivery_missing_box(
            inserter_record,
            inserter_record.pending_item_name,
            inserter_record.pending_box_id,
            tick
          )
          entities.clear_inserter_pending(inserter_record)
        end
      end
    end
  end
end

local function notify_price_below_minimum_for_pending_inserters(tick)
  local runtime = runtime_state.runtime()
  local root = runtime_state.root()
  local freshness_window_ticks = constants.ticks.second * 2
  for _, inserter_record in pairs(runtime.inserters) do
    if inserter_record.pending_box_id ~= nil and inserter_record.pending_item_name ~= nil then
      local last_seen_tick = inserter_record.last_seen_tick or 0
      if last_seen_tick >= (tick - freshness_window_ticks) then
        local box_record = runtime.trade_boxes[inserter_record.pending_box_id]
        local order = box_record and orders.get_by_box_id(root.orders, box_record.box_id) or nil
        if order and order.status == "active" and order.item_name == inserter_record.pending_item_name then
          local min_unit_price = entities.inserter_min_unit_price(inserter_record)
          if min_unit_price ~= nil then
            local locked_unit_price = inserter_record.pending_unit_price
            local settled_unit_price = util.is_positive_integer(locked_unit_price) and locked_unit_price or order.unit_price
            if settled_unit_price < min_unit_price then
              notifications.notify_inserter_delivery_price_below_minimum(
                inserter_record,
                order.item_name,
                box_record,
                settled_unit_price,
                min_unit_price,
                tick
              )
            end
          end
        end
      end
    end
  end
end

local function reconcile_order_box(box_record, tick)
  if not box_record.entity.valid then
    entities.unregister_trade_box(box_record.box_id)
    return false
  end

  local root = runtime_state.root()
  local order = orders.get_by_box_id(root.orders, box_record.box_id)
  if not order then
    box_record.tracked_item_count = 0
    box_record.last_known_item_name = nil
    entities.release_inserter_budget(box_record)
    return false
  end

  box_record.last_known_item_name = order.item_name
  entities.sync_box_filters(box_record.box_id)
  local nearby_inserters = entities.capture_inserter_candidates(box_record, order, tick)
  if order.status == "active" then
    entities.set_inserter_budget(box_record, order, nearby_inserters)
  else
    entities.release_inserter_budget(box_record, nearby_inserters)
  end
  local should_watch = order.status == "active" and #nearby_inserters > 0

  local inventory = box_inventory(box_record)
  local current_count = inventory.get_item_count(order.item_name)
  local delta = current_count - (box_record.tracked_item_count or 0)
  if delta <= 0 then
    box_record.tracked_item_count = current_count
    return should_watch
  end

  local source = find_manual_source(box_record.box_id, order, tick)
  if not source then
    local pending = entities.find_pending_inserter_owner(box_record, order, tick, nearby_inserters)
    if pending and pending.owner_player_index then
      source = {
        kind = "inserter",
        player_index = pending.owner_player_index,
        inserter_record = pending,
      }
    else
      source = find_automated_source(box_record, order, tick)
    end
  end

  if not source then
    refund_unknown_source(box_record, order.item_name, delta)
    box_record.tracked_item_count = inventory.get_item_count(order.item_name)
    return should_watch
  end

  local settled_unit_price = settlement_unit_price(source, order)
  if source.kind == "inserter" then
    local min_unit_price = entities.inserter_min_unit_price(source.inserter_record)
    if min_unit_price == nil or settled_unit_price < min_unit_price then
      if min_unit_price ~= nil and settled_unit_price < min_unit_price then
        notifications.notify_inserter_delivery_price_below_minimum(
          source.inserter_record,
          order.item_name,
          box_record,
          settled_unit_price,
          min_unit_price,
          tick
        )
      end
      refund_excess(box_record, source, order.item_name, delta)
      entities.clear_inserter_pending(source.inserter_record)
      box_record.tracked_item_count = inventory.get_item_count(order.item_name)
      return should_watch
    end
  end

  local buyer_wallet_id = runtime_state.order_wallet_id(order) or order.buyer_id
  local affordable_quantity = math.floor(ledger.get_balance(root.ledger, buyer_wallet_id) / settled_unit_price)
  local settled_quantity = math.min(delta, affordable_quantity)
  local overflow_quantity = delta - settled_quantity

  if settled_quantity <= 0 then
    refund_excess(box_record, source, order.item_name, delta)
    if source.kind == "inserter" then
      entities.clear_inserter_pending(source.inserter_record)
    end
    box_record.tracked_item_count = inventory.get_item_count(order.item_name)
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
      runtime_state.order_force_name(order) or box_record.entity.force.name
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
    entities.clear_inserter_pending(source.inserter_record)
  end

  box_record.tracked_item_count = inventory.get_item_count(order.item_name)
  return should_watch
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

function trade.note_inventory_change(player_index, tick)
  player_record(player_index).last_inventory_change_tick = tick
end

function trade.note_trade_box_context(player_index, box_entity)
  local record = player_record(player_index)
  if box_entity and box_entity.valid and box_entity.name == constants.entity_name then
    record.opened_trade_box_id = util.id_key(box_entity.unit_number)
  else
    record.opened_trade_box_id = nil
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

function trade.handle_player_drop_into_entity(event)
  if not event.entity or not event.entity.valid or event.entity.name ~= constants.entity_name then
    return
  end

  local root = runtime_state.root()
  local order = orders.get_by_box_id(root.orders, util.id_key(event.entity.unit_number))
  if not order then
    return
  end

  trade.note_manual_insertion(event.player_index, event.entity, order.item_name, 1, event.tick)
  trade.note_inventory_change(event.player_index, event.tick)
  reconcile_order_box(entities.register_trade_box(event.entity), event.tick)
end

function trade.handle_player_fast_transfer(event)
  if not event.entity or not event.entity.valid or event.entity.name ~= constants.entity_name or not event.from_player then
    return
  end

  local record = entities.register_trade_box(event.entity)
  local order = orders.get_by_box_id(runtime_state.root().orders, record.box_id)
  if not order then
    return
  end

  local inventory = box_inventory(record)
  local current_count = inventory.get_item_count(order.item_name)
  local delta = current_count - (record.tracked_item_count or 0)
  if delta > 0 then
    trade.note_manual_insertion(event.player_index, event.entity, order.item_name, delta, event.tick)
  end
  trade.note_inventory_change(event.player_index, event.tick)
  reconcile_order_box(record, event.tick)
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
    notify_price_below_minimum_for_pending_inserters(tick)
  end

  return #processed_ids
end

return trade
