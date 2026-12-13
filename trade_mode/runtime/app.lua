local commands_runtime = require("trade_mode.runtime.commands")
local charts_runtime = require("trade_mode.runtime.charts")
local constants = require("trade_mode.runtime.constants")
local contracts = require("trade_mode.core.contracts")
local economy = require("trade_mode.runtime.economy")
local entities = require("trade_mode.runtime.entities")
local gui = require("trade_mode.runtime.gui")
local inserter_alerts = require("trade_mode.runtime.inserter_alerts")
local ledger = require("trade_mode.core.ledger")
local notifications = require("trade_mode.runtime.notifications")
local orders = require("trade_mode.core.orders")
local runtime_state = require("trade_mode.runtime.state")
local shops = require("trade_mode.runtime.shops")
local pickups = require("trade_mode.runtime.pickups")
local shop_gui = require("trade_mode.runtime.shop_gui")
local trade = require("trade_mode.runtime.trade")
local util = require("trade_mode.core.util")
local wallet_api = require("trade_mode.runtime.wallet_api")
local coverage_ok, coverage = pcall(require, "tests.coverage")
local has_market_tests, market_tests = pcall(require, "tests.market_chests")
local has_tracking_tests, tracking_tests = pcall(require, "tests.inserter_tracking")
local has_wallet_tests, wallet_tests = pcall(require, "tests.wallet_api")
if not coverage_ok then coverage = {finish = function() return {available = false} end} end

local app = {}

local function built_entity_from_event(event)
  return event.entity or event.created_entity or event.destination
end

local function scan_existing_trade_boxes()
  for _, surface in pairs(game.surfaces) do
    for _, entity in pairs(surface.find_entities_filtered({name = shops.sink})) do
      shops.register(entity)
    end
    local legacy = prototypes.entity[constants.entity_name] and surface.find_entities_filtered({name = constants.entity_name}) or {}
    for _, entity in pairs(legacy) do
      local box = entities.register_trade_box(entity)
      if box then entities.initialize_box_inserter_prices(box) end
    end
  end
end

local function scan_existing_inserters()
  for _, surface in pairs(game.surfaces) do
    for _, entity in pairs(surface.find_entities_filtered({type = "inserter"})) do
      entities.register_inserter(entity)
    end
  end
end

local function initialize_players()
  for _, player in pairs(game.players) do
    runtime_state.track_player(player)
    runtime_state.ensure_player_wallet(player.index)
    runtime_state.migrate_legacy_player_wallet(player.index)
    gui.refresh_context_panels(player)
  end
end

local function initialize_force_wallets()
  for _, force in pairs(game.forces) do
    runtime_state.ensure_force_wallet(force.name)
  end
end

local function handle_built_entity(event)
  local entity = built_entity_from_event(event)
  if not entity or not entity.valid then
    return
  end

  pickups.changed(entity)
  if entity.name == shops.sell or entity.name == shops.sink then
    shops.register(entity)
  elseif entity.name == constants.entity_name then
    local record = entities.register_trade_box(entity)
    if record then
      trade.mark_box_dirty(record.box_id)
    end
  elseif entity.type == "inserter" then
    local record = entities.register_inserter(entity)
    local box = record and entities.inserter_trade_context(record)
    if box then trade.mark_box_dirty(box.box_id) end
  end
end

local function handle_removed_entity(event)
  local entity = event.entity
  if not entity then
    return
  end

  local unit_number = nil
  local unit_number_ok = pcall(function()
    unit_number = entity.unit_number
  end)
  local entity_id = unit_number_ok and unit_number and util.id_key(unit_number) or nil
  local runtime = runtime_state.runtime()

  if entity_id and runtime.trade_boxes[entity_id] then
    entities.unregister_trade_box(entity_id)
    return
  end

  if entity_id and runtime.inserters[entity_id] then
    if entity.valid then
      trade.mark_nearby_trade_boxes_dirty(entity)
    end
    entities.unregister_inserter(entity_id)
    return
  end

  if entity.valid and entity.name == constants.entity_name then
    entities.unregister_trade_box(entity)
  elseif entity.valid and entity.type == "inserter" and entity_id then
    trade.mark_nearby_trade_boxes_dirty(entity)
    entities.unregister_inserter(entity_id)
  end
end

local function handle_object_destroyed(event)
  local runtime = runtime_state.runtime()
  local record = runtime.tracked_destructions[event.registration_number]
  if not record then
    return
  end
  if record.kind == "box" then
    entities.unregister_trade_box(record.id)
  else
    local inserter = runtime.inserters[record.id]
    if inserter and inserter.budget_box_id then
      trade.mark_box_dirty(inserter.budget_box_id)
    end
    entities.unregister_inserter(record.id)
  end
end

local function handle_inserter_reconfigured(event)
  local entity = event.entity
  if not entity or not entity.valid or entity.type ~= "inserter" then
    return
  end

  pickups.changed(entity)
  local record = entities.register_inserter(entity)
  local previous_pending_box_id = record and record.pending_box_id or nil
  local previous_budget_box_id = record and record.budget_box_id or nil

  -- Release the old box's budget before recalculating the new connections.
  entities.release_inserter_budget(record)
  entities.clear_inserter_pending(record)
  local box = record and entities.inserter_trade_context(record)

  if previous_pending_box_id then
    trade.mark_box_dirty(previous_pending_box_id)
  end
  if previous_budget_box_id then
    trade.mark_box_dirty(previous_budget_box_id)
  end
  trade.mark_trade_boxes_in_inserter_area_dirty(entity)
  if box then trade.mark_box_dirty(box.box_id) end
end

local function give_starter_rail_kit(player)
  local record = runtime_state.runtime().players[player.index]
  if not record.starter_rail_kit_pending then return end
  local inventory = player.get_main_inventory()
  if not inventory then return end

  for _, stack in ipairs(constants.starter_rail_kit) do
    local remaining = stack.count - inventory.insert(stack)
    if remaining > 0 then
      player.physical_surface.spill_item_stack({
        position = player.physical_position,
        stack = {name = stack.name, count = remaining},
        enable_looted = true,
        force = player.force,
      })
    end
  end
  record.starter_rail_kit_pending = nil
end

