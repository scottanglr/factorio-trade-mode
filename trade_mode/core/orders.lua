local ledger = require("trade_mode.core.ledger")
local pricing = require("trade_mode.core.pricing")
local util = require("trade_mode.core.util")

local orders = {}

local VALID_STATUSES = {
  active = true,
  paused = true,
  cancelled = true,
}

local function assert_wallet_id(value, field_name)
  if util.is_positive_integer(value) then
    return
  end
  if type(value) == "string" and value ~= "" then
    return
  end
  error(field_name .. " must be a positive integer or non-empty string")
end

local function ensure_state(state)
  state.next_id = state.next_id or 1
  state.by_id = state.by_id or {}
  state.by_box_id = state.by_box_id or {}
  if not state.box_items then
    state.box_items = {}
    for box, id in pairs(state.by_box_id) do
      local order = state.by_id[id]
      if order then state.box_items[box] = {[order.item_name] = id} end
    end
  end
  return state
end

local function normalize_box_id(box_id)
  return util.id_key(box_id)
end

local function seller_key(player_id)
  return tostring(util.id_key(player_id))
end

local function validate_status(status)
  if not VALID_STATUSES[status] then
    error("invalid order status")
  end
end

local function get_order(state, order_id)
  ensure_state(state)
  util.assert_positive_integer(order_id, "order_id")
  return state.by_id[order_id]
end

function orders.create_order(state, fields)
  ensure_state(state)
  util.assert_positive_integer(fields.buyer_id, "buyer_id")
  util.assert_non_empty_string(fields.item_name, "item_name")
  pricing.validate_unit_price(fields.unit_price)
  if fields.buyer_wallet_id ~= nil then
    assert_wallet_id(fields.buyer_wallet_id, "buyer_wallet_id")
  end

  local box_id = normalize_box_id(fields.box_id)
  local items = state.box_items[box_id] or {}
  if items[fields.item_name] then
    return {
      ok = false,
      error = "box_already_has_order",
    }
  end

  local order = {
    id = state.next_id,
    box_id = box_id,
    buyer_id = fields.buyer_id,
    buyer_wallet_id = fields.buyer_wallet_id or fields.buyer_id,
    force_name = fields.force_name,
    item_name = fields.item_name,
    unit_price = fields.unit_price,
    status = "active",
    created_tick = fields.tick or 0,
    updated_tick = fields.tick or 0,
    last_trade_tick = nil,
    last_trade_unit_price = nil,
    last_trade_total = 0,
    last_recipient_id = nil,
    total_traded = 0,
    total_units_traded = 0,
    first_fill_notified = false,
    seller_first_fill_notified = {},
  }

  state.by_id[order.id] = order
  items[order.item_name] = order.id
  state.box_items[box_id] = items
  state.by_box_id[box_id] = state.by_box_id[box_id] or order.id
  state.next_id = state.next_id + 1
  return {
    ok = true,
    order = order,
  }
end

function orders.get_by_id(state, order_id)
  return get_order(state, order_id)
end

function orders.get_by_box_id(state, box_id, item_name)
  ensure_state(state)
  local key = normalize_box_id(box_id)
  if item_name then return state.by_id[(state.box_items[key] or {})[item_name]] end
  local order_id = state.by_box_id[key]
  if order_id == nil then
    return nil
  end

  return state.by_id[order_id]
end

