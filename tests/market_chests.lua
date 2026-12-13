local gui = require("trade_mode.runtime.gui")
local shop_gui = require("trade_mode.runtime.shop_gui")
local shops = require("trade_mode.runtime.shops")
local pickups = require("trade_mode.runtime.pickups")
local state = require("trade_mode.runtime.state")
local orders = require("trade_mode.core.orders")
local ledger = require("trade_mode.core.ledger")
local entities = require("trade_mode.runtime.entities")
local inserter_alerts = require("trade_mode.runtime.inserter_alerts")
local trade = require("trade_mode.runtime.trade")
local util = require("trade_mode.core.util")

local tests = {}

local function field(parent, name)
  if parent.name == name then return parent end
  for _, child in pairs(parent.children) do
    local found = field(child, name)
    if found then return found end
  end
end

local function find_action(parent, action, item)
  if parent.tags.market_action == action and (not item or (parent.tags.item or parent.tags.item_name) == item) then return parent end
  for _, child in pairs(parent.children) do
    local result = find_action(child, action, item)
    if result then return result end
  end
end

local function click(player, parent, action, item)
  local button = assert(find_action(parent, action, item), "Missing action " .. action)
  assert(button.enabled, "Disabled action " .. action)
  gui.handle_click({player_index = player.index, element = button})
end

local function arm_marker(arm)
  inserter_alerts.refresh()
  return state.runtime().inserter_alerts[util.id_key(arm.unit_number)]
end

local function check_team_graphs(player)
  gui.open_main(player)
  local screen = player.gui.screen
  field(screen, "trade_mode_main_tabs").selected_tab_index = 3
  gui.refresh_main(player)
  local choices = field(screen, "trade_mode_graph_teams").choices
  local function press(button)
    gui.handle_click({player_index = player.index, element = button})
  end
  local seller_button
  for _, button in pairs(choices.children) do
    if button.tags.graph_team == "shop-test-seller" then
      seller_button = button
    elseif button.tags.graph_team and button.tags.graph_team ~= "shop-test-buyer" then
      press(button)
    end
  end
  local function total(metric, index)
    local graph = assert(field(screen, "teams_" .. metric .. "_1"), metric)
    assert(graph.children[2].type == "camera", metric)
    return tonumber(graph.legend["total" .. index].caption[2])
  end
  assert(total("sales", 1) == 0 and total("sales", 2) == 20, "seller receipts")
  assert(total("purchases", 1) == 20 and total("purchases", 2) == 0, "buyer spending")
  assert(total("sink", 2) == 4 and total("income", 2) == 24 + total("ubi", 2), "gross income")
  press(seller_button)
  gui.refresh_main(player)
  assert(not seller_button.toggled and not field(screen, "teams_sales_1").legend.total2)
  press(seller_button)
  local viewer = player.force
  player.force = game.forces["shop-test-seller"]
  gui.open_main(player)
  field(screen, "trade_mode_main_tabs").selected_tab_index = 3
  gui.refresh_main(player)
  assert(total("sales", 2) == 20 and total("purchases", 1) == 20, "same totals from seller team")
  player.force = viewer
  gui.open_main(player)
  field(screen, "trade_mode_main_tabs").selected_tab_index = 3
  gui.refresh_main(player)
  choices = field(screen, "trade_mode_graph_teams").choices
  press(choices.children[1])
  for _, button in pairs(choices.children) do
    if button.tags.graph_team then assert(button.toggled) end
  end
end

-- Count scheduled work independently of machine speed. These are synthetic
-- pickup positions, not a UPS benchmark or a change to the live registry.
local function check_idle_schedule()
  local runtime = {inserters={}}
  local surface = {index=-1}
  for id=1,20000 do
    runtime.inserters[id] = {entity={valid=true, unit_number=id, surface=surface,
      pickup_position={x=id,y=0}}}
  end
  assert(table_size(pickups.pending(runtime,0)) == 20000)
  local total = 0
  for tick=1,600 do
    local count = table_size(pickups.pending(runtime,tick))
    assert(count <= 34, "idle audit unexpectedly scanned the factory")
    total = total + count
  end
  assert(total == 20000)
end

local function open_container(player, entity)
  player.opened = entity
  script.get_event_handler(defines.events.on_gui_opened)({player_index = player.index, entity = entity})
end