local function handle_player_created(event)
  local player = game.players[event.player_index]
  runtime_state.track_player(player)
  runtime_state.ensure_player_wallet(player.index)
  runtime_state.migrate_legacy_player_wallet(player.index)
  runtime_state.runtime().players[player.index].starter_rail_kit_pending = true
  give_starter_rail_kit(player)
  gui.refresh_context_panels(player)
end

local function handle_player_joined(event)
  local player = game.players[event.player_index]
  runtime_state.track_player(player)
  runtime_state.ensure_player_wallet(player.index)
  runtime_state.migrate_legacy_player_wallet(player.index)
  give_starter_rail_kit(player)
  gui.refresh_context_panels(player)
end

local function handle_player_changed_force(event)
  local player = game.players[event.player_index]
  runtime_state.track_player(player)
  runtime_state.ensure_player_wallet(player.index)
  runtime_state.migrate_legacy_player_wallet(player.index)
  gui.refresh_context_panels(player)
end

local function handle_force_created(event)
  if event.force and event.force.valid then
    runtime_state.ensure_force_wallet(event.force.name)
    charts_runtime.hide_surface_for_force(event.force)
  end
end

local function handle_forces_merged(event)
  if event and event.source_name and event.destination and event.destination.valid then
    runtime_state.merge_force_wallets(event.source_name, event.destination.name)
    runtime_state.runtime().pickup_index = nil
    entities.refresh_all_tags()
  end
end

local function handle_force_friends_changed(event)
  local runtime = runtime_state.runtime()
  runtime.pickup_index = nil
  shops.guard_selection()
  if event.added then return end
  for _, player in pairs(event.other_force.connected_players) do
    local opened = player.opened
    if (type(opened) == "table" or type(opened) == "userdata") and opened.valid
      and opened.object_name == "LuaEntity" and shops.container(opened)
      and opened.force == event.force and not runtime.market_chests[opened.unit_number]
      and not shops.can_use_inventory(opened, player.force) then
      player.opened = nil
    end
  end
end

local function handle_selected_entity_changed(event)
  shops.guard_selection()
  local player = game.players[event.player_index]
  gui.refresh_context_panels(player)
end

local function handle_gui_opened(event)
  local player = game.players[event.player_index]
  local entity = event.entity
  if shops.container(entity) and runtime_state.runtime().market_chests[entity.unit_number] then
    shop_gui.open(player, shops.register(entity))
    return
  elseif shops.container(entity) and not shops.can_use_inventory(entity, player.force) then
    player.opened = nil
    return
  elseif entity and entity.valid and entity.name == constants.entity_name then
    entities.register_trade_box(entity)
    gui.show_trade_box_panel(player, entity)
    gui.hide_inserter_panel(player)
  elseif entity and entity.valid and entity.type == "inserter" then
    gui.hide_trade_box_panel(player)
    trade.note_trade_box_context(player.index, nil)
    gui.show_inserter_panel(player, entity)
  else
    gui.hide_trade_box_panel(player)
    gui.hide_inserter_panel(player)
    trade.note_trade_box_context(player.index, nil)
  end
  gui.refresh_context_panels(player)
end

local function handle_gui_closed(event)
  local player = game.players[event.player_index]
  if event.element and event.element.valid and event.element.name == "trade_shop" then shop_gui.close(player) end
  local main = player and player.valid and player.gui.screen[constants.gui.screen_root] or nil
  if event.gui_type == defines.gui_type.custom and main and main.valid then
    if event.element and event.element.valid then
      local cursor = event.element
      while cursor and cursor.valid do
        if cursor == main then
          gui.close_main(player)
          return
        end
        cursor = cursor.parent
      end
    end
    if not event.element and player.opened == nil then
      gui.close_main(player)
      return
    end
  end
  gui.hide_trade_box_panel(player)
  gui.hide_inserter_panel(player)
  trade.note_trade_box_context(player.index, nil)
  gui.refresh_context_panels(player)
end

local function handle_shortcut(event)
  if event.prototype_name ~= constants.shortcut_name then
    return
  end
  gui.toggle_main(game.players[event.player_index])
end

local function handle_custom_input(event)
  if event.input_name ~= constants.custom_input_name then
    return
  end
  gui.toggle_main(game.players[event.player_index])
end

local function find_descendant(root, name)
  if not root or not root.valid then
    return nil
  end

  if root.name == name then
    return root
  end

  for _, child in ipairs(root.children) do
    local match = find_descendant(child, name)
    if match then
      return match
    end
  end

  return nil
end

local function find_first_descendant_by_type(root, target_type)
  if not root or not root.valid then
    return nil
  end

  if root.type == target_type then
    return root
  end

  for _, child in ipairs(root.children) do
    local match = find_first_descendant_by_type(child, target_type)
    if match then
      return match
    end
  end

  return nil
end

local function valid_market_tag_count(box_id)
  local tags = runtime_state.runtime().market_tags[box_id]
  if not tags then
    return 0
  end

  local count = 0
  for _, tag in pairs(tags) do
    if tag and tag.valid then
      count = count + 1
    end
  end
  return count
end

local function destroy_market_tags_for_test(box_id)
  local tags = runtime_state.runtime().market_tags[box_id]
  if not tags then
    return 0
  end

  local destroyed = 0
  for _, tag in pairs(tags) do
    if tag and tag.valid then
      tag.destroy()
      destroyed = destroyed + 1
    end
  end
  runtime_state.runtime().market_tags[box_id] = nil
  return destroyed
end

local function handle_chunk_charted(event)
  if not settings.global[constants.setting_enable_chart_tags].value then
    return
  end

  entities.refresh_tags_in_area(event.surface_index, event.force, event.area)
end

local function handle_runtime_mod_setting_changed(event)
  if event.setting ~= constants.setting_enable_chart_tags or event.setting_type ~= "runtime-global" then
    return
  end

  entities.refresh_all_tags()
end

local tracked_entity_filters = {
  {filter = "type", type = "container"},
  {filter = "type", type = "cargo-wagon"},
  {filter = "type", type = "inserter"},
}