function orders.for_box(state, box_id)
  ensure_state(state)
  local list = {}
  for _, id in pairs(state.box_items[normalize_box_id(box_id)] or {}) do
    list[#list + 1] = state.by_id[id]
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  return list
end

function orders.update_order(state, order_id, fields)
  local order = get_order(state, order_id)
  if not order then
    return {
      ok = false,
      error = "order_not_found",
    }
  end

  if fields.item_name ~= nil then
    util.assert_non_empty_string(fields.item_name, "item_name")
    if order.item_name ~= fields.item_name then
      local items = state.box_items[order.box_id]
      if not items or items[fields.item_name] then return {ok = false, error = "box_already_has_order"} end
      items[order.item_name] = nil
      items[fields.item_name] = order.id
      order.first_fill_notified = false
      order.seller_first_fill_notified = {}
    end
    order.item_name = fields.item_name
  end

  if fields.unit_price ~= nil then
    pricing.validate_unit_price(fields.unit_price)
    order.unit_price = fields.unit_price
  end

  if fields.status ~= nil then
    validate_status(fields.status)
    order.status = fields.status
  end

  if fields.buyer_wallet_id ~= nil then
    assert_wallet_id(fields.buyer_wallet_id, "buyer_wallet_id")
    order.buyer_wallet_id = fields.buyer_wallet_id
  end

  if fields.tick ~= nil then
    order.updated_tick = fields.tick
  end

  return {
    ok = true,
    order = order,
  }
end

function orders.cancel_order(state, order_id, tick)
  local order = get_order(state, order_id)
  if not order then
    return {
      ok = false,
      error = "order_not_found",
    }
  end

  order.status = "cancelled"
  order.updated_tick = tick or order.updated_tick
  order.cancelled_tick = tick or order.updated_tick
  local items = state.box_items[order.box_id]
  if items and items[order.item_name] == order.id then
    items[order.item_name] = nil
    local first = orders.for_box(state, order.box_id)[1]
    state.by_box_id[order.box_id] = first and first.id
    if not first then state.box_items[order.box_id] = nil end
  end

  return {
    ok = true,
    order = order,
  }
end

function orders.set_status(state, order_id, status, tick)
  validate_status(status)
  if status == "cancelled" then
    return orders.cancel_order(state, order_id, tick)
  end

  return orders.update_order(state, order_id, {
    status = status,
    tick = tick,
  })
end

function orders.list_current(state)
  ensure_state(state)
  local list = {}
  for _, order in pairs(state.by_id) do
    if order.status ~= "cancelled" then
      list[#list + 1] = order
    end
  end

  table.sort(list, function(left, right)
    if left.item_name ~= right.item_name then
      return left.item_name < right.item_name
    end
    if left.unit_price ~= right.unit_price then
      return left.unit_price < right.unit_price
    end
    return left.box_id < right.box_id
  end)

  return list
end

function orders.count_active(state)
  ensure_state(state)
  local count = 0
  for _, order in pairs(state.by_id) do
    if order.status == "active" then
      count = count + 1
    end
  end
  return count
end

function orders.settle_insert(state, ledger_state, order_id, recipient_id, quantity, tick, recipient_wallet_id, unit_price_override)
  local order = get_order(state, order_id)
  util.assert_positive_integer(recipient_id, "recipient_id")
  util.assert_positive_integer(quantity, "quantity")
  if recipient_wallet_id ~= nil then
    assert_wallet_id(recipient_wallet_id, "recipient_wallet_id")
  end
  if unit_price_override ~= nil then
    pricing.validate_unit_price(unit_price_override)
  end

  if not order then
    return {
      ok = false,
      error = "order_not_found",
    }
  end

  if order.status ~= "active" then
    return {
      ok = false,
      error = "order_not_active",
      status = order.status,
    }
  end

  local unit_price = unit_price_override or order.unit_price
  local total = unit_price * quantity
  local buyer_wallet_id = order.buyer_wallet_id or order.buyer_id
  local recipient_target_wallet_id = recipient_wallet_id or recipient_id
  local transfer = ledger.transfer(
    ledger_state,
    buyer_wallet_id,
    recipient_target_wallet_id,
    total,
    "buy_order:" .. tostring(order.id)
  )

  if not transfer.ok then
    return {
      ok = false,
      error = transfer.error,
      total = total,
      order = order,
    }
  end

  order.updated_tick = tick or order.updated_tick
  order.last_trade_tick = tick or order.last_trade_tick
  order.last_trade_unit_price = unit_price
  order.last_trade_total = total
  order.last_recipient_id = recipient_id
  order.total_traded = order.total_traded + total
  order.total_units_traded = order.total_units_traded + quantity

  return {
    ok = true,
    total = total,
    unit_price = unit_price,
    order = order,
    from_balance = transfer.from_balance,
    to_balance = transfer.to_balance,
  }
end

function orders.normalize(state)
  ensure_state(state)
  for _, order in pairs(state.by_id) do
    if order.buyer_wallet_id == nil then
      order.buyer_wallet_id = order.buyer_id
    end
    if order.first_fill_notified == nil then
      order.first_fill_notified = (order.total_units_traded or 0) > 0
    end
    if order.seller_first_fill_notified == nil then
      order.seller_first_fill_notified = {}
      if util.is_positive_integer(order.last_recipient_id) then
        order.seller_first_fill_notified[seller_key(order.last_recipient_id)] = true
      end
    end
    if order.last_trade_unit_price ~= nil then
      pricing.validate_unit_price(order.last_trade_unit_price)
    end
  end
  return state
end

function orders.is_first_fill_for_seller(order, seller_player_index)
  util.assert_positive_integer(seller_player_index, "seller_player_index")
  order.seller_first_fill_notified = order.seller_first_fill_notified or {}
  return order.seller_first_fill_notified[seller_key(seller_player_index)] ~= true
end

function orders.mark_first_fill_for_seller(order, seller_player_index)
  util.assert_positive_integer(seller_player_index, "seller_player_index")
  order.seller_first_fill_notified = order.seller_first_fill_notified or {}
  order.seller_first_fill_notified[seller_key(seller_player_index)] = true
end

return orders