local function check_inventory_access(player, entity, buyer)
  local owner = entity.force
  player.force = buyer
  player.selected = entity
  shops.guard_selection()
  assert(entity.operable, "friendly selection must allow fast transfer: " .. entity.name)
  open_container(player, entity)
  assert(player.opened == entity, "friendly player must keep the native inventory: " .. entity.name)
  assert(not player.gui.relative.trade_options, "only the owner can enable a shop")
  local inventory = shops.inventory(entity)
  local before = player.get_item_count("stone")
  inventory[1].set_stack({name = "stone", count = 2})
  local transfer = defines.inventory_actions.stack_transfer
  player.stack_transfers{source_inventory = inventory, index = 1, target = player, transfer_type = transfer}
  assert(inventory.is_empty() and player.get_item_count("stone") == before + 2)
  player.cursor_stack.set_stack({name = "stone", count = 1})
  assert(player.cursor_transfer(inventory, 1) and inventory[1].count == 1)
  inventory.clear()
  assert(player.remove_item({name = "stone", count = 2}) == 2)

  owner.set_friend(buyer, false)
  owner.set_cease_fire(buyer, true)
  assert(player.opened == nil and not entity.operable, "ending friendship must close and lock the inventory: " .. entity.name)
  open_container(player, entity)
  assert(player.opened == nil, "a cease-fire must still block private inventory access")
  owner.set_friend(buyer, true)
  assert(entity.operable, "restoring friendship must release the fast-transfer lock")
  player.clear_selected_entity()
  player.force = owner
end

local function enable_shop(player, entity)
  open_container(player, entity)
  local toggle = player.gui.relative.trade_options.trade_enabled
  assert(toggle.parent.anchor.gui == defines.relative_gui_type.container_gui,
    entity.name .. " trading checkbox must be attached to the inventory window")
  assert(not toggle.state)
  toggle.state = true
  script.get_event_handler(defines.events.on_gui_checked_state_changed)({player_index = player.index, element = toggle})
  assert(player.gui.screen.trade_shop and not entity.operable)
  shop_gui.close(player)
  return assert(state.runtime().market_chests[entity.unit_number])
end