local function add_remote_interface()
  remote.add_interface(constants.mod_name, {
    test_market_chests = has_market_tests and market_tests.step or nil,
    test_inserter_tracking = has_tracking_tests and tracking_tests.run or nil,
    test_wallet_api = has_wallet_tests and wallet_tests.run or nil,
    state_snapshot = function()
      local state = runtime_state.root()
      local balances = {}
      for account_id, balance in pairs(state.ledger.balances) do
        if type(account_id) == "number" then
          balances[tostring(account_id)] = balance
        end
      end
      for player_id in pairs(state.runtime.players) do
        balances[tostring(player_id)] = runtime_state.player_balance(player_id)
      end

      local wallet_balances = {}
      for account_id, balance in pairs(state.ledger.balances) do
        wallet_balances[tostring(account_id)] = balance
      end

      local order_rows = {}
      for _, order in ipairs(orders.list_current(state.orders)) do
        order_rows[#order_rows + 1] = {
          id = order.id,
          box_id = order.box_id,
          buyer_id = order.buyer_id,
          buyer_wallet_id = order.buyer_wallet_id,
          item_name = order.item_name,
          unit_price = order.unit_price,
          status = order.status,
          last_trade_unit_price = order.last_trade_unit_price,
          total_traded = order.total_traded,
          total_units_traded = order.total_units_traded,
          first_fill_notified = order.first_fill_notified,
        }
      end

      local tracked_trade_boxes = {}
      for box_id in pairs(state.runtime.trade_boxes) do
        tracked_trade_boxes[#tracked_trade_boxes + 1] = box_id
      end
      table.sort(tracked_trade_boxes)

      local tracked_inserters = {}
      for inserter_id, record in pairs(state.runtime.inserters) do
        tracked_inserters[#tracked_inserters + 1] = {
          inserter_id = inserter_id,
          owner_player_index = record.owner_player_index,
          pending_box_id = record.pending_box_id,
          pending_item_name = record.pending_item_name,
          pending_count = record.pending_count,
          pending_unit_price = record.pending_unit_price,
          accepted_unit_price = record.accepted_unit_price,
        }
      end
      table.sort(tracked_inserters, function(left, right)
        return left.inserter_id < right.inserter_id
      end)

      return {
        balances = balances,
        wallet_balances = wallet_balances,
        orders = order_rows,
        tracked_trade_boxes = tracked_trade_boxes,
        tracked_inserters = tracked_inserters,
        reconcile = {
          queue_size = #(state.runtime.dirty_trade_boxes or {}),
          queued_trade_boxes = state.runtime.dirty_trade_boxes or {},
          stats = state.runtime.reconcile_stats,
        },
        economy = state.runtime.economy_snapshot,
        economy_by_force = state.runtime.economy_snapshots,
        inserter_stats = state.inserter_stats.by_id,
        reports = {
          trade_status = commands_runtime.render_trade_status(),
          trade_money_last_minute = commands_runtime.render_trade_money_last_minute(),
          trade_ubi_last_minute = commands_runtime.render_trade_ubi_last_minute(),
          trade_orders = commands_runtime.render_trade_orders(),
          trade_contracts = commands_runtime.render_trade_contracts(),
        },
      }
    end,
    test_coverage_report = function()
      return coverage.finish({
        ok = true,
        collector = "build_instrumentation",
      })
    end,
    credit_player = function(player_index, amount)
      local wallet_id = runtime_state.wallet_id_for_player(player_index)
      ledger.credit(runtime_state.root().ledger, wallet_id, amount, "remote_test_credit")
      trade.mark_orders_for_wallet_dirty(wallet_id)
    end,
    create_order = function(box_unit_number, buyer_id, item_name, unit_price)
      local box_id = util.id_key(box_unit_number)
      local buyer = game.get_player(buyer_id)
      local force_name = buyer and buyer.valid and buyer.force.name or runtime_state.player_force_name(buyer_id)
      local created = orders.create_order(runtime_state.root().orders, {
        box_id = box_id,
        buyer_id = buyer_id,
        buyer_wallet_id = runtime_state.wallet_id_for_player(buyer_id),
        force_name = force_name,
        item_name = item_name,
        unit_price = unit_price,
        tick = game.tick,
      })
      if created.ok then
        local record = runtime_state.runtime().trade_boxes[box_id]
        local entity = record and record.entity
        if entity and entity.valid then
          entities.initialize_box_inserter_prices(entities.register_trade_box(entity))
        else
          entities.sync_box_filters(box_id)
          entities.refresh_tags_for_box(box_id)
        end
        trade.mark_box_dirty(box_id)
      end
      return created
    end,
    update_order_price = function(box_unit_number, unit_price, item_name)
      local box_id = util.id_key(box_unit_number)
      local order = orders.get_by_box_id(runtime_state.root().orders, box_id, item_name)
      if not order then
        return {
          ok = false,
          error = "order_not_found",
        }
      end
      local updated = orders.update_order(runtime_state.root().orders, order.id, {
        unit_price = unit_price,
        tick = game.tick,
      })
      if updated.ok then
        entities.refresh_tags_for_box(box_id)
        trade.mark_box_dirty(box_id)
      end
      return updated
    end,
    update_order_item = function(box_unit_number, item_name)
      local box_id = util.id_key(box_unit_number)
      local order = orders.get_by_box_id(runtime_state.root().orders, box_id)
      if not order then
        return {
          ok = false,
          error = "order_not_found",
        }
      end
      local updated = orders.update_order(runtime_state.root().orders, order.id, {
        item_name = item_name,
        tick = game.tick,
      })
      if updated.ok then
        entities.sync_box_filters(box_id)
        entities.refresh_tags_for_box(box_id)
        trade.mark_box_dirty(box_id)
      end
      return updated
    end,
    update_order_status = function(box_unit_number, status, item_name)
      local box_id = util.id_key(box_unit_number)
      local order = orders.get_by_box_id(runtime_state.root().orders, box_id, item_name)
      if not order then
        return {
          ok = false,
          error = "order_not_found",
        }
      end
      local updated = orders.set_status(runtime_state.root().orders, order.id, status, game.tick)
      if updated.ok then
        entities.sync_box_filters(box_id)
        entities.refresh_tags_for_box(box_id)
        trade.mark_box_dirty(box_id)
      end
      return updated
    end,
    create_contract = function(creator_id, title, description, amount)
      local creator = game.get_player(creator_id)
      local force_name = creator and creator.valid and creator.force.name or runtime_state.player_force_name(creator_id)
      return contracts.create_contract(runtime_state.root().contracts, {
        creator_id = creator_id,
        creator_wallet_id = runtime_state.wallet_id_for_player(creator_id),
        force_name = force_name,
        title = title,
        description = description,
        amount = amount,
        tick = game.tick,
      })
    end,
    assign_contract = function(contract_id, player_id)
      local player = game.get_player(player_id)
      local result = contracts.assign_self(
        runtime_state.root().contracts,
        contract_id,
        player_id,
        game.tick,
        player and player.valid and player.force.name or runtime_state.player_force_name(player_id),
        runtime_state.wallet_id_for_player(player_id)
      )
      if result.ok then
        notifications.notify_contract_assigned(result.contract, player_id)
      end
      return result
    end,
    unassign_contract = function(contract_id, player_id)
      local player = game.get_player(player_id)
      return contracts.unassign_self(
        runtime_state.root().contracts,
        contract_id,
        player_id,
        game.tick,
        player and player.valid and player.force.name or nil
      )
    end,
    pay_contract = function(contract_id, actor_id)
      local player = game.get_player(actor_id)
      return contracts.payout(
        runtime_state.root().contracts,
        runtime_state.root().ledger,
        contract_id,
        actor_id,
        game.tick,
        player and player.valid and player.force.name or nil
      )
    end,
    reconcile_now = function()
      trade.reconcile_all_boxes(game.tick)
    end,
    reconcile_stats = function()
      local runtime = runtime_state.runtime()
      local queued = {}
      for _, box_id in ipairs(runtime.dirty_trade_boxes or {}) do
        queued[#queued + 1] = box_id
      end
      return {
        queue_size = #queued,
        queued_trade_boxes = queued,
        stats = runtime.reconcile_stats,
      }
    end,
    test_reset_reconcile_stats = function(clear_queue)
      trade.reset_reconcile_stats()
      if clear_queue then
        trade.clear_reconcile_queue()
      end
      return {
        ok = true,
      }
    end,
    tick_second_now = function()
      economy.tick_second(runtime_state.current_second(game.tick))
    end,
    test_note_manual_insertion = function(box_unit_number, player_index, item_name, quantity)
      local record = runtime_state.runtime().trade_boxes[util.id_key(box_unit_number)]
      local entity = record and record.entity
      if not entity or not entity.valid then
        return {
          ok = false,
          error = "entity_not_found",
        }
      end

      trade.note_manual_insertion(player_index, entity, item_name, quantity, game.tick)
      trade.note_inventory_change(player_index, game.tick)
      return {
        ok = true,
      }
    end,
    test_set_inserter_owner = function(inserter_unit_number, owner_player_index)
      local record = runtime_state.runtime().inserters[util.id_key(inserter_unit_number)]
      local entity = record and record.entity
      if not entity or not entity.valid then
        return {
          ok = false,
          error = "entity_not_found",
        }
      end

      entities.register_inserter(entity).owner_player_index = owner_player_index
      return {
        ok = true,
      }
    end,
    test_accept_remote_inserter_price = function(player_index, inserter_unit_number)
      local player = game.get_player(player_index)
      local record = runtime_state.runtime().inserters[util.id_key(inserter_unit_number)]
      if not player or not record or not record.entity.valid then return {ok = false} end

      local inserter = record.entity
      player.set_controller({type = defines.controllers.remote, position = inserter.position, surface = inserter.surface})
      player.opened = inserter
      handle_gui_opened({player_index = player_index, entity = inserter})
      local panel = player.gui.left[constants.gui.inserter_panel]
      local button = find_descendant(panel, constants.gui.inserter_accept_price)
      local ok = player.opened == inserter and button and button.visible and button.enabled
      if ok then gui.handle_click({player_index = player_index, element = button}) end
      player.opened = nil
      player.exit_remote_view()
      gui.hide_inserter_panel(player)
      return {ok = ok == true, accepted_unit_price = record.accepted_unit_price}
    end,
    test_save_remote_trade_box_order = function(player_index, box_unit_number)
      local player = game.get_player(player_index)
      local record = runtime_state.runtime().trade_boxes[util.id_key(box_unit_number)]
      if not player or not record or not record.entity.valid then return {ok = false} end

      local box = record.entity
      player.set_controller({type = defines.controllers.remote, position = box.position, surface = box.surface})
      player.opened = box
      handle_gui_opened({player_index = player_index, entity = box})
      local panel = player.gui.left[constants.gui.trade_box_root]
      local ok = player.opened == box and panel ~= nil
      if ok then
        find_descendant(panel, constants.gui.buy_order_item).elem_value = "iron-ore"
        local price = find_descendant(panel, constants.gui.buy_order_price)
        local save = find_descendant(panel, constants.gui.buy_order_save)
        price.text = "7"
        gui.handle_click({player_index = player_index, element = save})
        price.text = "8"
        gui.handle_click({player_index = player_index, element = save})
      end
      player.opened = nil
      player.exit_remote_view()
      gui.hide_trade_box_panel(player)
      trade.note_trade_box_context(player_index, nil)
      local order = orders.get_by_box_id(runtime_state.root().orders, record.box_id)
      return {ok = ok and order ~= nil, unit_price = order and order.unit_price, buyer_id = order and order.buyer_id}
    end,
    test_handle_fast_transfer = function(box_unit_number, player_index, from_player)
      local record = runtime_state.runtime().trade_boxes[util.id_key(box_unit_number)]
      local entity = record and record.entity
      if not entity or not entity.valid then
        return {
          ok = false,
          error = "entity_not_found",
        }
      end

      trade.handle_player_fast_transfer({
        entity = entity,
        player_index = player_index,
        from_player = from_player == true,
        tick = game.tick,
      })
      return {
        ok = true,
      }
    end,
    test_handle_drop_into_entity = function(box_unit_number, player_index)
      local record = runtime_state.runtime().trade_boxes[util.id_key(box_unit_number)]
      local entity = record and record.entity
      if not entity or not entity.valid then
        return {
          ok = false,
          error = "entity_not_found",
        }
      end

      trade.handle_player_drop_into_entity({
        entity = entity,
        player_index = player_index,
        tick = game.tick,
      })
      return {
        ok = true,
      }
    end,
    test_reconfigure_inserter = function(inserter_unit_number, direction)
      local record = runtime_state.runtime().inserters[util.id_key(inserter_unit_number)]
      local entity = record and record.entity
      if not entity or not entity.valid then
        return {
          ok = false,
          error = "entity_not_found",
        }
      end

      if direction ~= nil then
        entity.direction = direction
      end
      handle_inserter_reconfigured({entity = entity})
      return {
        ok = true,
        direction = entity.direction,
      }
    end,
    test_set_player_force = function(player_index, force_name)
      runtime_state.set_tracked_player_force(player_index, force_name)
      runtime_state.ensure_force_wallet(force_name)
      return {
        ok = true,
        wallet_id = runtime_state.wallet_id_for_player(player_index),
      }
    end,
    test_app_player_lifecycle = function(player_index, lifecycle, force_name, legacy_balance)
      local player = game.get_player(player_index)
      if not player or not player.valid then
        if force_name then
          runtime_state.set_tracked_player_force(player_index, force_name)
          runtime_state.ensure_force_wallet(force_name)
        end
        if legacy_balance and legacy_balance > 0 then
          ledger.credit(runtime_state.root().ledger, player_index, legacy_balance, "remote_test_seed_legacy_wallet")
        end
        runtime_state.migrate_legacy_player_wallet(player_index)
        local wallet_id = runtime_state.wallet_id_for_player(player_index)
        return {
          ok = runtime_state.root().ledger.balances[wallet_id] ~= nil,
          skipped = true,
          reason = "player_not_found",
          lifecycle = lifecycle,
          tracked_force_name = runtime_state.player_force_name(player_index),
          wallet_id = wallet_id,
          wallet_balance = runtime_state.root().ledger.balances[wallet_id] or 0,
          legacy_balance = runtime_state.root().ledger.balances[player_index] or 0,
          hud_balance_present = false,
        }
      end

      if force_name then
        local force = game.forces[force_name] or game.create_force(force_name)
        player.force = force
      end

      if legacy_balance and legacy_balance > 0 then
        ledger.credit(runtime_state.root().ledger, player.index, legacy_balance, "remote_test_seed_legacy_wallet")
      end

      if lifecycle == "created" then
        handle_player_created({player_index = player_index})
      elseif lifecycle == "joined" then
        handle_player_joined({player_index = player_index})
      elseif lifecycle == "changed_force" then
        handle_player_changed_force({player_index = player_index})
      else
        return {
          ok = false,
          error = "unknown_lifecycle",
        }
      end

      local wallet_id = runtime_state.wallet_id_for_player(player_index)
      local player_record = runtime_state.runtime().players[player_index]

      return {
        ok = player_record ~= nil and runtime_state.root().ledger.balances[wallet_id] ~= nil,
        lifecycle = lifecycle,
        tracked_force_name = player_record and player_record.force_name or nil,
        tracked_name = player_record and player_record.name or nil,
        wallet_id = wallet_id,
        wallet_balance = runtime_state.root().ledger.balances[wallet_id] or 0,
        legacy_balance = runtime_state.root().ledger.balances[player.index] or 0,
        hud_balance_present = gui.has_hud(player) == true,
      }
    end,
    test_app_force_created = function(force_name)
      local force = game.forces[force_name] or game.create_force(force_name)
      handle_force_created({force = force})
      local wallet_id = runtime_state.wallet_id_for_force(force_name)
      local balance = wallet_id and runtime_state.root().ledger.balances[wallet_id] or nil
      return {
        ok = wallet_id ~= nil and balance ~= nil,
        force_name = force_name,
        wallet_id = wallet_id,
        wallet_balance = balance,
      }
    end,
    test_app_force_merge = function(source_force_name, destination_force_name, amount)
      local source_force = game.forces[source_force_name] or game.create_force(source_force_name)
      local destination_force = game.forces[destination_force_name] or game.create_force(destination_force_name)
      handle_force_created({force = source_force})
      handle_force_created({force = destination_force})

      local source_wallet_id = runtime_state.wallet_id_for_force(source_force_name)
      local destination_wallet_id = runtime_state.wallet_id_for_force(destination_force_name)
      if amount and amount > 0 then
        ledger.credit(runtime_state.root().ledger, source_wallet_id, amount, "remote_test_force_merge_seed")
      end

      handle_forces_merged({
        source_name = source_force_name,
        destination = destination_force,
      })

      return {
        ok = (runtime_state.root().ledger.balances[source_wallet_id] or 0) == 0
          and (runtime_state.root().ledger.balances[destination_wallet_id] or 0) >= (amount or 0),
        source_wallet_id = source_wallet_id,
        destination_wallet_id = destination_wallet_id,
        source_balance = runtime_state.root().ledger.balances[source_wallet_id] or 0,
        destination_balance = runtime_state.root().ledger.balances[destination_wallet_id] or 0,
      }
    end,
    test_toggle_main_ui = function(player_index)
      local player = game.get_player(player_index)
      if not player or not player.valid then
        local item_name = "iron-ore"
        local item_sprite = "item/" .. item_name
        return {
          ok = prototypes.item[item_name] ~= nil
            and helpers.is_valid_sprite_path("utility/close")
            and helpers.is_valid_sprite_path("utility/close_black")
            and helpers.is_valid_sprite_path(item_sprite),
          skipped = true,
          reason = "player_not_found",
          fallback = {
            item_name = item_name,
            item_prototype_present = prototypes.item[item_name] ~= nil,
            item_sprite_valid = helpers.is_valid_sprite_path(item_sprite),
            close_sprite_valid = helpers.is_valid_sprite_path("utility/close"),
            close_black_sprite_valid = helpers.is_valid_sprite_path("utility/close_black"),
          },
        }
      end

      local opened, open_error = pcall(gui.toggle_main, player)
      if not opened then
        return {
          ok = false,
          error = open_error,
        }
      end

      local frame = player.gui.screen[constants.gui.screen_root]
      local present = {
        frame = frame ~= nil,
        main_tabs = find_descendant(frame, constants.gui.main_tabs) ~= nil,
      }

      local closed, close_error = pcall(gui.toggle_main, player)
      if not closed then
        return {
          ok = false,
          error = close_error,
          present = present,
        }
      end

      return {
        ok = present.frame and present.main_tabs and player.gui.screen[constants.gui.screen_root] == nil,
        present = present,
      }
    end,
    test_inspect_main_ui = function(player_index, selected_tab_index)
      local player = game.get_player(player_index)
      if not player or not player.valid then
        return {
          ok = false,
          error = "player_not_found",
        }
      end

      local opened, open_error = pcall(gui.open_main, player)
      if not opened then
        return {
          ok = false,
          error = open_error,
        }
      end

      local frame = player.gui.screen[constants.gui.screen_root]
      local tabs = find_descendant(frame, constants.gui.main_tabs)
      if tabs and selected_tab_index then
        tabs.selected_tab_index = selected_tab_index
      end
      gui.refresh_main(player)

      local economy_tab = find_descendant(frame, constants.gui.economy_tab)
      local graph_stack = find_descendant(economy_tab, "trade_mode_economy_graphs")
      local graph_rows = {}
      if graph_stack and graph_stack.valid then
        for index, child in ipairs(graph_stack.children) do
          local camera = find_first_descendant_by_type(child, "camera")
          graph_rows[#graph_rows + 1] = {
            index = index,
            type = child.type,
            direction = child.direction,
            camera_present = camera ~= nil,
            camera_width = camera and camera.style.minimal_width or nil,
            camera_height = camera and camera.style.minimal_height or nil,
          }
        end
      end

      local container_children = {}
      if economy_tab and economy_tab.valid then
        for index, child in ipairs(economy_tab.children) do
          container_children[#container_children + 1] = {
            index = index,
            type = child.type,
            direction = child.direction,
            child_count = #child.children,
          }
        end
      end

      local result = {
        ok = frame ~= nil and tabs ~= nil and economy_tab ~= nil,
        selected_tab_index = tabs and tabs.selected_tab_index or nil,
        economy_tab_present = economy_tab ~= nil,
        economy_container_children = container_children,
        graph_stack = {
          present = graph_stack ~= nil,
          type = graph_stack and graph_stack.type or nil,
          direction = graph_stack and graph_stack.direction or nil,
          child_count = graph_stack and #graph_stack.children or 0,
          rows = graph_rows,
        },
      }

      gui.close_main(player)
      return result
    end,
    test_economy_ubi_settings = function(player_index)
      local player = game.get_player(player_index)
      local original_admin = player.admin
      local original_config = runtime_state.root().ubi_config
      local defaults = runtime_state.ubi_config()
      player.admin = false
      gui.open_main(player)
      local frame = player.gui.screen[constants.gui.screen_root]
      find_descendant(frame, constants.gui.main_tabs).selected_tab_index = 3
      gui.refresh_main(player)
      local hidden_for_non_admin = find_descendant(frame, "trade_mode_ubi_settings") == nil
      player.admin = true
      gui.refresh_main(player)
      local base = find_descendant(frame, "trade_mode_ubi_base")
      local scale = find_descendant(frame, "trade_mode_ubi_scale")
      local save = find_descendant(frame, "trade_mode_ubi_save")
      base.text = "0.25"
      scale.text = "0.002"
      gui.refresh_main(player)
      local draft_preserved = base.valid and base.text == "0.25" and scale.valid and scale.text == "0.002"
      player.admin = false
      gui.handle_click({player_index = player_index, element = save})
      local unauthorized_change_blocked = runtime_state.root().ubi_config == original_config
      player.admin = true
      gui.handle_click({player_index = player_index, element = save})
      local saved = runtime_state.ubi_config()
      runtime_state.root().ubi_config = original_config
      player.admin = original_admin
      gui.close_main(player)
      return {
        ok = hidden_for_non_admin and unauthorized_change_blocked and draft_preserved
          and defaults.base_income == 0 and defaults.income_scale == 0.004
          and saved.base_income == 0.25 and saved.income_scale == 0.002,
        hidden_for_non_admin = hidden_for_non_admin,
        unauthorized_change_blocked = unauthorized_change_blocked,
        draft_preserved = draft_preserved,
        defaults = defaults,
        saved = saved,
      }
    end,
    test_app_gui_context_switches = function(player_index, box_unit_number, inserter_unit_number)
      local player = game.get_player(player_index)
      if not player or not player.valid then
        return {
          ok = true,
          skipped = true,
          reason = "player_not_found",
          fallback = {
            trade_box_entity_present = runtime_state.runtime().trade_boxes[util.id_key(box_unit_number)] ~= nil,
            inserter_entity_present = runtime_state.runtime().inserters[util.id_key(inserter_unit_number)] ~= nil,
            inserter_panel_contract = gui.inserter_panel_contract(),
          },
        }
      end

      local box_record = runtime_state.runtime().trade_boxes[util.id_key(box_unit_number)]
      local box = box_record and box_record.entity
      local inserter_record = runtime_state.runtime().inserters[util.id_key(inserter_unit_number)]
      local inserter = inserter_record and inserter_record.entity
      if not box or not box.valid or not inserter or not inserter.valid then
        return {
          ok = false,
          error = "entity_not_found",
        }
      end

      local previous_position, previous_surface = player.position, player.surface
      player.teleport({box.position.x, box.position.y + 2}, box.surface)
      player.opened = box
      handle_gui_opened({
        player_index = player_index,
        entity = box,
      })
      local trade_box_open = {
        trade_box_panel_present = player.gui.relative[constants.gui.trade_box_root] ~= nil or player.gui.left[constants.gui.trade_box_root] ~= nil,
        inserter_panel_present = player.gui.relative[constants.gui.inserter_panel] ~= nil or player.gui.left[constants.gui.inserter_panel] ~= nil,
        opened_trade_box_id = runtime_state.runtime().players[player_index] and runtime_state.runtime().players[player_index].opened_trade_box_id or nil,
      }

      player.opened = inserter
      handle_gui_opened({
        player_index = player_index,
        entity = inserter,
      })
      local inserter_open = {
        trade_box_panel_present = player.gui.relative[constants.gui.trade_box_root] ~= nil or player.gui.left[constants.gui.trade_box_root] ~= nil,
        inserter_panel_present = player.gui.relative[constants.gui.inserter_panel] ~= nil or player.gui.left[constants.gui.inserter_panel] ~= nil,
        player_opened_matches = player.opened == inserter,
        opened_trade_box_id = runtime_state.runtime().players[player_index] and runtime_state.runtime().players[player_index].opened_trade_box_id or nil,
      }

      player.opened = nil
      handle_gui_opened({
        player_index = player_index,
        entity = nil,
      })
      local neutral_open = {
        trade_box_panel_present = player.gui.relative[constants.gui.trade_box_root] ~= nil or player.gui.left[constants.gui.trade_box_root] ~= nil,
        inserter_panel_present = player.gui.relative[constants.gui.inserter_panel] ~= nil or player.gui.left[constants.gui.inserter_panel] ~= nil,
        opened_trade_box_id = runtime_state.runtime().players[player_index] and runtime_state.runtime().players[player_index].opened_trade_box_id or nil,
      }
      player.teleport(previous_position, previous_surface)

      gui.open_main(player)
      local main = player.gui.screen[constants.gui.screen_root]
      local close_target = find_descendant(main, constants.gui.main_tabs) or main
      handle_gui_closed({
        player_index = player_index,
        gui_type = defines.gui_type.custom,
        element = close_target,
      })
      local closed_by_element = player.gui.screen[constants.gui.screen_root] == nil

      gui.open_main(player)
      player.opened = nil
      handle_gui_closed({
        player_index = player_index,
        gui_type = defines.gui_type.custom,
        element = nil,
      })
      local closed_without_element = player.gui.screen[constants.gui.screen_root] == nil

      return {
        ok = trade_box_open.trade_box_panel_present
          and not trade_box_open.inserter_panel_present
          and trade_box_open.opened_trade_box_id == util.id_key(box.unit_number)
          and not inserter_open.trade_box_panel_present
          and inserter_open.inserter_panel_present
          and inserter_open.player_opened_matches
          and inserter_open.opened_trade_box_id == nil
          and not neutral_open.trade_box_panel_present
          and not neutral_open.inserter_panel_present
          and neutral_open.opened_trade_box_id == nil
          and closed_by_element
          and closed_without_element,
        trade_box_open = trade_box_open,
        inserter_open = inserter_open,
        neutral_open = neutral_open,
        closed_by_element = closed_by_element,
        closed_without_element = closed_without_element,
      }
    end,
    test_app_chart_tag_refresh = function(box_unit_number)
      local box_id = util.id_key(box_unit_number)
      local record = runtime_state.runtime().trade_boxes[box_id]
      local entity = record and record.entity
      if not entity or not entity.valid then
        return {
          ok = false,
          error = "entity_not_found",
        }
      end

      entities.refresh_tags_for_box(box_id)
      local initial_count = valid_market_tag_count(box_id)
      destroy_market_tags_for_test(box_id)

      handle_chunk_charted({
        surface_index = entity.surface.index,
        force = entity.force,
        area = {
          {entity.position.x + 10, entity.position.y + 10},
          {entity.position.x + 12, entity.position.y + 12},
        },
      })
      local after_miss_count = valid_market_tag_count(box_id)

      handle_chunk_charted({
        surface_index = entity.surface.index,
        force = entity.force,
        area = {
          {entity.position.x - 1, entity.position.y - 1},
          {entity.position.x + 1, entity.position.y + 1},
        },
      })
      local after_hit_count = valid_market_tag_count(box_id)

      destroy_market_tags_for_test(box_id)
      handle_runtime_mod_setting_changed({
        setting = constants.setting_enable_chart_tags,
        setting_type = "runtime-global",
      })
      local after_setting_refresh_count = valid_market_tag_count(box_id)

      return {
        ok = initial_count > 0 and after_miss_count == 0 and after_hit_count > 0 and after_setting_refresh_count > 0,
        initial_count = initial_count,
        after_miss_count = after_miss_count,
        after_hit_count = after_hit_count,
        after_setting_refresh_count = after_setting_refresh_count,
      }
    end,
    test_inserter_gui_attachment = function(player_index, inserter_unit_number)
      local player = game.get_player(player_index)
      if not player or not player.valid then
        return {
          ok = false,
          error = "player_not_found",
        }
      end

      local record = runtime_state.runtime().inserters[util.id_key(inserter_unit_number)]
      local entity = record and record.entity
      if not entity or not entity.valid or entity.type ~= "inserter" then
        return {
          ok = false,
          error = "entity_not_found",
        }
      end

      player.opened = entity
      handle_gui_opened({
        player_index = player_index,
        entity = entity,
      })

      local open_panel = player.gui.relative[constants.gui.inserter_panel]
      local accept_price = find_descendant(open_panel, constants.gui.inserter_accept_price)
      local reset_button = find_descendant(open_panel, constants.gui.inserter_reset_pending)
      local open_state = {
        panel_present = open_panel ~= nil,
        relative_present = player.gui.relative[constants.gui.inserter_panel] ~= nil,
        left_present = player.gui.left[constants.gui.inserter_panel] ~= nil,
        accept_price_button_present = accept_price ~= nil,
        reset_button_present = reset_button ~= nil,
        player_opened_matches = player.opened == entity,
      }

      player.opened = nil
      handle_gui_closed({
        player_index = player_index,
        gui_type = defines.gui_type.entity,
        entity = entity,
      })

      local closed_panel = player.gui.relative[constants.gui.inserter_panel] or player.gui.left[constants.gui.inserter_panel]
      local close_state = {
        panel_present = closed_panel ~= nil,
      }

      return {
        ok = open_state.panel_present
          and open_state.relative_present
          and not open_state.left_present
          and open_state.accept_price_button_present
          and open_state.reset_button_present
          and open_state.player_opened_matches
          and not close_state.panel_present,
        open = open_state,
        close = close_state,
      }
    end,
  })
end

function app.register()
  commands_runtime.register()
  add_remote_interface()
  wallet_api.register()

  script.on_init(function()
    runtime_state.initialize()
    charts_runtime.initialize()
    initialize_force_wallets()
    initialize_players()
    scan_existing_trade_boxes()
    scan_existing_inserters()
    trade.mark_all_trade_boxes_dirty()
    entities.refresh_all_tags()
  end)

  script.on_configuration_changed(function()
    runtime_state.initialize()
    runtime_state.runtime().pickup_index = nil
    entities.prune_invalid_records()
    entities.refresh_inserters_on_configuration_change()
    charts_runtime.initialize()
    initialize_force_wallets()
    initialize_players()
    scan_existing_trade_boxes()
    scan_existing_inserters()
    trade.mark_all_trade_boxes_dirty()
    entities.refresh_all_tags()
  end)

  local function handle_surface_removal(event)
    local runtime = runtime_state.runtime()
    local removed = {}
    for box_id, record in pairs(runtime.trade_boxes) do
      if not record.entity.valid or record.entity.surface.index == event.surface_index then
        removed[#removed + 1] = box_id
      end
    end
    for _, box_id in ipairs(removed) do entities.unregister_trade_box(box_id) end
  end
  script.on_event(defines.events.on_pre_surface_deleted, handle_surface_removal)
  script.on_event(defines.events.on_pre_surface_cleared, handle_surface_removal)
  script.on_event(defines.events.on_player_created, handle_player_created)
  script.on_event(defines.events.on_player_joined_game, handle_player_joined)
  script.on_event(defines.events.on_player_changed_force, handle_player_changed_force)
  script.on_event(defines.events.on_force_created, handle_force_created)
  script.on_event(defines.events.on_force_friends_changed, handle_force_friends_changed)
  script.on_event(defines.events.on_forces_merged, handle_forces_merged)
  script.on_event(defines.events.on_entity_cloned, function(event)
    local entity = event.destination
    if entity and entity.valid and entity.type == "inserter" then
      local source = event.source
      local source_record = source and source.valid and runtime_state.runtime().inserters[util.id_key(source.unit_number)]
      local connection = source and source.valid and runtime_state.runtime().shop_arms[source.unit_number]
      if connection and connection.blocked then entity.disabled_by_script = false end
      if source_record and source_record.budget_applied then
        entity.disabled_by_script = source_record.original_disabled_by_script or false
        entity.inserter_stack_size_override = source_record.original_stack_override or 0
      end
    end
    handle_built_entity(event)
  end)
  script.on_event(defines.events.on_built_entity, handle_built_entity, tracked_entity_filters)
  script.on_event(defines.events.on_robot_built_entity, handle_built_entity, tracked_entity_filters)
  script.on_event(defines.events.on_space_platform_built_entity, handle_built_entity, tracked_entity_filters)
  script.on_event(defines.events.script_raised_built, handle_built_entity, tracked_entity_filters)
  script.on_event(defines.events.script_raised_revive, handle_built_entity, tracked_entity_filters)
  script.on_event(defines.events.on_pre_player_mined_item, handle_removed_entity, tracked_entity_filters)
  script.on_event(defines.events.on_robot_pre_mined, handle_removed_entity, tracked_entity_filters)
  script.on_event(defines.events.on_space_platform_pre_mined, handle_removed_entity, tracked_entity_filters)
  script.on_event(defines.events.on_entity_died, handle_removed_entity, tracked_entity_filters)
  script.on_event(defines.events.script_raised_destroy, handle_removed_entity, tracked_entity_filters)
  script.on_event(defines.events.on_object_destroyed, handle_object_destroyed)
  script.on_event(defines.events.on_player_rotated_entity, handle_inserter_reconfigured)
  script.on_event(defines.events.on_player_flipped_entity, handle_inserter_reconfigured)
  script.on_event(defines.events.script_raised_teleported, function(event)
    local entity = event.entity
    if not entity or not entity.valid then return end
    if entity.type == "inserter" then
      handle_inserter_reconfigured(event)
    else
      pickups.changed(entity)
      if entity.name == constants.entity_name then trade.mark_box_dirty(entity.unit_number) end
    end
  end, tracked_entity_filters)
  script.on_event(defines.events.on_selected_entity_changed, handle_selected_entity_changed)
  script.on_event(defines.events.on_gui_opened, handle_gui_opened)
  script.on_event(defines.events.on_gui_closed, handle_gui_closed)
  script.on_event(defines.events.on_gui_checked_state_changed, function(event)
    local control = event.element
    if control.name ~= "trade_enabled" then return end
    local player = game.get_player(event.player_index)
    local shop = runtime_state.runtime().market_chests[control.tags.unit]
    local e = shop and shop.entity or player.opened
    if not e or not e.valid or e.object_name ~= "LuaEntity" or not shops.container(e)
      or e.unit_number ~= control.tags.unit or e.force ~= player.force or not player.can_reach_entity(e) then
      control.state = shop ~= nil
      return
    end
    if control.state then
      for _, viewer in pairs(game.connected_players) do
        if viewer.opened == e then viewer.opened = nil end
      end
      shop_gui.open(player, shops.register(e))
    elseif shop then
      runtime_state.runtime().market_chests[e.unit_number] = nil
      e.operable = true
      e.minable_flag = shop.was_minable ~= false
      shops.guard_selection()
      shop_gui.close(player)
      player.opened = e
    end
  end)
  script.on_event(defines.events.on_gui_click, gui.handle_click)
  script.on_event(defines.events.on_gui_selected_tab_changed, gui.handle_selected_tab_changed)
  script.on_event(defines.events.on_gui_selection_state_changed, gui.handle_selection_state_changed)
  script.on_event(defines.events.on_gui_text_changed, gui.handle_text_changed)
  script.on_event(defines.events.on_gui_elem_changed, gui.handle_elem_changed)
  script.on_event(defines.events.on_lua_shortcut, handle_shortcut)
  script.on_event(constants.custom_input_name, handle_custom_input)
  script.on_event("trade-mode-open-shop", function(event)
    local player = game.get_player(event.player_index)
    local entity = player.selected
    if shops.container(entity) and runtime_state.runtime().market_chests[entity.unit_number] then
      shop_gui.open(player, shops.register(entity))
    end
  end)
  script.on_event(defines.events.on_chunk_charted, handle_chunk_charted)
  script.on_event(defines.events.on_runtime_mod_setting_changed, handle_runtime_mod_setting_changed)
  script.on_event(defines.events.on_player_dropped_item_into_entity, function(event)
    shops.deposit(event)
    trade.handle_player_drop_into_entity(event)
  end)
  script.on_event(defines.events.on_player_fast_transferred, function(event)
    if event.from_player then shops.deposit(event) end
    trade.handle_player_fast_transfer(event)
  end)
  script.on_event({defines.events.on_player_main_inventory_changed, defines.events.on_player_cursor_stack_changed}, function(event)
    trade.note_inventory_change(event.player_index, event.tick)
  end)

  script.on_nth_tick(1, function(event)
    shops.tick(event.tick)
    trade.process_reconcile_queue(event.tick)
    if event.tick % constants.ticks.ui_refresh == 0 then inserter_alerts.refresh() end
  end)
  script.on_nth_tick(constants.ticks.second, function(event)
    economy.tick_second(runtime_state.current_second(event.tick))
  end)
  script.on_nth_tick(constants.ticks.ui_refresh, function()
    for _, player in pairs(game.connected_players) do
      gui.refresh_context_panels(player)
    end
  end)
end

return app
