local entities = require("trade_mode.runtime.entities")
local ledger = require("trade_mode.core.ledger")
local orders = require("trade_mode.core.orders")
local shops = require("trade_mode.runtime.shops")
local state = require("trade_mode.runtime.state")
local util = require("trade_mode.core.util")

local alerts = {}
local status = defines.entity_status
local unavailable = {
  [status.no_fuel] = true,
  [status.no_power] = true,
  [status.low_power] = true,
  [status.not_plugged_in_electric_network] = true,
  [status.marked_for_deconstruction] = true,
  [status.waiting_for_space_in_destination] = true,
  [status.waiting_to_clear_drop_slots] = true,
  [status.waiting_for_target_to_be_built] = true,
}

local belt_types = {["transport-belt"] = true, ["underground-belt"] = true, splitter = true}

local function target_at(arm, position)
  -- Factorio can leave the target unset until the arm starts a transfer.
  for _, entity in ipairs(arm.surface.find_entities_filtered{position = position}) do
    if belt_types[entity.type] or entity.get_inventory(defines.inventory.chest) then return entity end
  end
end

local function can_drop(arm, target, stack)
  if not target then return true end
  if belt_types[target.type] then
    local line, position = target.get_item_insert_specification(arm.drop_position)
    return target.get_transport_line(line).can_insert_at(position)
  end
  return target.can_insert(stack)
end

local function can_work(arm, record)
  if not arm.active or arm.disabled_by_control_behavior or arm.held_stack.valid_for_read or unavailable[arm.status] then
    return false
  end
  if arm.disabled_by_script then
    -- Trade Mode itself disables delivery arms until an offer is accepted.
    if not record or not record.budget_applied or record.original_disabled_by_script then return false end
    if arm.electric_buffer_size and arm.energy <= 0 then return false end
  end
  local burner = arm.burner
  return not burner or burner.remaining_burning_fuel > 0 or not burner.inventory.is_empty()
end

local function has_delivery_stock(arm, stack)
  local source = arm.pickup_target or target_at(arm, arm.pickup_position)
  if not source then
    for _, item in ipairs(arm.surface.find_entities_filtered{
      type = "item-entity", position = arm.pickup_position, radius = 0.6,
    }) do
      if entities.matches_order_item(item.stack, stack.name) then return true end
    end
    return false
  end
  if belt_types[source.type] then
    for i = 1, source.get_max_transport_line_index() do
      if source.get_transport_line(i).get_item_count(stack) > 0 then return true end
    end
    return false
  end
  local inventory = source.get_output_inventory() or source.get_inventory(defines.inventory.chest)
  return inventory and inventory.get_item_count(stack) > 0
end

local function selected_items(arm, saved)
  local items = {}
  local mode
  -- The delivery safeguard can temporarily replace the player's filters.
  if saved then
    if saved.enabled then
      mode = saved.mode
      for _, filter in pairs(saved.slots) do items[filter.name] = true end
    end
  elseif arm.use_filters then
    mode = arm.inserter_filter_mode
    for slot = 1, arm.filter_slot_count do
      local filter = arm.get_filter(slot)
      if filter then items[filter.name] = true end
    end
  end
  return items, mode
end

local function needs_purchase_setup(arm, shop, record)
  if not can_work(arm) then return false end
  local approval = shops.approval(arm, shop)
  local items, mode = selected_items(arm, record and record.delivery_filters)
  local wallet = state.wallet_id_for_force(arm.force.name)
  local balance = wallet and ledger.get_balance(state.root().ledger, wallet) or 0
  local stock = shop.entity.get_inventory(defines.inventory.chest)
  local target = arm.drop_target or target_at(arm, arm.drop_position)
  local configured, needs_setup, unapproved = false, false, false
  for item, price in pairs(shop.prices) do
    local accepted = approval and approval.prices[item]
    local ready = accepted and price <= accepted and mode == "whitelist" and items[item]
    local stack = {name = item, quality = "normal", count = 1}
    configured = configured or ready
    if (arm.force == shop.entity.force or balance >= price) and stock.get_item_count(stack) > 0
      and can_drop(arm, target, stack) then
      if ready then return false end
      if accepted then needs_setup = true else unapproved = true end
    end
  end
  return needs_setup or (not configured and unapproved)
end

local function needs_delivery_approval(record, box, listings)
  local arm = record.entity
  if not can_work(arm, record) then return false end
  local items, mode = selected_items(arm, record.delivery_filters)
  local needs_approval = false
  for _, order in ipairs(listings) do
    if order.status == "active" then
      local item = order.item_name
      local selected = not mode or (mode == "whitelist" and items[item]) or (mode == "blacklist" and not items[item])
      if selected then
        local wallet = state.order_wallet_id(order) or order.buyer_id
        local stack = {name = item, quality = "normal", count = 1}
        if ledger.get_balance(state.root().ledger, wallet) >= order.unit_price
          and box.entity.can_insert(stack) and has_delivery_stock(arm, stack) then
          if entities.inserter_accepts_order(record, order) then return false end
          needs_approval = true
        end
      end
    end
  end
  return needs_approval
end

function alerts.refresh()
  local root = state.root()
  local runtime = state.runtime()
  local wanted = {}
  for _, shop in pairs(runtime.market_chests) do
    local chest = shop.entity
    if chest.valid and chest.name == shops.sell and next(shop.prices) then
      -- Covers standard and long-handed arms without scanning the whole factory.
      for _, arm in ipairs(chest.surface.find_entities_filtered({position = chest.position, radius = 3, type = "inserter"})) do
        local id = util.id_key(arm.unit_number)
        if id and shops.at_pickup(arm) == shop and needs_purchase_setup(arm, shop, runtime.inserters[id]) then
          wanted[id] = arm
        end
      end
    end
  end

  for id, box in pairs(runtime.trade_boxes) do
    if box.entity.valid and box.budget_inserters and next(box.budget_inserters) then
      local listings = orders.for_box(root.orders, id)
      for arm_id in pairs(box.budget_inserters) do
        local record = runtime.inserters[arm_id]
        if not wanted[arm_id] and record and record.entity.valid and needs_delivery_approval(record, box, listings) then
          wanted[arm_id] = record.entity
        end
      end
    end
  end

  local markers = runtime.inserter_alerts or {}
  for id, marker in pairs(markers) do
    if not wanted[id] then
      if marker.valid then marker.destroy() end
      markers[id] = nil
    end
  end
  for id, arm in pairs(wanted) do
    local marker = markers[id]
    if not marker or not marker.valid then
      markers[id] = rendering.draw_sprite({
        sprite = "item/coin",
        surface = arm.surface,
        target = {entity = arm, offset = {0.27, -0.43}},
        sprite_width = 0.52,
        sprite_height = 0.52,
        blink_interval = 30,
        forces = {arm.force},
      })
    elseif (marker.forces or {})[1] ~= arm.force then
      marker.forces = {arm.force}
    end
  end
  runtime.inserter_alerts = markers
end

return alerts