local function setup(player)
  check_idle_schedule()
  local surface = game.create_surface("market-test", {width = 64, height = 64})
  surface.request_to_generate_chunks({0, 0}, 1)
  surface.force_generate_chunk_requests()
  local seller = game.create_force("shop-test-seller")
  local buyer = game.create_force("shop-test-buyer")
  buyer.set_friend(seller, true)
  seller.set_friend(buyer, true)
  local function place(name, x, y, force)
    return assert(surface.create_entity({name = name, position = {x + 0.5, y + 0.5}, force = force,
      direction = defines.direction.west, raise_built = true}))
  end
  player.opened = nil
  player.force = seller
  player.teleport({0, 2}, surface)
  local chest = place("steel-chest", 0, 0, seller)
  check_inventory_access(player, chest, buyer)
  local shop = enable_shop(player, chest)
  for _, x in ipairs({-6, -12}) do
    for y=-8,8,2 do
      assert(surface.create_entity{name="straight-rail",position={x,y},direction=defines.direction.north,force=seller})
    end
  end
  local wagon = assert(surface.create_entity{name="cargo-wagon",position={-6,0},direction=defines.direction.north,force=seller})
  player.teleport({-4, 2}, surface)
  check_inventory_access(player, wagon, buyer)
  local mobile = enable_shop(player, wagon)
  player.teleport({0, 2}, surface)
  local probe = place("long-handed-inserter", -4, 0, buyer)
  local connections = state.runtime().shop_arms
  shops.tick(game.tick)
  assert(connections[probe.unit_number] and probe.disabled_by_script, "stationary wagon missed")
  wagon.train.speed = 0.05
  shops.tick(game.tick)
  assert(not connections[probe.unit_number] and not probe.disabled_by_script, "departed wagon stayed connected")
  wagon.train.speed = 0
  shops.tick(game.tick)
  assert(connections[probe.unit_number] and probe.disabled_by_script, "stopped wagon was not rediscovered")
  probe.destroy({raise_destroy=true})
  seller.set_friend(buyer, false)
  local private_arm = place("burner-inserter", 9, 0, buyer)
  shops.tick(game.tick)
  assert(not connections[private_arm.unit_number])
  local private = place("steel-chest", 8, 0, seller)
  local ordinary_wagon = assert(surface.create_entity{name="cargo-wagon",position={-12,0},
    direction=defines.direction.north,force=seller,raise_built=true})
  local wagon_arm = place("long-handed-inserter", -10, 0, buyer)
  shops.tick(game.tick)
  assert(private_arm.disabled_by_script, "new private chest must block foreign pickups")
  assert(wagon_arm.disabled_by_script, "private wagon must block foreign pickups")
  private_arm.direction = defines.direction.north
  pickups.changed(private_arm)
  shops.tick(game.tick)
  assert(not private_arm.disabled_by_script, "rotation must release the trade lock")
  private_arm.direction = defines.direction.west
  pickups.changed(private_arm)
  shops.tick(game.tick)
  assert(private_arm.disabled_by_script, "returning to private stock must restore the trade lock")
  seller.set_friend(buyer, true)
  shops.tick(game.tick)
  assert(not private_arm.disabled_by_script and not wagon_arm.disabled_by_script, "friendship must release pickup locks")
  local chest_output = place("steel-chest", 10, 0, buyer)
  local wagon_output = place("steel-chest", -8, 0, buyer)
  private_arm.get_fuel_inventory().insert({name = "coal", count = 5})
  local power = place("electric-energy-interface", -10, 2, buyer)
  place("substation", -7, 3, buyer)
  power.electric_buffer_size = 10000000
  power.power_production = 1000000
  assert(private.insert({name = "stone", count = 2}) == 2)
  assert(ordinary_wagon.insert({name = "stone", count = 2}) == 2)
  assert(mobile.prices == shop.prices)
  assert(shops.inventory(wagon).insert{name="iron-plate",count=1} == 1)
  assert(shops.inventory(wagon).remove{name="iron-plate",count=1} == 1)
  -- Keep the wagon for a paid withdrawal after the team graph assertions.
  local sink = place(shops.sink, 0, 4, seller)
  player.opened = sink
  gui.refresh_context_panels(player)
  local preview = player.gui.relative.trade_sink_info
  preview.trade_sink_item.elem_value = "iron-plate"
  gui.handle_elem_changed({player_index = player.index, element = preview.trade_sink_item})
  local quote = preview.preview.caption[2]
  assert(quote[1] == "trade-mode.sink-quote" and tonumber(quote[2]) == 14, helpers.table_to_json(quote))
  assert(tonumber(quote[3]) == 1.4 and tonumber(quote[5]) == 140, helpers.table_to_json(quote))
  assert(tonumber(preview.info.caption[2]) == 10, helpers.table_to_json(preview.info.caption))
  local default_rate = shops.rate()
  settings.global["trade-mode-sink-rate"] = {value = 0.25}
  gui.refresh_context_panels(player)
  local custom_quote = preview.preview.caption[2]
  settings.global["trade-mode-sink-rate"] = {value = default_rate}
  assert(tonumber(custom_quote[3]) == 3.5 and tonumber(custom_quote[5]) == 350, helpers.table_to_json(custom_quote))
  assert(sink.get_item_count("iron-plate") == 0)
  player.opened = nil
  local output = place("steel-chest", 2, 0, buyer)
  local arm = place("burner-inserter", 1, 0, buyer)
  arm.get_fuel_inventory().insert({name = "coal", count = 5})
  assert(not arm_marker(arm), "an unlisted shop should not prompt for setup")
  shop_gui.open(player, shop)
  local frame = player.gui.screen.trade_shop
  for _, item in ipairs({"iron-plate", "copper-plate"}) do
    player.insert({name = item, count = 4})
    frame.form.item.elem_value = item
    gui.handle_elem_changed({player_index = player.index, element = frame.form.item})
    frame.form.price.text = item == "iron-plate" and "5" or "3"
    gui.handle_text_changed({player_index = player.index, element = frame.form.price})
    click(player, frame, "price")
    frame.quantity.amount.text = "4"
    gui.handle_text_changed({player_index = player.index, element = frame.quantity.amount})
    click(player, frame, "stock")
    assert(chest.get_item_count(item) == 4)
  end
  shop_gui.close(player)
  local wallet = state.wallet_id_for_force(buyer.name)
  local seller_wallet = state.wallet_id_for_force(seller.name)
  assert(not arm_marker(arm), "an unfunded buyer should not get a setup marker")
  player.force = buyer
  open_container(player, chest)
  assert(player.gui.screen.trade_shop and player.opened ~= chest, "allied shops must open paid checkout")
  shop_gui.close(player)
  assert(shops.take(shop, player, "iron-plate", "normal", 1, 5) == 0)
  ledger.credit(state.root().ledger, wallet, 16, "test")
  buyer.chart(surface, {{-8, -8}, {8, 8}})
  assert(shops.take(shop, player, "iron-plate", "normal", 1, 4) == 0)
  gui.open_main(player)
  local function market_click(name)
    gui.handle_click({player_index = player.index, element = assert(field(player.gui.screen, name))})
  end
  market_click("trade_market_buy")
  market_click("trade_market_overview")
  market_click("trade_market_overview")
  local search = field(player.gui.screen, "trade_mode_market_filter")
  search.text = "Iron plate"
  gui.handle_text_changed({player_index = player.index, element = search})
  assert(not find_action(player.gui.screen, "open", "copper-plate"))
  click(player, player.gui.screen, "open", "iron-plate")
  local checkout = player.gui.screen.trade_shop
  local buy = find_action(checkout, "take", "iron-plate")
  click(player, checkout, "max", "iron-plate")
  assert(checkout.quantity.amount.text == "3" and buy.valid and buy.tags.count == 3)
  checkout.quantity.amount.text = "10"
  gui.handle_text_changed({player_index = player.index, element = checkout.quantity.amount})
  assert(not buy.enabled)
  checkout.quantity.amount.text = "1"
  gui.handle_text_changed({player_index = player.index, element = checkout.quantity.amount})
  click(player, checkout, "take", "iron-plate")
  assert(ledger.get_balance(state.root().ledger, seller_wallet) == 5)
  click(player, checkout, "back")
  assert(field(player.gui.screen, "trade_mode_market_filter").text == "Iron plate")
  market_click("trade_clear_search")
  market_click("trade_market_supply")
  gui.close_main(player)
  gui.open_main(player)
  local pricing = field(player.gui.screen,"prices_buy").children[2]
  pricing.resource.elem_value = "iron-plate"
  gui.handle_click{player_index=player.index,element=pricing.children[3]}
  assert(tonumber(pricing.amount.text)==14)
  pricing.amount.text="5"
  gui.handle_click{player_index=player.index,element=pricing.children[4]}
  assert(shops.book(buyer).buy["iron-plate"]==5)
  gui.close_main(player)
  shops.book(buyer).buy["copper-plate"] = 3
  shop.prices["iron-plate"] = 6
  local box = place("trade-box", 4, 0, buyer)
  local root = state.root()
  player.opened = box
  gui.show_trade_box_panel(player, box)
  local form = player.gui.relative.trade_mode_trade_box_root
  for _, item in ipairs({"iron-plate", "copper-plate"}) do
    field(form, "trade_mode_buy_order_item").elem_value = item
    field(form, "trade_mode_buy_order_price").text = item == "iron-plate" and "2" or "3"
    gui.handle_click({player_index = player.index, element = field(form, "trade_mode_buy_order_save")})
  end
  player.opened = nil
  assert(#orders.for_box(root.orders, box.unit_number) == 2)
  for _, item in ipairs({"iron-plate", "copper-plate"}) do
    assert(box.insert({name = item, count = 1}) == 1)
  end
  trade.handle_player_fast_transfer({entity = box, player_index = player.index, from_player = true, tick = game.tick})
  for _, listing in ipairs(orders.for_box(root.orders, box.unit_number)) do assert(listing.total_units_traded == 1) end
  return {wagon=mobile, start = game.tick, sink = sink, chest = chest, arm = arm, output = output, box = box,
    buyer = wallet, seller = seller_wallet, deposits = 0, chest_output = chest_output, wagon_output = wagon_output}
end

function tests.step()
  if not storage.market_test then storage.market_test = setup(game.get_player(1)) end
  local t = storage.market_test
  if t.deposits < 3 and t.sink.get_item_count("iron-plate") == 0 then
    t.sink.insert({name = "iron-plate", count = 1})
    t.deposits = t.deposits + 1
  end
  local elapsed = game.tick - t.start
  local player = game.get_player(1)
  local root = state.root()
  local buyer = ledger.get_balance(state.root().ledger, t.buyer)
  local seller = ledger.get_balance(state.root().ledger, t.seller)
  local copper = t.output.get_item_count("copper-plate")
  local iron_order = orders.get_by_box_id(root.orders, t.box.unit_number, "iron-plate")
  local copper_order = orders.get_by_box_id(root.orders, t.box.unit_number, "copper-plate")
  if not t.repriced and copper == 3 then
    assert(t.chest.get_item_count("iron-plate") == 3 and buyer == 2 and seller == 18)
    ledger.credit(root.ledger, t.buyer, 4, "test")
    shops.book(player.force).buy["copper-plate"] = nil
    shops.book(player.force).buy["iron-plate"] = 6
    t.repriced = true
  elseif not t.delivery and t.output.get_item_count("iron-plate") == 1 then
    assert(buyer == 0 and seller == 24)
    t.arm.destroy({raise_destroy = true})
    ledger.credit(root.ledger, t.buyer, 20, "test")
    local arm = t.box.surface.create_entity({name = "burner-inserter", position = {3.5, 0.5},
      force = player.force, direction = defines.direction.west, raise_built = true})
    arm.get_fuel_inventory().insert({name = "coal", count = 5})
    entities.register_inserter(arm).owner_player_index = player.index
    player.opened = arm
    gui.show_inserter_panel(player, arm)
    for _, item in ipairs({"iron-plate", "copper-plate"}) do
      click(player, player.gui.relative.trade_mode_inserter_panel, "deliver-filter", item)
    end
    player.opened = nil
    orders.update_order(root.orders, copper_order.id, {unit_price = 1})
    trade.mark_box_dirty(t.box.unit_number)
    t.delivery = arm
  elseif t.delivery and not t.accepted and iron_order.total_units_traded == 2 then
    assert(copper_order.total_units_traded == 1 and copper == 3)
    local marker = assert(arm_marker(t.delivery), "a drop below the delivery minimum should show a marker")
    local destination = t.box.get_inventory(defines.inventory.chest)
    local bar = destination.get_bar()
    destination.set_bar(1)
    assert(not arm_marker(t.delivery) and not marker.valid, "a full Trade Box should clear the delivery marker")
    destination.set_bar(bar)
    local source = t.output.get_inventory(defines.inventory.chest)
    assert(source.remove({name = "copper-plate", count = 3}) == 3)
    assert(not arm_marker(t.delivery), "an empty delivery source should not need approval")
    assert(source.insert({name = "copper-plate", count = 3}) == 3)
    marker = assert(arm_marker(t.delivery))
    assert(orders.set_status(root.orders, copper_order.id, "paused", game.tick).ok)
    assert(not arm_marker(t.delivery) and not marker.valid, "a paused order should clear the delivery marker")
    assert(orders.set_status(root.orders, copper_order.id, "active", game.tick).ok)
    marker = assert(arm_marker(t.delivery))
    player.opened = t.delivery
    gui.show_inserter_panel(player, t.delivery)
    click(player, player.gui.relative.trade_mode_inserter_panel, "deliver-filter", "copper-plate")
    player.opened = nil
    assert(not arm_marker(t.delivery) and not marker.valid, "accepting a delivery price should clear the marker")
    t.accepted = true
  elseif t.accepted and copper_order.total_units_traded == 4 then
    gui.open_main(player)
    gui.handle_click({player_index = player.index, element = field(player.gui.screen, "trade_market_buy")})
    click(player, player.gui.screen, "locate")
    assert(player.controller_type == defines.controllers.remote and player.surface == t.chest.surface)
    player.exit_remote_view()
    check_team_graphs(player)
    gui.close_main(player)
    player.teleport({-4,0},t.wagon.entity.surface)
    local price = t.wagon.prices["iron-plate"]
    ledger.credit(root.ledger,t.buyer,price,"wagon-test")
    local before = ledger.get_balance(root.ledger,t.seller)
    shops.inventory(t.wagon.entity).insert{name="iron-plate",count=1}
    assert(shops.take(t.wagon,player,"iron-plate","normal",1,price+1)==0)
    assert(shops.take(t.wagon,player,"iron-plate","normal",1,price)==1)
    assert(ledger.get_balance(root.ledger,t.seller)==before+price)
    assert(t.chest_output.get_item_count("stone") == 2, "friendly chest pickup must deliver both items")
    assert(t.wagon_output.get_item_count("stone") == 2, "friendly wagon pickup must deliver both items")
    return {ok = copper_order.total_traded == 6 and iron_order.total_traded == 4, elapsed = elapsed}
  end
  if elapsed >= 640 then
    return {ok = false, elapsed = elapsed, copper = copper, buyer = buyer, seller = seller,
      iron_traded = iron_order.total_units_traded, copper_traded = copper_order.total_units_traded}
  end
end

return tests
