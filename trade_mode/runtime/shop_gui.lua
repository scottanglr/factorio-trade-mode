local shops = require("trade_mode.runtime.shops")
local ledger = require("trade_mode.core.ledger")
local util = require("trade_mode.core.util")
local state = require("trade_mode.runtime.state")
local entities = require("trade_mode.runtime.entities")
local orders = require("trade_mode.core.orders")
local trade = require("trade_mode.runtime.trade")
local format = require("trade_mode.runtime.format")
local prices = require("trade_mode.suggested-prices-config")

local panel = {}
local function label(key, ...)
  return {"trade-mode." .. key, ...}
end

local function item_label(item)
  return {"", "[item=" .. item .. "] ", prototypes.item[item].localised_name}
end

local function button(parent, caption, action, tags)
  tags = tags or {}
  tags.market_action = action
  return parent.add({type = "button", caption = caption, tags = tags})
end

local function sorted_items(map)
  local items = {}
  for item in pairs(map) do
    if prototypes.item[item] then items[#items + 1] = item end
  end
  table.sort(items)
  return items
end

function panel.close(player)
  local frame = player.gui.screen.trade_shop
  if frame then frame.destroy() end
end

local function current(player)
  local frame = player.gui.screen.trade_shop
  if not frame then return end
  local shop = state.runtime().market_chests[frame.tags.chest]
  if not shop or not shop.entity.valid or frame.tags.owner ~= (player.force == shop.entity.force) then
    frame.destroy()
    return
  end
  return frame, shop
end

local function heading(parent, key)
  return parent.add({type = "label", style = "bold_label", caption = label(key)})
end

local function price_text(price)
  return price and format.localised_money(price) or "—"
end

local function reachable(player, chest)
  return player.controller_type ~= defines.controllers.remote and player.can_reach_entity(chest)
end

local function shop_items(shop, stock, owner)
  local items = {}
  for name in pairs(shop.prices) do
    if prototypes.item[name] and stock.get_item_count{name=name,quality="normal"} > 0 then items[name] = true end
  end
  local extra = {}
  if owner then
    for _, stack in ipairs(stock.get_contents()) do
      if stack.quality == "normal" then
        items[stack.name] = true
      else
        extra[#extra + 1] = stack
      end
    end
  end
  return sorted_items(items), extra
end

-- Keep the scroll position and live buttons while stock, prices and balances change.
local function listing_grid(rows, items, owner)
  local key = table.concat(items, "|")
  if rows.grid and rows.tags.key == key then return rows.grid end
  rows.clear()
  rows.tags = {key = key}
  local grid = rows.add({type = "table", name = "grid", column_count = 5})
  grid.style.horizontal_spacing = 16
  grid.style.vertical_spacing = 6
  grid.style.horizontally_stretchable = true
  grid.draw_horizontal_line_after_headers = true
  for _, title in ipairs({"item", "available", "unit-price", "rrp-short", owner and "manage" or "purchase"}) do
    heading(grid, title)
  end
  for index, item in ipairs(items) do
    local id = tostring(index)
    local name = grid.add({type = "label", caption = item_label(item)})
    name.style.minimal_width = 150
    name.style.maximal_width = 210
    name.tooltip = prototypes.item[item].localised_name
    grid.add({type = "label", name = "stock" .. id})
    grid.add({type = "label", name = "price" .. id, style = "bold_label"})
    grid.add({type = "label", caption = price_text(prices[item])})
    local actions = grid.add({type = "flow", direction = "horizontal", name = "actions" .. id})
    if owner then
      button(actions, label("edit-price"), "edit", {item = item})
      button(actions, label("take"), "take", {item = item})
      button(actions, label("unlist"), "unlist", {item = item})
    else
      local buy = button(actions, "", "take", {item = item})
      buy.style = "confirm_button"
      buy.style.minimal_width = 175
      button(actions, label("max"), "max", {item = item})
      button(actions, "Stack", "quantity", {item=item,count=prototypes.item[item].stack_size})
    end
  end
  grid.visible = #items > 0
  return grid
end

function panel.refresh(player)
  local frame, shop = current(player)
  if not frame then return end
  if not frame.notice then panel.open(player, shop) return end
  local owner = frame.tags.owner
  local stock = shops.inventory(shop.entity)
  local inventory = player.get_main_inventory()
  local nearby = inventory and reachable(player, shop.entity)
  local count = tonumber(frame.quantity.amount.text) or 0
  for _, control in ipairs(frame.quantity.children) do
    if control.tags.market_action == "quantity" then control.toggled = control.tags.count == count end
  end
  local balance = state.player_balance(player.index)
  frame.balance.caption = label("shop-wallet", balance)
  local items, extra = shop_items(shop, stock, owner)
  local selected = frame.tags.selected
  for i, item in ipairs(items) do
    if item == selected then
      table.remove(items, i)
      table.insert(items, 1, item)
      break
    end
  end
  local grid = listing_grid(frame.rows, items, owner)
  frame.notice.caption = ""
  if not nearby then frame.notice.caption = label("out-of-reach")
  elseif count < 1 then frame.notice.caption = label("invalid-count")
  elseif #items == 0 then frame.notice.caption = label("empty-shop") end
  if owner then
    local item = frame.form.item.elem_value
    local rrp = prices[item]
    local carried = item and inventory and inventory.get_item_count({name = item, quality = "normal"}) or 0
    frame.details.caption = item and label("stock-details", carried, price_text(rrp)) or label("select-stock")
    local price = tonumber(frame.form.price.text)
    frame.form.suggest.enabled = rrp ~= nil
    frame.form.list.enabled = item ~= nil and price ~= nil and price > 0 and price <= 2147483647
    frame.form.list.caption = label(shop.prices[item] and "update-price" or "list-item")
    frame.quantity.stock.enabled = nearby and carried > 0 and count > 0 or false
    frame.quantity.stock.caption = label("stock-count", math.min(carried, count))
  end
  for index, item in ipairs(items) do
    local price = shop.prices[item]
    local available = stock.get_item_count({name = item, quality = "normal"})
    grid["stock" .. index].caption = tostring(available)
    grid["price" .. index].caption = price and price_text(price) or label("unlisted")
    local actions = grid["actions" .. index].children
    if owner then
      actions[1].toggled = frame.form.item.elem_value == item
      actions[2].enabled = nearby and available > 0 and count > 0 or false
      actions[2].caption = label("take-count", math.min(available, count))
      actions[3].visible = price ~= nil
      actions[3].tags = {market_action = "unlist", item = item, price = price}
    else
      local buy, max = actions[1], actions[2]
      local space = inventory and inventory.get_insertable_count({name = item, quality = "normal"}) or 0
      local limit = math.min(available, math.floor(balance / price), space)
      local reason
      if available == 0 then reason = "sold-out"
      elseif not nearby then reason = "move-closer"
      elseif count < 1 then reason = "invalid-count"
      elseif count > available then reason = "short-stock"
      elseif count > space then reason = "short-space"
      elseif count * price > balance then reason = "low-balance" end
      buy.enabled = reason == nil
      buy.caption = reason and label(reason) or label("buy-total", count, count * price)
      buy.tooltip = reason and label(reason) or label("checkout-preview", limit, balance - count * price)
      buy.tags = {market_action = "take", item = item, price = price, count = count}
      max.enabled = nearby and limit > 0 or false
      max.caption = label("max-count", limit)
      max.tooltip = label("max-help")
      max.tags = {market_action = "max", item = item, count = limit}
    end
  end
  if owner then
    frame.extra.clear()
    for _, stack in ipairs(extra) do
      button(frame.extra, {"", item_label(stack.name), " (", stack.quality, ") × ", stack.count, "  ", label("take")},
        "take", {item = stack.name, quality = stack.quality}).enabled = nearby and count > 0 or false
    end
    frame.extra.visible = #extra > 0
  end
end

function panel.open(player, shop, selected)
  panel.close(player)
  local owner = shop.entity.force == player.force
  local frame = player.gui.screen.add({type = "frame", direction = "vertical", name = "trade_shop",
    tags = {chest = shop.entity.unit_number, owner = owner, selected = selected}})
  frame.style.minimal_width = 610
  local title = frame.add({type = "flow", direction = "horizontal"})
  title.drag_target = frame
  title.add({type = "label", style = "frame_title", caption = {"", shop.entity.localised_name, " · ", shop.entity.force.name}}).ignored_by_interaction = true
  local drag = title.add({type = "empty-widget", style = "draggable_space_header"})
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  drag.drag_target = frame
  title.add({type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
    tooltip = label("shop-close"), tags = {market_action = "close"}})
  frame.add({type = "label", name = "balance", style = "bold_label"})
  frame.add({type = "label", caption = format.position(shop.entity)})
  if owner then
    frame.add{type="checkbox",name="trade_enabled",state=true,caption="Allow other teams to purchase",tags={unit=shop.entity.unit_number}}
    heading(frame,"global-prices")
    local form = frame.add({type = "flow", name = "form", direction = "horizontal"})
    form.style.vertical_align = "center"
    form.add({type = "choose-elem-button", name = "item", elem_type = "item"}).elem_value = selected
    form.add({type = "label", caption = label("unit-price")})
    form.add({type = "textfield", name = "price", text = tostring(shop.prices[selected] or prices[selected] or ""),
      numeric = true, allow_decimal = false, allow_negative = false}).style.width = 95
    form.add({type = "button", name = "suggest", caption = label("use-rrp"), tags = {market_action = "suggest"}})
    form.add({type = "button", name = "list", style = "confirm_button", tags = {market_action = "price"}})
    frame.add({type = "label", name = "details", tooltip = label("stock-hint")})
  end
  local quantity = frame.add({type = "flow", direction = "horizontal", name = "quantity"})
  quantity.style.vertical_align = "center"
  quantity.add({type = "label", caption = label("quantity")})
  quantity.add({type = "textfield", name = "amount", text = "1", numeric = true, allow_negative = false,
    allow_decimal = false}).style.width = 75
  for _, n in ipairs({1, 10, 50, 100}) do
    button(quantity, tostring(n), "quantity", {count = n}).style.width = 48
  end
  if owner then quantity.add({type = "button", name = "stock", tags = {market_action = "stock"}}) end
  local rows = frame.add({type = "scroll-pane", name = "rows", direction = "vertical", vertical_scroll_policy = "auto-and-reserve-space"})
  rows.style.maximal_height = math.max(125, math.min(400, player.display_resolution.height / player.display_scale - 360))
  rows.style.minimal_height = 80
  rows.style.horizontally_stretchable = true
  if owner then frame.add({type = "scroll-pane", name = "extra", direction = "vertical"}).style.maximal_height = 80 end
  frame.add({type = "label", name = "notice"}).style.font_color = {1, 0.8, 0.4}
  frame.add({type = "label", name = "feedback"})
  button(frame, label("market"), "back")
  player.opened = frame
  panel.refresh(player)
  frame.force_auto_center()
end

function panel.offers(filter, player)
  local offers = {}
  for id, shop in pairs(state.runtime().market_chests) do
    local chest = shop.entity
    if shops.container(chest) then
      if not next(shop.prices) and chest.force == player.force and filter == "" then
        offers[#offers + 1] = {id = id, chest = chest, count = 0}
      end
      for item, price in pairs(shop.prices) do
        if prototypes.item[item] and string.find(item, filter, 1, true) then
          local count = shops.inventory(chest).get_item_count({name = item, quality = "normal"})
          if count > 0 then offers[#offers + 1] = {id = id, chest = chest, item = item, price = price, count = count} end
        end
      end
    end
  end
  table.sort(offers, function(a, b)
    if (a.item or "") ~= (b.item or "") then return (a.item or "") < (b.item or "") end
    if (a.count > 0) ~= (b.count > 0) then return a.count > 0 end
    if a.price ~= b.price then return a.price < b.price end
    return a.id < b.id
  end)
  return offers
end

function panel.location(parent, chest, player)
  local pos = chest.position
  local charted = player.force.is_chunk_charted(chest.surface, {math.floor(pos.x / 32), math.floor(pos.y / 32)})
  local control = parent.trade_location or parent.add({type = "button", name = "trade_location"})
  control.caption = format.position(chest)
  control.tags = {market_action = "locate", unit = chest.unit_number}
  control.enabled = charted and (player.controller_type == defines.controllers.character or player.controller_type == defines.controllers.remote)
  control.tooltip = label(control.enabled and "show-location" or "location-unavailable")
end

function panel.market(parent, offers, player)
  if parent.goods then
    for index, offer in ipairs(offers) do
      parent.goods["stock" .. index].caption = offer.count > 0 and tostring(offer.count) or label("sold-out")
      panel.location(parent.goods["box" .. index], offer.chest, player)
    end
    return
  end
  if #offers == 0 then
    parent.add({type = "label", caption = label("no-shops")})
    return
  end
  local grid = parent.add({type = "table", name = "goods", column_count = 7})
  grid.style.horizontal_spacing = 16
  grid.style.horizontally_stretchable = true
  grid.draw_horizontal_line_after_headers = true
  for _, key in ipairs({"item", "unit-price", "rrp-short", "available", "seller-team", "box", "purchase"}) do heading(grid, key) end
  for index, offer in ipairs(offers) do
    local chest = offer.chest
    grid.add({type = "label", caption = offer.item and item_label(offer.item) or label("empty-shop")})
    grid.add({type = "label", style = "bold_label", caption = price_text(offer.price)})
    grid.add({type = "label", caption = price_text(prices[offer.item])})
    grid.add({type = "label", name = "stock" .. index, caption = offer.count > 0 and tostring(offer.count) or label("sold-out")})
    grid.add({type = "label", caption = chest.force.name})
    panel.location(grid.add({type = "flow", name = "box" .. index}), chest, player)
    button(grid, label(player.force == chest.force and "manage" or "open-shop"), "open", {chest = offer.id, item = offer.item})
  end
end
local function arm_status(arm, fallback)
  if arm.disabled_by_control_behavior then return "arm-disabled" end
  if arm.status == defines.entity_status.no_power or arm.status == defines.entity_status.no_fuel then return "arm-no-power" end
  if arm.status == defines.entity_status.waiting_for_space_in_destination then return "arm-full" end
  return fallback
end

local function filter_block(arm, player, item)
  if arm.force ~= player.force then return "view-only" end
  local behavior = arm.get_control_behavior()
  if behavior and behavior.circuit_set_filters then return "filter-circuit" end
  if arm.use_filters and arm.inserter_filter_mode == "blacklist" then return "filter-blacklist" end
  if not shops.filter_slot(arm, item) then return "filter-space" end
end

local function arm_section(parent, name, title, entries, arm, player)
  local section = parent[name]
  if not section then section = parent.add({type = "flow", name = name, direction = "vertical"}) end
  section.visible = #entries > 0
  if #entries == 0 then return end
  for _, entry in ipairs(entries) do
    entry.block = filter_block(arm, player, entry.item)
  end
  local key = helpers.table_to_json(entries)
  if section.tags.key == key then return end
  section.clear()
  section.tags = {key = key}
  heading(section, title)
  local grid = section.add({type = "table", column_count = 2})
  grid.style.horizontal_spacing = 12
  grid.style.vertical_spacing = 8
  for _, entry in ipairs(entries) do
    local info = grid.add({type = "flow", direction = "vertical"})
    local name_label = info.add({type = "label", style = "bold_label", caption = item_label(entry.item)})
    name_label.style.maximal_width = 200
    name_label.tooltip = prototypes.item[entry.item].localised_name
    local price = entry.price and price_text(entry.price) or label("unlisted")
    info.add({type = "label", caption = {"", price, "   ·   ", label(entry.limit_key, entry.limit or "—")}})
    local status = info.add({type = "label", caption = label(entry.status)})
    local ready = entry.status == "ready-trade" or entry.status == "automatic-trade"
    status.style.font_color = ready and {0.62, 0.95, 0.62} or {1, 0.79, 0.39}
    local actions = grid.add({type = "flow", direction = "vertical"})
    local function action(caption, enabled)
      local tags = util.shallow_copy(entry.tags)
      tags.enabled = enabled
      local control = button(actions, label(caption), entry.action, tags)
      local block = entry.block
      if entry.tags.accept_only and block ~= "view-only" then block = nil end
      if not enabled and block == "filter-space" then block = nil end
      control.enabled = not block
      if block then control.tooltip = label(block) end
      if enabled and entry.status == "needs-approval" then control.style = "confirm_button" end
    end
    if entry.start then action(entry.start, true) end
    if entry.stop then action("stop", false) end
  end
end

function panel.arm_rows(parent, player, record, box)
  local arm = record.entity
  local shop = shops.at_pickup(arm)
  parent.visible = shop ~= nil or box ~= nil
  if not parent.visible then return end
  local used = 0
  for slot = 1, arm.filter_slot_count do
    if arm.get_filter(slot) then used = used + 1 end
  end
  local slots = parent.slots or parent.add({type = "label", name = "slots"})
  slots.caption = label("arm-slots", used, arm.filter_slot_count)
  local purchases, deliveries = {}, {}
  if shop then
    local approval = shops.approval(arm, shop)
    local available = {}
    for item in pairs(shop.prices) do available[item] = true end
    if approval then
      for item in pairs(approval.prices) do available[item] = true end
    end
    local stock = shops.inventory(shop.entity)
    local wallet = state.wallet_id_for_force(arm.force.name)
    local balance = wallet and ledger.get_balance(state.root().ledger, wallet) or 0
    for _, item in ipairs(sorted_items(available)) do
      local price = shop.prices[item]
      local limit = approval and approval.prices[item]
      local _, selected = shops.filter_slot(arm, item)
      local active = limit and (not arm.use_filters or (selected == true) == (arm.inserter_filter_mode == "whitelist"))
      local status = arm_status(arm, "ready-trade")
      if not price then status = "unlisted"
      elseif limit and price > limit then status = "needs-approval"
      elseif not active then status = "filter-off"
      elseif stock.get_item_count({name = item, quality = "normal"}) == 0 then status = "sold-out"
      elseif arm.force ~= shop.entity.force and balance < price then status = "low-balance" end
      local start
      if price and (not active or price > limit) then start = limit and "accept-price" or "set-accept" end
      purchases[#purchases + 1] = {
        item = item, price = price, limit = limit, limit_key = "maximum", status = status,
        action = "buy-filter", start = nil, stop = false,
        tags = {chest = shop.entity.unit_number, arm = arm.unit_number, item = item, price = price},
      }
    end
  end
  if box then
    local listings = orders.for_box(state.root().orders, box.box_id)
    for _, listing in ipairs(listings) do
      local item = listing.item_name
      local _, selected = shops.filter_slot(arm, item)
      local enabled = arm.use_filters and arm.inserter_filter_mode == "whitelist" and selected
      local accepted = record.accepted_items and record.accepted_items[item]
      local limit = accepted and accepted.price
      local changed = accepted and (accepted.id ~= listing.id or listing.unit_price < limit)
      local wallet = state.order_wallet_id(listing) or listing.buyer_id
      local status = arm_status(arm, enabled and "ready-trade" or "automatic-trade")
      if listing.status == "paused" then status = "status-paused"
      elseif changed then status = "needs-approval"
      elseif ledger.get_balance(state.root().ledger, wallet) < listing.unit_price then status = "low-balance"
      elseif arm.use_filters and not enabled then status = "filter-off" end
      local start
      if changed then
        if #listings > 1 then start = "accept-price" end
      elseif not enabled then start = "set-filter" end
      deliveries[#deliveries + 1] = {
        item = item, price = listing.unit_price, limit = limit, limit_key = "minimum", status = status,
        action = "deliver-filter", start = start, stop = enabled and not changed,
        tags = {arm = arm.unit_number, order_id = listing.id, item_name = item, unit_price = listing.unit_price,
          accept_only = changed or false},
      }
    end
  end
  arm_section(parent, "purchases", "buy-from-shop", purchases, arm, player)
  arm_section(parent, "deliveries", "deliver-to-box", deliveries, arm, player)
end
function panel.arm_click(player, arm, tags)
  if not arm or arm.unit_number ~= tags.arm or arm.force ~= player.force then return false end
  if tags.market_action == "buy-filter" then
    local shop = shops.at_pickup(arm)
    return shop and shop.entity.unit_number == tags.chest and shops.accept(arm, player, shop, tags.item, tags.price, tags.enabled)
  end
  local record = entities.register_inserter(arm)
  local box, order = entities.inserter_trade_context(record, tags.item_name)
  if not order or order.id ~= tags.order_id or order.unit_price ~= tags.unit_price then return false end
  if not tags.accept_only then
    entities.restore_delivery_filters(record)
    if not shops.set_filter(arm, order.item_name, tags.enabled) then return false end
  end
  if tags.enabled then entities.accept_inserter_price(record, tags) end
  trade.mark_box_dirty(box.box_id)
  return true
end

function panel.click(player, tags)
  local action = tags.market_action
  if action == "locate" then
    local runtime = state.runtime()
    local record = runtime.market_chests[tags.unit] or runtime.trade_boxes[util.id_key(tags.unit)]
    local chest = record and record.entity
    if not chest or not chest.valid then return end
    local pos = chest.position
    if not player.force.is_chunk_charted(chest.surface, {math.floor(pos.x / 32), math.floor(pos.y / 32)}) then return end
    player.opened = nil
    player.set_controller({type = defines.controllers.remote, position = pos, surface = chest.surface})
    return
  end
  if action == "open" then
    local shop = state.runtime().market_chests[tags.chest]
    if shop and shop.entity.valid then panel.open(player, shop, tags.item) end
    return
  end
  local frame, shop = current(player)
  if not frame then return end
  if action == "close" then panel.close(player) return end
  local count = tonumber(frame.quantity.amount.text)
  local moved, reason
  if action == "quantity" or action == "max" then
    frame.quantity.amount.text = tostring(tags.count)
    frame.feedback.caption = ""
    panel.refresh(player)
    return
  elseif action == "take" then
    moved, reason = shops.take(shop, player, tags.item, tags.quality or "normal", tags.count or count, tags.price)
  elseif frame.tags.owner then
    local form = frame.form
    local item = form.item.elem_value
    if action == "edit" then
      form.item.elem_value = tags.item
      form.price.text = tostring(shop.prices[tags.item] or "")
    elseif action == "suggest" then
      form.price.text = tostring(prices[item] or "")
    elseif action == "price" then
      local price = tonumber(form.price.text)
      if not item or not price or not shops.set_price(shop, player, item, price) then reason = "invalid-listing" end
    elseif action == "unlist" then
      if shop.prices[tags.item] == tags.price then shops.set_price(shop, player, tags.item, nil) end
    elseif action == "stock" then
      moved = shops.stock(shop, player, item, count)
    end
  end
  if moved == 0 and not reason then reason = "unavailable" end
  local message = ""
  if moved then
    message = tags.price and label("bought", moved, tags.price * moved) or label("moved", moved)
  elseif action == "price" then
    message = label("listed")
  elseif action == "unlist" then
    message = label("removed-listing")
  end
  frame.feedback.caption = reason and label(reason) or message
  frame.feedback.style.font_color = reason and {1, 0.45, 0.35} or {0.6, 1, 0.6}
  panel.refresh(player)
end

return panel
