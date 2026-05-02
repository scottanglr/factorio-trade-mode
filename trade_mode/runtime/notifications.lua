local constants = require("trade_mode.runtime.constants")
local format = require("trade_mode.runtime.format")
local runtime_state = require("trade_mode.runtime.state")

local notifications = {}
local DELIVERY_BLOCKED_COOLDOWN_TICKS = constants.ticks.second * 10

local function localised(key, ...)
  local message = {"trade-mode." .. key}
  local args = {...}
  for index = 1, #args do
    message[#message + 1] = args[index]
  end
  return message
end

local function connected_player(player_index)
  if not game then
    return nil
  end
  local player = game.get_player(player_index)
  if player and player.valid and player.connected then
    return player
  end
  return nil
end

local function delivery_notification_key(inserter_record, reason)
  if not inserter_record or not inserter_record.inserter_id then
    return nil
  end
  return tostring(inserter_record.inserter_id) .. ":" .. tostring(reason)
end

local function should_send_delivery_notification(inserter_record, reason, tick)
  local key = delivery_notification_key(inserter_record, reason)
  if not key then
    return false
  end

  local runtime = runtime_state.runtime()
  runtime.delivery_notification_cooldowns = runtime.delivery_notification_cooldowns or {}
  local now_tick = tick or (game and game.tick) or 0
  local last_tick = runtime.delivery_notification_cooldowns[key]
  if last_tick and (now_tick - last_tick) < DELIVERY_BLOCKED_COOLDOWN_TICKS then
    return false
  end
  runtime.delivery_notification_cooldowns[key] = now_tick
  return true
end

local function location_or_id(entity, fallback_id)
  if entity and entity.valid then
    return format.position(entity)
  end
  return "[" .. tostring(fallback_id) .. "]"
end

function notifications.notify_player(player_index, localised_message)
  local player = connected_player(player_index)
  if not player then
    return false
  end
  player.print(localised_message)
  return true
end

function notifications.notify_trade_box_first_fill(order, supplier_player_index, quantity, box_record)
  if not order or not order.buyer_id or quantity <= 0 then
    return false
  end

  local supplier_name = runtime_state.player_name(supplier_player_index)
  local location = box_record and box_record.entity and box_record.entity.valid and format.position(box_record.entity) or ("[" .. tostring(order.box_id) .. "]")
  return notifications.notify_player(
    order.buyer_id,
    localised(
      "notification-trade-box-first-fill",
      supplier_name,
      quantity,
      order.item_name,
      location
    )
  )
end

function notifications.notify_trade_box_new_seller(order, supplier_player_index, quantity, box_record)
  if not order or not order.buyer_id or quantity <= 0 then
    return false
  end

  local supplier_name = runtime_state.player_name(supplier_player_index)
  local location = box_record and box_record.entity and box_record.entity.valid and format.position(box_record.entity) or ("[" .. tostring(order.box_id) .. "]")
  return notifications.notify_player(
    order.buyer_id,
    localised(
      "notification-trade-box-new-seller",
      supplier_name,
      quantity,
      order.item_name,
      location
    )
  )
end

function notifications.notify_inserter_delivery_missing_box(inserter_record, item_name, box_id, tick)
  if not inserter_record or not inserter_record.owner_player_index then
    return false
  end
  if not should_send_delivery_notification(inserter_record, "missing-box", tick) then
    return false
  end

  return notifications.notify_player(
    inserter_record.owner_player_index,
    localised(
      "notification-inserter-delivery-blocked-missing-box",
      location_or_id(inserter_record.entity, inserter_record.inserter_id),
      item_name or {"trade-mode.unknown"},
      "[" .. tostring(box_id) .. "]"
    )
  )
end

function notifications.notify_inserter_delivery_price_below_minimum(
  inserter_record,
  item_name,
  box_record,
  settled_unit_price,
  min_unit_price,
  tick
)
  if
    not inserter_record or
    not inserter_record.owner_player_index or
    settled_unit_price == nil or
    min_unit_price == nil
  then
    return false
  end
  if not should_send_delivery_notification(inserter_record, "price-below-minimum", tick) then
    return false
  end

  local box_id = box_record and box_record.box_id or inserter_record.pending_box_id
  local box_label = box_record and location_or_id(box_record.entity, box_id) or ("[" .. tostring(box_id) .. "]")
  return notifications.notify_player(
    inserter_record.owner_player_index,
    localised(
      "notification-inserter-delivery-blocked-price-below-minimum",
      location_or_id(inserter_record.entity, inserter_record.inserter_id),
      item_name or {"trade-mode.unknown"},
      box_label,
      format.localised_money(settled_unit_price),
      format.localised_money(min_unit_price)
    )
  )
end

function notifications.notify_contract_assigned(contract, assignee_player_index)
  if not contract or not contract.creator_id then
    return false
  end

  return notifications.notify_player(
    contract.creator_id,
    localised(
      "notification-contract-assigned",
      runtime_state.player_name(assignee_player_index),
      contract.title
    )
  )
end

return notifications
