local coverage = require("__factorio-trade-mode__.tests.coverage")
local coverage_start = coverage.start()
local constants = require("__factorio-trade-mode__.trade_mode.runtime.constants")
local pure_suite = require("__factorio-trade-mode__.tests.pure_suite")
local util = require("__factorio-trade-mode__.trade_mode.core.util")
local ubi = require("__factorio-trade-mode__.trade_mode.core.ubi")
local report_log_prefix = "TRADE_MODE_TEST_REPORT "
local synthetic_seller_id = 101
local synthetic_inserter_overflow_seller_id = 3
local synthetic_bulk_full_seller_id = 55
local synthetic_bulk_partial_seller_id = 56

local function add_result(name, ok, pass_condition, setup_steps, details)
  storage.test_state.results[#storage.test_state.results + 1] = {
    name = name,
    ok = ok,
    pass_condition = pass_condition,
    setup_steps = setup_steps,
    details = details,
  }
end

local function ensure_state()
  storage.test_state = storage.test_state or {
    started = false,
    finished = false,
    results = {},
    checkpoints = {},
  }
  return storage.test_state
end

local function surface()
  return game.surfaces["nauvis"]
end

local function remote_call(name, ...)
  return remote.call(constants.mod_name, name, ...)
end

local function snapshot()
  return remote_call("state_snapshot")
end

local function merge_coverage_reports(left, right)
  local merged = {
    available = (left and left.available) or (right and right.available) or false,
    start = (left and left.start) or (right and right.start) or {
      ok = false,
      error = "coverage_not_started",
    },
    files = {},
    summary = {
      executed_file_count = 0,
      unique_executed_line_count = 0,
      total_hit_count = 0,
    },
  }

  local function merge_single(report)
    if not report or type(report.files) ~= "table" then
      return
    end

    for file_path, file_report in pairs(report.files) do
      local target = merged.files[file_path]
      if not target then
        target = {
          executed_lines = {},
          unique_executed_line_count = 0,
          total_hit_count = 0,
        }
        merged.files[file_path] = target
      end

      local seen_lines = {}
      for _, line_number in ipairs(target.executed_lines) do
        seen_lines[line_number] = true
      end

      for _, line_number in ipairs(file_report.executed_lines or {}) do
        if not seen_lines[line_number] then
          target.executed_lines[#target.executed_lines + 1] = line_number
          seen_lines[line_number] = true
        end
      end

      table.sort(target.executed_lines)
      target.unique_executed_line_count = #target.executed_lines
      target.total_hit_count = target.total_hit_count + (file_report.total_hit_count or 0)
    end
  end

  merge_single(left)
  merge_single(right)

  for _, file_report in pairs(merged.files) do
    merged.summary.executed_file_count = merged.summary.executed_file_count + 1
    merged.summary.unique_executed_line_count = merged.summary.unique_executed_line_count + file_report.unique_executed_line_count
    merged.summary.total_hit_count = merged.summary.total_hit_count + file_report.total_hit_count
  end

  return merged
end

local function find_order_row(rows, box_id)
  for _, row in ipairs(rows) do
    if row.box_id == box_id then
      return row
    end
  end
  return nil
end

local function clear_area(area)
  for _, entity in pairs(surface().find_entities_filtered({area = area})) do
    if entity.valid and entity.type ~= "character" and entity.force.name ~= "enemy" and entity.force.name ~= "neutral" then
      entity.destroy({raise_destroy = true})
    end
  end
end

local function raise_built(entity)
  script.raise_script_built({entity = entity})
end

local function player_force()
  return game.forces.player
end

local function create_trade_box(position)
  local entity = surface().create_entity({
    name = "trade-box",
    position = position,
    force = player_force(),
    create_build_effect_smoke = false,
  })
  raise_built(entity)
  return entity
end

local function create_container(name, position)
  local entity = surface().create_entity({
    name = name,
    position = position,
    force = player_force(),
    create_build_effect_smoke = false,
  })
  raise_built(entity)
  return entity
end

local function create_burner_inserter(position, direction, owner_player_index)
  local entity = surface().create_entity({
    name = "burner-inserter",
    position = position,
    direction = direction,
    force = player_force(),
    create_build_effect_smoke = false,
  })
  raise_built(entity)
  entity.get_fuel_inventory().insert({name = "coal", count = 10})
  local bind_result = {
    ok = true,
    skipped = owner_player_index == nil,
  }
  if owner_player_index ~= nil then
    bind_result = remote_call("test_set_inserter_owner", entity.unit_number, owner_player_index)
  end
  return entity, bind_result
end

local function create_powered_bulk_inserter(position, direction, owner_player_index)
  player_force().bulk_inserter_capacity_bonus = math.max(player_force().bulk_inserter_capacity_bonus or 0, 4)

  local pole = surface().create_entity({
    name = "small-electric-pole",
    position = {position[1], position[2] + 1},
    force = player_force(),
    create_build_effect_smoke = false,
  })
  raise_built(pole)

  local interface = surface().create_entity({
    name = "electric-energy-interface",
    position = {position[1] + 1, position[2] + 1},
    force = player_force(),
    create_build_effect_smoke = false,
  })
  raise_built(interface)
  interface.electric_buffer_size = 10000000
  interface.power_production = 1000000
  interface.energy = 10000000

  local entity = surface().create_entity({
    name = "bulk-inserter",
    position = position,
    direction = direction,
    force = player_force(),
    create_build_effect_smoke = false,
  })
  raise_built(entity)
  local bind_result = remote_call("test_set_inserter_owner", entity.unit_number, owner_player_index)
  return entity, bind_result, pole, interface
end

local function count_ground_items(area, item_name)
  local count = 0
  for _, entity in ipairs(surface().find_entities_filtered({
    area = area,
    name = "item-on-ground",
  })) do
    local stack = entity.stack
    if stack and stack.valid_for_read and (item_name == nil or stack.name == item_name) then
      count = count + stack.count
    end
  end
  return count
end

local function box_filter_item(box)
  local inventory = box.get_inventory(defines.inventory.chest)
  if not inventory.supports_filters() or #inventory <= 0 then
    return nil
  end
  local filter = inventory.get_filter(1)
  if type(filter) == "table" then
    return filter.name
  end
  return filter
end

local function run_ui_open_case()
  local result = remote_call("test_toggle_main_ui", 1)
  add_result(
    "Scenario I: Main UI opens and closes without runtime errors",
    result.ok == true,
    "Opening the main trade UI creates the expected root widgets and closing it removes them again.",
    {
      "Invoke the same toggle logic used by the shortcut for player 1.",
      "Verify the main frame and tabbed pane are created.",
      "Toggle again and verify the window closes cleanly.",
    },
    result
  )
end

local function run_app_player_lifecycle_case()
  local player = game.get_player(1)
  local original_force = player and player.force
  local joined = remote_call("test_app_player_lifecycle", 1, "joined", "team-life-a", 17)
  local changed = remote_call("test_app_player_lifecycle", 1, "changed_force", "team-life-b", 9)
  if player then
    player.force = original_force
  end
  add_result(
    "App events: player join and force-change handlers migrate wallets and refresh tracking",
    joined.ok
      and changed.ok
      and joined.tracked_force_name == "team-life-a"
      and joined.wallet_id == "force:team-life-a"
      and joined.wallet_balance >= 17
      and joined.legacy_balance == 0
      and (joined.skipped == true or joined.hud_balance_present)
      and changed.tracked_force_name == "team-life-b"
      and changed.wallet_id == "force:team-life-b"
      and changed.wallet_balance >= 9
      and changed.legacy_balance == 0
      and (changed.skipped == true or changed.hud_balance_present),
    "The player lifecycle event handlers should track the current force, migrate any legacy personal balance into the right wallet, and keep HUD state alive.",
    {
      "Seed legacy funds on player 1 and invoke the joined-game path after moving them to a team force.",
      "Repeat with a second team force through the changed-force path.",
      "Verify each handler leaves the personal wallet empty and the correct shared wallet funded.",
    },
    {
      joined = joined,
      changed = changed,
    }
  )
end

local function run_app_force_events_case()
  local created = remote_call("test_app_force_created", "team-force-created")
  local merged = remote_call("test_app_force_merge", "team-merge-source", "team-merge-destination", 23)
  add_result(
    "App events: force creation and merge handlers provision and transfer shared wallets",
    created.ok
      and created.wallet_id == "force:team-force-created"
      and merged.ok
      and merged.source_balance == 0
      and merged.destination_balance == 23,
    "Creating a non-default force should provision its wallet, and merging forces should transfer the source balance into the destination wallet exactly once.",
    {
      "Create a synthetic team force and invoke the force-created handler.",
      "Seed a source force wallet, then invoke the forces-merged handler.",
      "Verify the destination wallet receives the full transferred balance.",
    },
    {
      created = created,
      merged = merged,
    }
  )
end

local function run_app_gui_context_case()
  clear_area({{366, -4}, {374, 4}})

  local box = create_trade_box({370, 0})
  remote_call("create_order", box.unit_number, 68, "iron-ore", 10)
  local inserter = create_burner_inserter({369, 0}, defines.direction.west, synthetic_seller_id)
  local result = remote_call("test_app_gui_context_switches", 1, box.unit_number, inserter.unit_number)

  add_result(
    "App GUI events: opened and closed handlers switch contextual panels correctly",
    result.ok
      and (
        result.skipped == true or
        (
          result.trade_box_open ~= nil and
          result.inserter_open ~= nil and
          result.neutral_open ~= nil
        )
      ),
    "Opening a trade box should show the box panel, opening an inserter should replace it with the inserter panel, neutral opens should clear both, and the custom window close paths should dismiss the main UI.",
    {
      "Create a trade box plus a nearby inserter for player 1 to inspect.",
      "Invoke GUI-opened for the trade box, the inserter, and then a neutral open with no entity.",
      "Exercise both custom GUI-closed branches: descendant close and nil-element close.",
    },
    result
  )

  local remote_box = create_trade_box({372, 2})
  local saved = remote_call("test_save_remote_trade_box_order", 1, remote_box.unit_number)
  add_result(
    "Remote trade box creates and edits orders",
    saved.ok and saved.unit_price == 8 and saved.buyer_id == 1,
    "A player can create a buy order and change its price from remote view.",
    {"Open the box remotely, save an order, and change its price."},
    saved
  )
end

local function run_app_chart_tag_event_case()
  clear_area({{376, -4}, {384, 4}})

  local box = create_trade_box({380, 0})
  remote_call("create_order", box.unit_number, 69, "iron-ore", 10)
  local result = remote_call("test_app_chart_tag_refresh", box.unit_number)

  add_result(
    "App chart events: chunk-chart and setting-change handlers refresh market tags",
    result.ok,
    "Chunk-chart refresh should ignore boxes outside the reported area, restore tags for matching boxes inside the area, and the runtime setting change path should rebuild tags globally.",
    {
      "Create an active trade-box order so the box should publish a chart tag.",
      "Clear the cached tags, then invoke chunk-chart once with a miss area and once with a matching area.",
      "Clear the tags again and invoke the runtime-setting-changed handler to force a global refresh.",
    },
    result
  )
end

local function run_manual_trade_case()
  clear_area({{-5, -5}, {5, 5}})

  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_seller_id)] or 0
  remote_call("credit_player", 2, 100)

  local box = create_trade_box({0, 0})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 2, "iron-ore", 10)

  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 5})
  local manual_note = remote_call("test_note_manual_insertion", box.unit_number, synthetic_seller_id, "iron-ore", 5)
  remote_call("reconcile_now")

  local after = snapshot()
  local seller_after = after.balances[tostring(synthetic_seller_id)] or 0
  local buyer_after = after.balances["2"] or 0
  local box_count = box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local live_order = nil
  for _, row in ipairs(after.orders) do
    if row.box_id == box_id then
      live_order = row
      break
    end
  end
  add_result(
    "Scenario A: Two-player manual box trade happy path",
    seller_after - seller_before == 50 and buyer_after == 50 and box_count == 5,
    "Seller balance delta is 50, buyer 2 balance is 50, and the trade box holds 5 iron ore.",
    {
      "Credit buyer account 2 with 100 gold.",
      "Create a trade box and buy order for iron ore at 10 gold.",
      "Insert 5 iron ore via player fast transfer event path.",
    },
    {
      seller_before = seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      box_count = box_count,
      created_ok = created.ok,
      manual_note_ok = manual_note.ok,
      manual_note_error = manual_note.error,
      created_box_id = created.order and created.order.box_id or "missing",
      box_id = box_id,
      tracked_trade_boxes = after.tracked_trade_boxes,
      order_found = live_order ~= nil,
      order_status = live_order and live_order.status or "missing",
      order_total_traded = live_order and live_order.total_traded or 0,
    }
  )
end

local function run_manual_overflow_case()
  clear_area({{-5, 6}, {5, 16}})

  local before = snapshot()
  local seller_before_balance = before.balances[tostring(synthetic_seller_id)] or 0
  remote_call("credit_player", 23, 30)

  local box = create_trade_box({0, 10})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 23, "iron-ore", 10)

  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 5})
  local manual_note = remote_call("test_note_manual_insertion", box.unit_number, synthetic_seller_id, "iron-ore", 5)
  remote_call("reconcile_now")

  local after = snapshot()
  local seller_after_balance = after.balances[tostring(synthetic_seller_id)] or 0
  local buyer_after = after.balances["23"] or 0
  local box_count = box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local live_order = nil
  for _, row in ipairs(after.orders) do
    if row.box_id == box_id then
      live_order = row
      break
    end
  end

  add_result(
    "Scenario F: Manual overflow only sells the affordable subset",
    seller_after_balance - seller_before_balance == 30
      and buyer_after == 0
      and box_count == 3
      and (live_order and live_order.total_traded == 30 and live_order.total_units_traded == 3 or false),
    "Seller earns 30 gold, buyer 23 ends at 0, the trade box keeps 3 iron ore, and the order records only 3 sold units.",
    {
      "Credit buyer account 23 with 30 gold.",
      "Create a trade box and buy order for 5 iron ore at 10 gold each.",
      "Insert all 5 manually and reconcile once.",
    },
    {
      seller_before_balance = seller_before_balance,
      seller_after_balance = seller_after_balance,
      buyer_after = buyer_after,
      box_count = box_count,
      created_ok = created.ok,
      manual_note_ok = manual_note.ok,
      order_found = live_order ~= nil,
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
    }
  )
end

local function setup_automated_trade_case(case_name, area_origin_x, buyer_id, buyer_credit, expected_box_count)
  clear_area({{area_origin_x - 4, -4}, {area_origin_x + 4, 4}})

  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_seller_id)] or 0
  if buyer_credit > 0 then
    remote_call("credit_player", buyer_id, buyer_credit)
  end

  local source = create_container("steel-chest", {area_origin_x, 0})
  local box = create_trade_box({area_origin_x + 2, 0})
  local inserter, bind_result = create_burner_inserter({area_origin_x + 1, 0}, defines.direction.west, synthetic_seller_id)
  source.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = expected_box_count})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, buyer_id, "iron-ore", 10)

  ensure_state().checkpoints[case_name] = {
    seller_before = seller_before,
    buyer_id = buyer_id,
    box = box,
    box_id = box_id,
    source = source,
    inserter = inserter,
    due_tick = game.tick + 240,
    expected_box_count = expected_box_count,
    created_ok = created.ok,
    created_box_id = created.order and created.order.box_id or "missing",
    owner_bind_ok = bind_result.ok,
    owner_bind_error = bind_result.error,
  }
end

local function check_automated_trade_case()
  local checkpoint = ensure_state().checkpoints["scenario_b"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  local after = snapshot()
  local seller_after = after.balances[tostring(synthetic_seller_id)] or 0
  local buyer_after = after.balances[tostring(checkpoint.buyer_id)] or 0
  local box_count = checkpoint.box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local source_count = checkpoint.source.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local held_count = checkpoint.inserter.held_stack.valid_for_read and checkpoint.inserter.held_stack.count or 0
  local inserter_stat = after.inserter_stats[util.id_key(checkpoint.inserter.unit_number)]
  local payout = inserter_stat and inserter_stat.lifetime_payout or 0
  local live_order = nil
  for _, row in ipairs(after.orders) do
    if row.box_id == checkpoint.box_id then
      live_order = row
      break
    end
  end

  add_result(
    "Scenario B: Inserter-owned automation trade attribution",
    seller_after - checkpoint.seller_before == 30 and buyer_after == 70 and box_count == 3 and payout == 30,
    "Seller balance delta is 30, buyer balance is 70, trade box has 3 iron ore, and inserter lifetime payout is 30.",
    {
      "Create a source chest, burner inserter, and trade box in a straight line.",
      "Credit buyer account 20 with 100 gold and create an order for 3 iron ore.",
      "Let the inserter move items for 240 ticks.",
    },
    {
      seller_before = checkpoint.seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      box_count = box_count,
      source_count = source_count,
      held_count = held_count,
      inserter_payout = payout,
      inserter_active = checkpoint.inserter.active,
      drop_target_name = checkpoint.inserter.drop_target and checkpoint.inserter.drop_target.valid and checkpoint.inserter.drop_target.name or "nil",
      pickup_target_name = checkpoint.inserter.pickup_target and checkpoint.inserter.pickup_target.valid and checkpoint.inserter.pickup_target.name or "nil",
      created_ok = checkpoint.created_ok,
      created_box_id = checkpoint.created_box_id,
      owner_bind_ok = checkpoint.owner_bind_ok,
      owner_bind_error = checkpoint.owner_bind_error,
      tracked_trade_boxes = after.tracked_trade_boxes,
      tracked_inserters = after.tracked_inserters,
      order_found = live_order ~= nil,
      order_status = live_order and live_order.status or "missing",
      order_total_traded = live_order and live_order.total_traded or 0,
    }
  )

  local status_report = after.reports.trade_status
  local money_report = after.reports.trade_money_last_minute
  add_result(
    "Admin command reports reflect last-minute trade metrics",
    string.find(status_report, "money_traded_last_minute: 180", 1, true) ~= nil and string.find(money_report, "value: 180", 1, true) ~= nil,
    "trade_status and trade_money_last_minute both report 180 after the manual, overflow, team-wallet, and automated trade scenarios.",
    {
      "Run the manual, overflow, team-wallet, and automated trade scenarios first.",
      "Read the same formatted report strings used by the slash commands.",
    },
    {
      trade_status = status_report,
      trade_money_last_minute = money_report,
    }
  )

  ensure_state().checkpoints["scenario_b"] = nil
end

local function check_insufficient_funds_case()
  local checkpoint = ensure_state().checkpoints["scenario_c"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  local after = snapshot()
  local seller_after = after.balances[tostring(synthetic_seller_id)] or 0
  local box_count = checkpoint.box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local source_count = checkpoint.source.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local held_count = checkpoint.inserter.held_stack.valid_for_read and checkpoint.inserter.held_stack.count or 0
  local inserter_stat = after.inserter_stats[util.id_key(checkpoint.inserter.unit_number)]
  local payout = inserter_stat and inserter_stat.lifetime_payout or 0
  local live_order = nil
  for _, row in ipairs(after.orders) do
    if row.box_id == checkpoint.box_id then
      live_order = row
      break
    end
  end

  add_result(
    "Scenario C: Insufficient-funds rejection with no item movement",
    box_count == 0 and (source_count + held_count) == 1 and payout == 0 and (live_order and live_order.total_traded == 0 or false),
    "Trade box count is 0, the original item remains on the source side, order total_traded stays 0, and inserter payout stays 0.",
    {
      "Create a burner-inserter feed into a trade box.",
      "Create an order for buyer account 21 with zero gold.",
      "Wait 240 ticks and verify the inserter cannot settle the delivery.",
    },
    {
      seller_before = checkpoint.seller_before,
      seller_after = seller_after,
      box_count = box_count,
      source_count = source_count,
      held_count = held_count,
      inserter_payout = payout,
      created_ok = checkpoint.created_ok,
      created_box_id = checkpoint.created_box_id,
      owner_bind_ok = checkpoint.owner_bind_ok,
      owner_bind_error = checkpoint.owner_bind_error,
      tracked_trade_boxes = after.tracked_trade_boxes,
      tracked_inserters = after.tracked_inserters,
      order_found = live_order ~= nil,
      order_status = live_order and live_order.status or "missing",
      order_total_traded = live_order and live_order.total_traded or 0,
    }
  )

  ensure_state().checkpoints["scenario_c"] = nil
end

local function setup_automated_overflow_case()
  clear_area({{36, -4}, {44, 4}})

  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_inserter_overflow_seller_id)] or 0
  remote_call("credit_player", 24, 25)

  local source = create_container("steel-chest", {36, 0})
  local box = create_trade_box({38, 0})
  local inserter, bind_result = create_burner_inserter({37, 0}, defines.direction.west, synthetic_inserter_overflow_seller_id)
  source.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 3})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 24, "iron-ore", 10)

  ensure_state().checkpoints["scenario_g"] = {
    seller_before = seller_before,
    buyer_id = 24,
    box = box,
    box_id = box_id,
    source = source,
    inserter = inserter,
    due_tick = game.tick + 240,
    created_ok = created.ok,
    owner_bind_ok = bind_result.ok,
    owner_bind_error = bind_result.error,
  }
end

local function check_automated_overflow_case()
  local checkpoint = ensure_state().checkpoints["scenario_g"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  local after = snapshot()
  local seller_after = after.balances[tostring(synthetic_inserter_overflow_seller_id)] or 0
  local buyer_after = after.balances[tostring(checkpoint.buyer_id)] or 0
  local box_count = checkpoint.box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local source_count = checkpoint.source.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local held_count = checkpoint.inserter.held_stack.valid_for_read and checkpoint.inserter.held_stack.count or 0
  local inserter_stat = after.inserter_stats[util.id_key(checkpoint.inserter.unit_number)]
  local payout = inserter_stat and inserter_stat.lifetime_payout or 0
  local live_order = nil
  for _, row in ipairs(after.orders) do
    if row.box_id == checkpoint.box_id then
      live_order = row
      break
    end
  end

  add_result(
    "Scenario G: Inserter overflow leaves the unaffordable remainder unsold",
    seller_after - checkpoint.seller_before == 20
      and buyer_after == 5
      and box_count == 2
      and (source_count + held_count) == 1
      and payout == 20
      and (live_order and live_order.total_traded == 20 and live_order.total_units_traded == 2 or false),
    "Seller earns 20 gold, buyer 24 ends at 5, the trade box keeps 2 iron ore, and 1 iron ore remains on the source side unsold.",
    {
      "Credit buyer account 24 with 25 gold.",
      "Feed 3 iron ore into a trade box through a burner inserter at 10 gold each.",
      "Let the automation settle only the affordable 2 ore.",
    },
    {
      seller_before = checkpoint.seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      box_count = box_count,
      source_count = source_count,
      held_count = held_count,
      inserter_payout = payout,
      created_ok = checkpoint.created_ok,
      owner_bind_ok = checkpoint.owner_bind_ok,
      owner_bind_error = checkpoint.owner_bind_error,
      order_found = live_order ~= nil,
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
    }
  )

  ensure_state().checkpoints["scenario_g"] = nil
end

local function run_contract_case()
  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_seller_id)] or 0
  remote_call("credit_player", 22, 60)
  local created = remote_call("create_contract", 22, "Deliver coal", "Supply one burner inserter worth of coal.", 25)
  remote_call("assign_contract", created.contract.id, synthetic_seller_id)
  remote_call("unassign_contract", created.contract.id, synthetic_seller_id)
  remote_call("assign_contract", created.contract.id, synthetic_seller_id)
  local paid = remote_call("pay_contract", created.contract.id, 22)
  local after = snapshot()
  local seller_after = after.balances[tostring(synthetic_seller_id)] or 0
  local creator_after = after.balances["22"] or 0

  add_result(
    "Scenario D: Contract assign, unassign, and payout flow",
    paid.ok and seller_after - seller_before == 25 and creator_after == 35,
    "Assignee receives 25 gold, creator account 22 drops to 35, and payout returns ok.",
    {
      "Create a contract owned by account 22 for 25 gold.",
      "Assign account 1, unassign it, assign again, and then pay it from account 22.",
    },
    {
      seller_before = seller_before,
      seller_after = seller_after,
      creator_after = creator_after,
    }
  )
end

local function run_ubi_scaling_case()
  local low_state = {}
  local high_state = {}
  ubi.record_ore_sample(low_state, 0, 0, {["iron-ore"] = 0})
  ubi.record_ore_sample(low_state, 60, 60, {["iron-ore"] = 60})
  ubi.record_ore_sample(high_state, 0, 0, {["iron-ore"] = 0})
  ubi.record_ore_sample(high_state, 60, 600, {["iron-ore"] = 600})

  local low_rate = ubi.get_recent_ore_per_minute(low_state).recent_raw_ore_per_minute
  local high_rate = ubi.get_recent_ore_per_minute(high_state).recent_raw_ore_per_minute
  local low_gold, low_ore_per_player, low_per_player_gold = ubi.compute_team_gold_per_second(constants.ubi, low_rate, 1)
  local high_gold, high_ore_per_player, high_per_player_gold = ubi.compute_team_gold_per_second(constants.ubi, high_rate, 10)

  add_result(
    "Scenario E: UBI scales off throughput per player",
    high_rate > low_rate and high_ore_per_player == low_ore_per_player and math.abs(high_per_player_gold - low_per_player_gold) < 0.000001,
    "The pure UBI engine keeps per-player gold_per_second steady when throughput and player count scale together.",
    {
      "Feed the pure UBI module a low-throughput rolling sample window for one player.",
      "Feed the same module a ten-times-higher throughput window for ten players.",
      "Compare the resulting ore-per-player and per-player gold_per_second values.",
    },
    {
      low_rate = low_rate,
      high_rate = high_rate,
      low_ore_per_player = low_ore_per_player,
      high_ore_per_player = high_ore_per_player,
      low_gold = low_gold,
      high_gold = high_gold,
      low_per_player_gold = low_per_player_gold,
      high_per_player_gold = high_per_player_gold,
    }
  )
end

local function contains_value(values, target)
  for _, value in ipairs(values) do
    if value == target then
      return true
    end
  end
  return false
end

local function run_script_destroy_cleanup_case()
  clear_area({{46, -4}, {54, 4}})

  local box = create_trade_box({50, 0})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 2, "iron-ore", 10)
  local before = snapshot()

  box.destroy({raise_destroy = true})

  local after = snapshot()
  local remaining_order = nil
  for _, row in ipairs(after.orders) do
    if row.box_id == box_id then
      remaining_order = row
      break
    end
  end

  add_result(
    "Scenario H: Script-raised destroy cleans up tracked trade boxes immediately",
    contains_value(before.tracked_trade_boxes, box_id)
      and not contains_value(after.tracked_trade_boxes, box_id)
      and remaining_order == nil,
    "Destroying a tracked trade box with raise_destroy removes it from runtime tracking and cancels its active order immediately.",
    {
      "Create a tracked trade box and attach an active order.",
      "Destroy the entity with raise_destroy enabled so script_raised_destroy fires.",
      "Verify the trade box disappears from runtime tracking and the order no longer appears in the active snapshot immediately.",
    },
    {
      created_ok = created.ok,
      before_tracked_trade_boxes = before.tracked_trade_boxes,
      after_tracked_trade_boxes = after.tracked_trade_boxes,
      remaining_order_status = remaining_order and remaining_order.status or "none",
    }
  )
end

local function run_team_wallet_cross_force_trade_case()
  clear_area({{56, -4}, {66, 4}})

  remote_call("test_set_player_force", 30, "team-a")
  remote_call("test_set_player_force", 31, "team-a")
  remote_call("test_set_player_force", 32, "team-b")

  local before = snapshot()
  local buyer_before = before.balances["30"] or 0
  local teammate_before = before.balances["31"] or 0
  local seller_before = before.balances["32"] or 0

  remote_call("credit_player", 30, 50)
  remote_call("credit_player", 31, 50)

  local box = create_trade_box({60, 0})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 30, "iron-ore", 10)
  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 5})
  remote_call("test_note_manual_insertion", box.unit_number, 32, "iron-ore", 5)
  remote_call("reconcile_now")

  local after = snapshot()
  local buyer_after = after.balances["30"] or 0
  local teammate_after = after.balances["31"] or 0
  local seller_after = after.balances["32"] or 0

  local live_order = nil
  for _, row in ipairs(after.orders) do
    if row.box_id == box_id then
      live_order = row
      break
    end
  end

  local buyer_delta = buyer_after - buyer_before
  local teammate_delta = teammate_after - teammate_before
  local seller_delta = seller_after - seller_before

  add_result(
    "Scenario J: Team wallet sharing and cross-team trade settlement",
    buyer_delta == 50
      and teammate_delta == 50
      and seller_delta == 50
      and (live_order and live_order.first_fill_notified == true or false),
    "Team A's two players both reflect the same post-trade wallet (delta +50), Team B seller gains 50, and first-fill notification flag is set on the order.",
    {
      "Track synthetic buyer players 30 and 31 as team-a, and synthetic supplier 32 as team-b.",
      "Credit both team-a players (which should hit one shared wallet) then create a 5 x iron-ore @ 10 order for player 30.",
      "Insert 5 iron ore as team-b supplier and reconcile immediately.",
    },
    {
      created_ok = created.ok,
      buyer_before = buyer_before,
      buyer_after = buyer_after,
      teammate_before = teammate_before,
      teammate_after = teammate_after,
      seller_before = seller_before,
      seller_after = seller_after,
      buyer_delta = buyer_delta,
      teammate_delta = teammate_delta,
      seller_delta = seller_delta,
      wallet_balances = after.wallet_balances,
      order_found = live_order ~= nil,
      first_fill_notified = live_order and live_order.first_fill_notified or false,
      order_total_traded = live_order and live_order.total_traded or 0,
    }
  )
end

local function run_player_force_individual_wallet_case()
  remote_call("test_set_player_force", 40, "player")
  remote_call("test_set_player_force", 41, "player")

  local before = snapshot()
  local first_before = before.balances["40"] or 0
  local second_before = before.balances["41"] or 0

  remote_call("credit_player", 40, 75)

  local after = snapshot()
  local first_after = after.balances["40"] or 0
  local second_after = after.balances["41"] or 0
  local first_delta = first_after - first_before
  local second_delta = second_after - second_before

  add_result(
    "Scenario L: Default force members share one wallet",
    first_delta == 75 and second_delta == 75,
    "Crediting either default-force member updates the shared balance for both members.",
    {
      "Track synthetic players 40 and 41 on the default player force.",
      "Credit player 40 with 75 gold.",
      "Verify both members see the shared balance increase by 75.",
    },
    {
      first_before = first_before,
      first_after = first_after,
      second_before = second_before,
      second_after = second_after,
      first_delta = first_delta,
      second_delta = second_delta,
      wallet_balances = after.wallet_balances,
    }
  )
end

local function setup_price_lock_and_approval_case()
  clear_area({{68, -4}, {78, 4}})

  remote_call("credit_player", 33, 100)
  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_seller_id)] or 0

  local source = create_container("steel-chest", {68, 0})
  local box = create_trade_box({70, 0})
  local inserter, bind_result = create_burner_inserter({69, 0}, defines.direction.west, synthetic_seller_id)
  source.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 2})
  local created = remote_call("create_order", box.unit_number, 33, "iron-ore", 10)

  ensure_state().checkpoints["scenario_k"] = {
    stage = "wait_hold",
    started_tick = game.tick,
    seller_before = seller_before,
    source = source,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
    owner_bind_ok = bind_result.ok,
    owner_bind_error = bind_result.error,
    first_price_update_ok = false,
    second_price_update_ok = false,
  }
end

local function finish_price_lock_and_approval_case(ok, details)
  add_result(
    "Scenario K: Inserter price lock and offer approval",
    ok,
    "The inserter keeps its locked pickup price and accepts later offers at or above its original minimum.",
    {
      "Create a burner inserter owned by seller 1.",
      "Create a 1 x iron-ore @ 10 order with two ore waiting, wait for the inserter to hold the first stack, then lower order price to 1 before drop.",
      "Verify that the second ore waits while the offer is below 10, then sells when the offer rises to 12.",
      "Lower the offer to 11 and verify that a third ore sells without approval.",
    },
    details
  )
  ensure_state().checkpoints["scenario_k"] = nil
  ensure_state().price_lock_case_done = true
end

local function check_price_lock_and_approval_case()
  local checkpoint = ensure_state().checkpoints["scenario_k"]
  if not checkpoint then
    return
  end

  if checkpoint.stage == "wait_hold" then
    if checkpoint.inserter.held_stack.valid_for_read and checkpoint.inserter.held_stack.name == "iron-ore" then
      checkpoint.hold_detected_tick = checkpoint.hold_detected_tick or game.tick
      if game.tick > checkpoint.hold_detected_tick then
        local updated = remote_call("update_order_price", checkpoint.box.unit_number, 1)
        checkpoint.first_price_update_ok = updated and updated.ok == true
        checkpoint.stage = "wait_first_settlement"
        checkpoint.first_due_tick = game.tick + 240
      end
      return
    end

    if game.tick > checkpoint.started_tick + 240 then
      finish_price_lock_and_approval_case(false, {
        reason = "inserter_never_held_stack",
        created_ok = checkpoint.created_ok,
        owner_bind_ok = checkpoint.owner_bind_ok,
        owner_bind_error = checkpoint.owner_bind_error,
      })
    end
    return
  end

  if checkpoint.stage == "wait_first_settlement" then
    local after = snapshot()
    local seller_after = after.balances[tostring(synthetic_seller_id)] or 0
    local live_order = find_order_row(after.orders, checkpoint.box_id)
    if live_order and live_order.total_units_traded >= 1 then
      checkpoint.seller_after_first = seller_after
      checkpoint.stage = "wait_price_approval"
      checkpoint.second_due_tick = game.tick + 60
      return
    end

    if checkpoint.first_due_tick and game.tick > checkpoint.first_due_tick then
      finish_price_lock_and_approval_case(false, {
        reason = "first_delivery_did_not_settle",
        created_ok = checkpoint.created_ok,
        first_price_update_ok = checkpoint.first_price_update_ok,
        first_due_tick = checkpoint.first_due_tick,
      })
    end
    return
  end

  if checkpoint.stage == "wait_price_approval" and checkpoint.second_due_tick and game.tick >= checkpoint.second_due_tick then
    local order = find_order_row(snapshot().orders, checkpoint.box_id)
    checkpoint.lower_offer_blocked = checkpoint.inserter.disabled_by_script and order and order.total_units_traded == 1
    checkpoint.second_price_update_ok = remote_call("update_order_price", checkpoint.box.unit_number, 12).ok
    checkpoint.stage = "wait_higher_offer"
    checkpoint.second_due_tick = game.tick + 120
    return
  end

  if checkpoint.stage == "wait_higher_offer" then
    local order = find_order_row(snapshot().orders, checkpoint.box_id)
    if order and order.total_units_traded == 2 then
      checkpoint.higher_offer_paid = order.total_traded == 22
      checkpoint.third_price_update_ok = remote_call("update_order_price", checkpoint.box.unit_number, 11).ok
      checkpoint.source.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 1})
      checkpoint.stage = "wait_above_minimum"
      checkpoint.second_due_tick = game.tick + 120
    elseif game.tick >= checkpoint.second_due_tick then
      finish_price_lock_and_approval_case(false, {reason = "higher_offer_did_not_settle"})
    end
    return
  end

  if checkpoint.stage == "wait_above_minimum" then
    local after = snapshot()
    local live_order = find_order_row(after.orders, checkpoint.box_id)
    if (not live_order or live_order.total_units_traded < 3) and game.tick < checkpoint.second_due_tick then return end
    local seller_after = after.balances[tostring(synthetic_seller_id)] or 0
    local buyer_after = after.balances["33"] or 0
    local box_count = checkpoint.box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
    local source_count = checkpoint.source.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
    local held_count = checkpoint.inserter.held_stack.valid_for_read and checkpoint.inserter.held_stack.count or 0
    local first_delta = (checkpoint.seller_after_first or checkpoint.seller_before) - checkpoint.seller_before
    local final_delta = seller_after - checkpoint.seller_before
    local ok =
      checkpoint.created_ok
      and checkpoint.owner_bind_ok
      and checkpoint.first_price_update_ok
      and checkpoint.second_price_update_ok
      and checkpoint.third_price_update_ok
      and checkpoint.lower_offer_blocked
      and checkpoint.higher_offer_paid
      and first_delta == 10
      and final_delta == 33
      and buyer_after == 67
      and box_count == 3
      and source_count == 0 and held_count == 0
      and (live_order and live_order.total_traded == 33 and live_order.total_units_traded == 3 or false)

    finish_price_lock_and_approval_case(ok, {
      created_ok = checkpoint.created_ok,
      owner_bind_ok = checkpoint.owner_bind_ok,
      owner_bind_error = checkpoint.owner_bind_error,
      first_price_update_ok = checkpoint.first_price_update_ok,
      second_price_update_ok = checkpoint.second_price_update_ok,
      third_price_update_ok = checkpoint.third_price_update_ok,
      lower_offer_blocked = checkpoint.lower_offer_blocked,
      higher_offer_paid = checkpoint.higher_offer_paid,
      seller_before = checkpoint.seller_before,
      seller_after_first = checkpoint.seller_after_first,
      seller_after = seller_after,
      buyer_after = buyer_after,
      box_count = box_count,
      source_count = source_count,
      held_count = held_count,
      order_found = live_order ~= nil,
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
      tracked_inserters = after.tracked_inserters,
    })
  end
end

local function reconcile_stats()
  return remote_call("reconcile_stats")
end

local function reset_reconcile_stats(clear_queue)
  return remote_call("test_reset_reconcile_stats", clear_queue == true)
end

local function processed_count_for_box(stats, box_id)
  local by_box = stats and stats.stats and stats.stats.processed_by_box_id or {}
  return by_box[box_id] or 0
end

local function setup_event_idle_boxes_case()
  clear_area({{88, -4}, {100, 4}})
  create_trade_box({90, 0})
  create_trade_box({92, 0})
  create_trade_box({94, 0})
  reset_reconcile_stats(true)
  ensure_state().checkpoints["event_idle"] = {
    due_tick = game.tick + 5,
  }
end

local function check_event_idle_boxes_case()
  local checkpoint = ensure_state().checkpoints["event_idle"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  local stats = reconcile_stats()
  add_result(
    "Event queue: idle trade boxes stay untouched",
    stats.stats.processed_total == 0 and stats.queue_size == 0,
    "Trade boxes with no order and no dirty event should not be reconciled by a global per-tick sweep.",
    {
      "Create three tracked trade boxes without orders.",
      "Clear the test queue and reconciliation counters.",
      "Wait several ticks and confirm no box reconciliation ran.",
    },
    {
      processed_total = stats.stats.processed_total,
      queue_size = stats.queue_size,
      last_processed_count = stats.stats.last_processed_count,
    }
  )
  ensure_state().checkpoints["event_idle"] = nil
  ensure_state().event_idle_done = true
end

local function setup_event_order_queue_case()
  clear_area({{102, -4}, {116, 4}})
  local first = create_trade_box({104, 0})
  local target = create_trade_box({108, 0})
  local third = create_trade_box({112, 0})
  reset_reconcile_stats(true)
  local created = remote_call("create_order", target.unit_number, 42, "iron-ore", 7)
  ensure_state().checkpoints["event_order_queue"] = {
    due_tick = game.tick + 5,
    created_ok = created.ok,
    first_box_id = util.id_key(first.unit_number),
    target_box_id = util.id_key(target.unit_number),
    third_box_id = util.id_key(third.unit_number),
  }
end

local function check_event_order_queue_case()
  local checkpoint = ensure_state().checkpoints["event_order_queue"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  local stats = reconcile_stats()
  local target_count = processed_count_for_box(stats, checkpoint.target_box_id)
  local first_count = processed_count_for_box(stats, checkpoint.first_box_id)
  local third_count = processed_count_for_box(stats, checkpoint.third_box_id)
  add_result(
    "Event queue: creating an order dirties only that box",
    checkpoint.created_ok and target_count == 1 and first_count == 0 and third_count == 0 and stats.queue_size == 0,
    "Creating a buy order should reconcile the target trade box once without scanning unrelated boxes.",
    {
      "Create three tracked trade boxes.",
      "Clear the dirty queue and counters.",
      "Create an order on the middle box and verify only that box is processed.",
    },
    {
      created_ok = checkpoint.created_ok,
      target_count = target_count,
      first_count = first_count,
      third_count = third_count,
      queue_size = stats.queue_size,
      processed_total = stats.stats.processed_total,
    }
  )
  ensure_state().checkpoints["event_order_queue"] = nil
  ensure_state().event_order_queue_done = true
end

local function setup_event_active_watch_pause_case()
  clear_area({{118, -4}, {128, 4}})
  remote_call("credit_player", 43, 100)
  local source = create_container("steel-chest", {120, 0})
  local box = create_trade_box({122, 0})
  local inserter = create_burner_inserter({121, 0}, defines.direction.west, synthetic_seller_id)
  local created = remote_call("create_order", box.unit_number, 43, "iron-ore", 10)
  reset_reconcile_stats(false)
  ensure_state().checkpoints["event_watch_pause"] = {
    stage = "watching",
    due_tick = game.tick + 8,
    source = source,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
  }
end

local function check_event_active_watch_pause_case()
  local checkpoint = ensure_state().checkpoints["event_watch_pause"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  if checkpoint.stage == "watching" then
    local stats = reconcile_stats()
    checkpoint.watch_count = processed_count_for_box(stats, checkpoint.box_id)
    checkpoint.watch_queue_size = stats.queue_size
    local paused = remote_call("update_order_status", checkpoint.box.unit_number, "paused")
    checkpoint.paused_ok = paused.ok
    checkpoint.stage = "paused"
    checkpoint.due_tick = game.tick + 5
    reset_reconcile_stats(false)
    return
  end

  local stats = reconcile_stats()
  local paused_count = processed_count_for_box(stats, checkpoint.box_id)
  add_result(
    "Event queue: active inserter watches stop when an order pauses",
    checkpoint.created_ok
      and checkpoint.paused_ok
      and checkpoint.watch_count >= 3
      and paused_count <= 1
      and stats.queue_size == 0,
    "A box with nearby automation may be watched while active, but pausing the order should stop the repeating reconciliation.",
    {
      "Create an active order with a nearby inserter but no items to move.",
      "Confirm the box is watched for several ticks.",
      "Pause the order and verify the watch does not keep re-queuing.",
    },
    {
      created_ok = checkpoint.created_ok,
      paused_ok = checkpoint.paused_ok,
      watch_count = checkpoint.watch_count,
      paused_count = paused_count,
      queue_size = stats.queue_size,
      watch_queue_size = checkpoint.watch_queue_size,
      inserter_active = checkpoint.inserter.active,
      source_count = checkpoint.source.get_inventory(defines.inventory.chest).get_item_count("iron-ore"),
    }
  )
  ensure_state().checkpoints["event_watch_pause"] = nil
  ensure_state().event_watch_pause_done = true
end

local function setup_event_credit_budget_case()
  clear_area({{130, -4}, {140, 4}})
  local box = create_trade_box({134, 0})
  local inserter = create_burner_inserter({133, 0}, defines.direction.west, synthetic_seller_id)
  local created = remote_call("create_order", box.unit_number, 44, "iron-ore", 10)
  reset_reconcile_stats(false)
  ensure_state().checkpoints["event_credit_budget"] = {
    stage = "wait_disabled",
    due_tick = game.tick + 8,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
  }
end

local function check_event_credit_budget_case()
  local checkpoint = ensure_state().checkpoints["event_credit_budget"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  if checkpoint.stage == "wait_disabled" then
    checkpoint.disabled_before_credit = checkpoint.inserter.disabled_by_script
    reset_reconcile_stats(false)
    remote_call("credit_player", 44, 50)
    checkpoint.stage = "wait_enabled"
    checkpoint.due_tick = game.tick + 5
    return
  end

  local stats = reconcile_stats()
  local processed_after_credit = processed_count_for_box(stats, checkpoint.box_id)
  add_result(
    "Event queue: wallet credit wakes order budgets",
    checkpoint.created_ok
      and checkpoint.disabled_before_credit == true
      and checkpoint.inserter.disabled_by_script == false
      and processed_after_credit >= 1,
    "Crediting a buyer wallet should dirty that buyer's active orders so nearby inserters are re-budgeted without a global scan.",
    {
      "Create an order with no buyer funds and a nearby inserter.",
      "Verify the inserter is script-disabled by the budget pass.",
      "Credit the buyer and confirm the target box is reconciled and the inserter re-enables.",
    },
    {
      created_ok = checkpoint.created_ok,
      disabled_before_credit = checkpoint.disabled_before_credit,
      disabled_after_credit = checkpoint.inserter.disabled_by_script,
      processed_after_credit = processed_after_credit,
      queue_size = stats.queue_size,
    }
  )
  ensure_state().checkpoints["event_credit_budget"] = nil
  remote_call("update_order_status", checkpoint.box.unit_number, "paused")
  ensure_state().event_credit_budget_done = true
end

local function setup_event_cancel_releases_budget_case()
  clear_area({{152, -4}, {162, 4}})
  local box = create_trade_box({156, 0})
  local inserter = create_burner_inserter({155, 0}, defines.direction.west, synthetic_seller_id)
  local created = remote_call("create_order", box.unit_number, 46, "iron-ore", 10)
  ensure_state().checkpoints["event_cancel_release"] = {
    stage = "wait_disabled",
    due_tick = game.tick + 8,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
  }
end

local function check_event_cancel_releases_budget_case()
  local checkpoint = ensure_state().checkpoints["event_cancel_release"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  if checkpoint.stage == "wait_disabled" then
    checkpoint.disabled_before_cancel = checkpoint.inserter.disabled_by_script
    checkpoint.stack_override_before_cancel = checkpoint.inserter.inserter_stack_size_override
    local cancelled = remote_call("update_order_status", checkpoint.box.unit_number, "cancelled")
    checkpoint.cancelled_ok = cancelled.ok
    checkpoint.stage = "wait_released"
    checkpoint.due_tick = game.tick + 5
    return
  end

  add_result(
    "Event queue: cancelling an order releases inserter budget",
    checkpoint.created_ok
      and checkpoint.cancelled_ok
      and checkpoint.disabled_before_cancel == true
      and checkpoint.inserter.disabled_by_script == false
      and checkpoint.inserter.inserter_stack_size_override == 0,
    "Cancelling an unfunded order should queue the box once more so nearby inserters are returned to normal control.",
    {
      "Create an unfunded order with a nearby inserter.",
      "Wait for the budget pass to disable the inserter.",
      "Cancel the order and verify the queued no-order pass releases the inserter.",
    },
    {
      created_ok = checkpoint.created_ok,
      cancelled_ok = checkpoint.cancelled_ok,
      disabled_before_cancel = checkpoint.disabled_before_cancel,
      stack_override_before_cancel = checkpoint.stack_override_before_cancel,
      disabled_after_cancel = checkpoint.inserter.disabled_by_script,
      stack_override_after_cancel = checkpoint.inserter.inserter_stack_size_override,
    }
  )
  ensure_state().checkpoints["event_cancel_release"] = nil
  ensure_state().event_cancel_release_done = true
end

local function setup_event_destroy_releases_budget_case()
  clear_area({{164, -4}, {174, 4}})
  local box = create_trade_box({168, 0})
  local inserter = create_burner_inserter({167, 0}, defines.direction.west, synthetic_seller_id)
  local created = remote_call("create_order", box.unit_number, 47, "iron-ore", 10)
  local silent_box = create_trade_box({172, 0})
  local silent_arm = create_burner_inserter({171, 0}, defines.direction.west, synthetic_seller_id)
  silent_arm.inserter_stack_size_override = 1
  local silent_order = remote_call("create_order", silent_box.unit_number, 47, "iron-ore", 10)
  local paused = remote_call("update_order_status", silent_box.unit_number, "paused")
  local removed_arm = create_burner_inserter({172, 2}, defines.direction.north)
  ensure_state().checkpoints["event_destroy_release"] = {
    stage = "wait_disabled",
    due_tick = game.tick + 8,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
    silent_box = silent_box,
    silent_box_id = util.id_key(silent_box.unit_number),
    silent_arm = silent_arm,
    silent_order_ok = silent_order.ok and paused.ok,
    removed_arm = removed_arm,
    removed_arm_id = util.id_key(removed_arm.unit_number),
  }
end

local function check_event_destroy_releases_budget_case()
  local checkpoint = ensure_state().checkpoints["event_destroy_release"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  if checkpoint.stage == "wait_disabled" then
    checkpoint.disabled_before_destroy = checkpoint.inserter.disabled_by_script
    checkpoint.stack_override_before_destroy = checkpoint.inserter.inserter_stack_size_override
    checkpoint.box.destroy({raise_destroy = true})
    checkpoint.silent_arm_disabled = checkpoint.silent_arm.disabled_by_script
    checkpoint.silent_box.destroy()
    checkpoint.removed_arm.destroy()
    checkpoint.stage = "wait_released"
    checkpoint.due_tick = game.tick + 2
    return
  end

  local disabled_after_destroy = "invalid"
  local stack_override_after_destroy = "invalid"
  if checkpoint.inserter.valid then
    disabled_after_destroy = checkpoint.inserter.disabled_by_script
    stack_override_after_destroy = checkpoint.inserter.inserter_stack_size_override
  end

  add_result(
    "Event queue: destroying a trade box releases inserter budget",
    checkpoint.created_ok
      and checkpoint.disabled_before_destroy == true
      and checkpoint.inserter.valid
      and checkpoint.inserter.disabled_by_script == false
      and checkpoint.inserter.inserter_stack_size_override == 0,
    "Removing a trade box should immediately release any script-disabled nearby inserters before the box record disappears.",
    {
      "Create an unfunded order with a nearby inserter.",
      "Wait for the budget pass to disable the inserter.",
      "Destroy the trade box with raise_destroy and verify the inserter is released.",
    },
    {
      created_ok = checkpoint.created_ok,
      disabled_before_destroy = checkpoint.disabled_before_destroy,
      stack_override_before_destroy = checkpoint.stack_override_before_destroy,
      inserter_valid = checkpoint.inserter.valid,
      disabled_after_destroy = disabled_after_destroy,
      stack_override_after_destroy = stack_override_after_destroy,
    }
  )
  local after = snapshot()
  local stale_inserter = false
  for _, record in ipairs(after.tracked_inserters) do
    if record.inserter_id == checkpoint.removed_arm_id then
      stale_inserter = true
    end
  end
  local stale_box = contains_value(after.tracked_trade_boxes, checkpoint.silent_box_id)
  local stale_order = find_order_row(after.orders, checkpoint.silent_box_id) ~= nil
  add_result(
    "Entity lifecycle: silent destruction cleans up trade records",
    checkpoint.silent_order_ok and checkpoint.silent_arm_disabled
      and not stale_box and not stale_order and not stale_inserter
      and not checkpoint.silent_arm.disabled_by_script
      and checkpoint.silent_arm.inserter_stack_size_override == 1,
    "Silent destruction removes tracked entities and cancels the paused order while restoring the surviving inserter.",
    {"Destroy a box with a paused order and a separate inserter without raising a script event."},
    {stale_box = stale_box, stale_inserter = stale_inserter, stale_order = stale_order}
  )
  ensure_state().checkpoints["event_destroy_release"] = nil
  ensure_state().event_queue_cases_done = true
end

local function run_event_manual_dirty_settlement_case()
  clear_area({{142, -4}, {150, 4}})
  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_seller_id)] or 0
  remote_call("credit_player", 45, 50)
  local box = create_trade_box({146, 0})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 45, "iron-ore", 5)
  reset_reconcile_stats(true)

  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 2})
  local manual_note = remote_call("test_note_manual_insertion", box.unit_number, synthetic_seller_id, "iron-ore", 2)
  ensure_state().checkpoints["event_manual_dirty"] = {
    due_tick = game.tick + 5,
    seller_before = seller_before,
    box = box,
    box_id = box_id,
    created_ok = created.ok,
    manual_note_ok = manual_note.ok,
    manual_note_error = manual_note.error,
  }
end

local function check_event_manual_dirty_settlement_case()
  local checkpoint = ensure_state().checkpoints["event_manual_dirty"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  local after = snapshot()
  local stats = reconcile_stats()
  local seller_after = after.balances[tostring(synthetic_seller_id)] or 0
  local buyer_after = after.balances["45"] or 0
  local live_order = find_order_row(after.orders, checkpoint.box_id)
  local processed = processed_count_for_box(stats, checkpoint.box_id)
  add_result(
    "Event queue: manual insertion settles without reconcile_now",
    checkpoint.created_ok
      and checkpoint.manual_note_ok
      and processed >= 1
      and seller_after - checkpoint.seller_before == 10
      and buyer_after == 40
      and (live_order and live_order.total_traded == 10 and live_order.total_units_traded == 2 or false),
    "A manual insert should dirty its box and settle on the queued reconciliation path without explicitly reconciling all boxes.",
    {
      "Create a funded order.",
      "Insert two items and record the manual-insertion hint.",
      "Wait for the dirty queue to process and verify settlement.",
    },
    {
      created_ok = checkpoint.created_ok,
      manual_note_ok = checkpoint.manual_note_ok,
      manual_note_error = checkpoint.manual_note_error,
      processed = processed,
      seller_after = seller_after,
      buyer_after = buyer_after,
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
    }
  )
  ensure_state().checkpoints["event_manual_dirty"] = nil
  ensure_state().event_manual_dirty_done = true
end

local function run_fast_transfer_withdrawal_redeposit_case()
  clear_area({{176, -4}, {184, 4}})

  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_seller_id)] or 0
  remote_call("credit_player", 48, 100)

  local box = create_trade_box({180, 0})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 48, "iron-ore", 10)

  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 2})
  local first_transfer = remote_call("test_handle_fast_transfer", box.unit_number, synthetic_seller_id, true)

  box.get_inventory(defines.inventory.chest).remove({name = "iron-ore", count = 1})
  local withdrawal = remote_call("test_handle_fast_transfer", box.unit_number, synthetic_seller_id, false)

  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 1})
  local second_transfer = remote_call("test_handle_fast_transfer", box.unit_number, synthetic_seller_id, true)

  local after = snapshot()
  local seller_after = after.balances[tostring(synthetic_seller_id)] or 0
  local buyer_after = after.balances["48"] or 0
  local box_count = box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local live_order = find_order_row(after.orders, box_id)

  add_result(
    "Event path: fast-transfer withdrawal refreshes tracked counts for the next deposit",
    created.ok
      and first_transfer.ok
      and withdrawal.ok
      and second_transfer.ok
      and seller_after - seller_before == 30
      and buyer_after == 70
      and box_count == 2
      and (live_order and live_order.total_traded == 30 and live_order.total_units_traded == 3 or false),
    "Removing items through the entity-to-player fast-transfer path should refresh tracked counts so the next manual deposit still settles correctly.",
    {
      "Create a funded order and sell 2 items through the fast-transfer handler path.",
      "Remove 1 item through the entity-to-player fast-transfer path.",
      "Deposit 1 more item and verify the new sale is still counted.",
    },
    {
      created_ok = created.ok,
      first_transfer_ok = first_transfer.ok,
      withdrawal_ok = withdrawal.ok,
      second_transfer_ok = second_transfer.ok,
      seller_before = seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      box_count = box_count,
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
    }
  )
end

local function run_drop_into_entity_event_case()
  clear_area({{186, -4}, {194, 4}})

  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_seller_id)] or 0
  remote_call("credit_player", 49, 14)

  local box = create_trade_box({190, 0})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 49, "iron-ore", 7)

  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 1})
  local dropped = remote_call("test_handle_drop_into_entity", box.unit_number, synthetic_seller_id)

  local after = snapshot()
  local seller_after = after.balances[tostring(synthetic_seller_id)] or 0
  local buyer_after = after.balances["49"] or 0
  local box_count = box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local live_order = find_order_row(after.orders, box_id)

  add_result(
    "Event path: dropped-item-into-entity settles immediately",
    created.ok
      and dropped.ok
      and seller_after - seller_before == 7
      and buyer_after == 7
      and box_count == 1
      and (live_order and live_order.total_traded == 7 and live_order.total_units_traded == 1 or false),
    "Dropping an item directly into a trade box should settle through the drop-into-entity handler without a global reconcile.",
    {
      "Create a funded order for 1 iron ore at 7 gold.",
      "Insert the item into the trade box and invoke the drop-into-entity event path.",
      "Verify the seller is paid and the order records one sold unit.",
    },
    {
      created_ok = created.ok,
      dropped_ok = dropped.ok,
      seller_before = seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      box_count = box_count,
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
    }
  )
end

local function run_paused_order_fast_transfer_case()
  clear_area({{196, -4}, {204, 4}})

  local player = game.get_player(1)
  local player_inventory = player and player.get_main_inventory()
  local seller_id = player_inventory and player.index or synthetic_seller_id
  local player_items_before = player_inventory and player_inventory.get_item_count("iron-ore") or 0
  local before = snapshot()
  local seller_before = before.balances[tostring(seller_id)] or 0
  remote_call("credit_player", 50, 40)

  local box = create_trade_box({200, 0})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 50, "iron-ore", 10)
  local paused = remote_call("update_order_status", box.unit_number, "paused")

  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 1})
  local transferred = remote_call("test_handle_fast_transfer", box.unit_number, seller_id, true)

  local after = snapshot()
  local seller_after = after.balances[tostring(seller_id)] or 0
  local buyer_after = after.balances["50"] or 0
  local box_count = box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local live_order = find_order_row(after.orders, box_id)
  local spill_count = count_ground_items({{199, -1}, {201, 1}}, "iron-ore")
  local returned_to_player = player_inventory and player_inventory.get_item_count("iron-ore") - player_items_before or 0

  add_result(
    "Event path: paused orders reject fast-transfer sales without payout",
    created.ok
      and paused.ok
      and transferred.ok
      and seller_after == seller_before
      and buyer_after == 40
      and box_count == 0
      and spill_count + returned_to_player == 1
      and (live_order and live_order.status == "paused" and live_order.total_traded == 0 or false),
    "A paused order should not pay out a fast-transfer delivery and should leave the order totals unchanged.",
    {
      "Create a funded order and then pause it.",
      "Fast-transfer 1 matching item into the box.",
      "Verify no payout occurs and the paused order records no trade.",
    },
    {
      created_ok = created.ok,
      paused_ok = paused.ok,
      transferred_ok = transferred.ok,
      seller_before = seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      box_count = box_count,
      spill_count = spill_count,
      returned_to_player = returned_to_player,
      order_status = live_order and live_order.status or "missing",
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
    }
  )
end

local function setup_event_price_update_budget_case()
  clear_area({{206, -4}, {216, 4}})
  remote_call("credit_player", 51, 5)
  local box = create_trade_box({210, 0})
  local inserter = create_burner_inserter({209, 0}, defines.direction.west, synthetic_seller_id)
  local created = remote_call("create_order", box.unit_number, 51, "iron-ore", 10)
  reset_reconcile_stats(false)
  ensure_state().checkpoints["event_price_budget"] = {
    stage = "wait_disabled",
    due_tick = game.tick + 8,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
  }
end

local function check_event_price_update_budget_case()
  local checkpoint = ensure_state().checkpoints["event_price_budget"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  if checkpoint.stage == "wait_disabled" then
    checkpoint.disabled_before_update = checkpoint.inserter.disabled_by_script
    checkpoint.stack_before_update = checkpoint.inserter.inserter_stack_size_override
    reset_reconcile_stats(false)
    local updated = remote_call("update_order_price", checkpoint.box.unit_number, 5)
    checkpoint.updated_ok = updated.ok
    checkpoint.stage = "wait_for_approval"
    checkpoint.due_tick = game.tick + 5
    return
  end

  if checkpoint.stage == "wait_for_approval" then
    checkpoint.disabled_until_approved = checkpoint.inserter.disabled_by_script
    checkpoint.approval = remote_call("test_accept_remote_inserter_price", 1, checkpoint.inserter.unit_number)
    checkpoint.stage = "wait_enabled"
    checkpoint.due_tick = game.tick + 5
    return
  end

  local stats = reconcile_stats()
  local processed = processed_count_for_box(stats, checkpoint.box_id)
  add_result(
    "Remote inserter approval wakes the inserter budget",
    checkpoint.created_ok
      and checkpoint.updated_ok
      and checkpoint.disabled_before_update == true
      and checkpoint.stack_before_update == 0
      and checkpoint.disabled_until_approved
      and checkpoint.approval.ok
      and checkpoint.approval.accepted_unit_price == 5
      and checkpoint.inserter.disabled_by_script == false
      and checkpoint.inserter.inserter_stack_size_override == 1
      and processed >= 1,
    "The inserter waits for approval even after the price becomes affordable, then resumes after the player approves it from remote view.",
    {
      "Create an order that is initially unaffordable for the buyer.",
      "Wait for the budget pass to disable the nearby inserter.",
      "Lower the price and verify it stays paused until the new price is accepted from remote view.",
    },
    {
      created_ok = checkpoint.created_ok,
      updated_ok = checkpoint.updated_ok,
      disabled_before_update = checkpoint.disabled_before_update,
      stack_before_update = checkpoint.stack_before_update,
      disabled_until_approved = checkpoint.disabled_until_approved,
      approval = checkpoint.approval,
      disabled_after_update = checkpoint.inserter.disabled_by_script,
      stack_after_update = checkpoint.inserter.inserter_stack_size_override,
      processed = processed,
      queue_size = stats.queue_size,
    }
  )
  ensure_state().checkpoints["event_price_budget"] = nil
  ensure_state().event_price_budget_done = true
end

local function setup_event_rotate_reconfigure_case()
  clear_area({{218, -4}, {228, 4}})
  local box = create_trade_box({222, 0})
  local inserter = create_burner_inserter({221, 0}, defines.direction.west, synthetic_seller_id)
  inserter.inserter_stack_size_override = 1
  local unrelated = create_burner_inserter({225, 2}, defines.direction.north)
  unrelated.inserter_stack_size_override = 1
  unrelated.disabled_by_script = true
  local rotated = remote_call("test_reconfigure_inserter", unrelated.unit_number, defines.direction.east)
  add_result(
    "Event path: rotating an unrelated inserter preserves its settings",
    rotated.ok and unrelated.inserter_stack_size_override == 1 and unrelated.disabled_by_script,
    "Rotating an inserter outside the trading system preserves its manual override and script-disabled state.",
    {"Rotate an inserter with a stack override and script-disabled flag outside the trading system."},
    {stack_override = unrelated.inserter_stack_size_override, disabled = unrelated.disabled_by_script}
  )
  local created = remote_call("create_order", box.unit_number, 52, "iron-ore", 10)
  ensure_state().checkpoints["event_rotate_reconfigure"] = {
    stage = "wait_disabled",
    due_tick = game.tick + 8,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
  }
end

local function check_event_rotate_reconfigure_case()
  local checkpoint = ensure_state().checkpoints["event_rotate_reconfigure"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  if checkpoint.stage == "wait_disabled" then
    checkpoint.disabled_before_rotate = checkpoint.inserter.disabled_by_script
    checkpoint.stack_before_rotate = checkpoint.inserter.inserter_stack_size_override
    local rotated_away = remote_call("test_reconfigure_inserter", checkpoint.inserter.unit_number, defines.direction.north)
    checkpoint.rotated_away_ok = rotated_away.ok
    checkpoint.stage = "wait_released"
    checkpoint.due_tick = game.tick + 5
    return
  end

  if checkpoint.stage == "wait_released" then
    checkpoint.disabled_after_rotate_away = checkpoint.inserter.disabled_by_script
    checkpoint.stack_after_rotate_away = checkpoint.inserter.inserter_stack_size_override
    local rotated_back = remote_call("test_reconfigure_inserter", checkpoint.inserter.unit_number, defines.direction.west)
    checkpoint.rotated_back_ok = rotated_back.ok
    checkpoint.stage = "wait_disabled_again"
    checkpoint.due_tick = game.tick + 5
    return
  end

  add_result(
    "Event path: rotating an inserter away releases stale budget and rotating back reapplies it",
    checkpoint.created_ok
      and checkpoint.rotated_away_ok
      and checkpoint.rotated_back_ok
      and checkpoint.disabled_before_rotate == true
      and checkpoint.stack_before_rotate == 0
      and checkpoint.disabled_after_rotate_away == false
      and checkpoint.stack_after_rotate_away == 1
      and checkpoint.inserter.disabled_by_script == true
      and checkpoint.inserter.inserter_stack_size_override == 0,
    "Changing inserter orientation should clear stale script-disabled state on the old target and reapply budget state when rotated back toward the box.",
    {
      "Create an unfunded order with a nearby inserter so the budget pass disables it.",
      "Rotate the inserter away from the trade box and verify it is released.",
      "Rotate it back toward the same unfunded box and verify the budget pass disables it again.",
    },
    {
      created_ok = checkpoint.created_ok,
      rotated_away_ok = checkpoint.rotated_away_ok,
      rotated_back_ok = checkpoint.rotated_back_ok,
      disabled_before_rotate = checkpoint.disabled_before_rotate,
      stack_before_rotate = checkpoint.stack_before_rotate,
      disabled_after_rotate_away = checkpoint.disabled_after_rotate_away,
      stack_after_rotate_away = checkpoint.stack_after_rotate_away,
      disabled_after_rotate_back = checkpoint.inserter.disabled_by_script,
      stack_after_rotate_back = checkpoint.inserter.inserter_stack_size_override,
    }
  )
  ensure_state().checkpoints["event_rotate_reconfigure"] = nil
  ensure_state().event_rotate_reconfigure_done = true
end

local function setup_bulk_full_stack_case()
  clear_area({{230, -4}, {242, 4}})
  remote_call("credit_player", 53, 100)
  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_bulk_full_seller_id)] or 0

  local source = create_container("steel-chest", {230, 0})
  local box = create_trade_box({232, 0})
  local inserter, bind_result = create_powered_bulk_inserter({231, 0}, defines.direction.west, synthetic_bulk_full_seller_id)
  source.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 5})
  local created = remote_call("create_order", box.unit_number, 53, "iron-ore", 10)

  ensure_state().checkpoints["scenario_r"] = {
    stage = "wait_hold",
    started_tick = game.tick,
    seller_before = seller_before,
    buyer_id = 53,
    source = source,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
    owner_bind_ok = bind_result.ok,
  }
end

local function finish_bulk_full_stack_case(ok, details)
  add_result(
    "Scenario R: Bulk inserter moves a multi-item stack when the buyer can afford it",
    ok,
    "A powered bulk inserter should pick up more than one matching item at once and settle the full delivery when the buyer can afford the stack.",
    {
      "Create a powered bulk inserter feeding a trade box from a source chest.",
      "Give the player force bulk inserter capacity bonus, fund the buyer for the full delivery, and place 5 matching items in the source chest.",
      "Verify the held stack count exceeds 1 before settlement and the full 5 items are traded.",
    },
    details
  )
  ensure_state().checkpoints["scenario_r"] = nil
  ensure_state().bulk_full_stack_done = true
end

local function check_bulk_full_stack_case()
  local checkpoint = ensure_state().checkpoints["scenario_r"]
  if not checkpoint then
    return
  end

  if checkpoint.stage == "wait_hold" then
    if checkpoint.inserter.held_stack.valid_for_read and checkpoint.inserter.held_stack.name == "iron-ore" then
      checkpoint.observed_held_count = checkpoint.inserter.held_stack.count
      checkpoint.stage = "wait_settlement"
      checkpoint.due_tick = game.tick + 120
      return
    end

    if game.tick > checkpoint.started_tick + 240 then
      finish_bulk_full_stack_case(false, {
        reason = "bulk_inserter_never_held_stack",
        created_ok = checkpoint.created_ok,
        owner_bind_ok = checkpoint.owner_bind_ok,
      })
    end
    return
  end

  if game.tick < checkpoint.due_tick then
    return
  end

  local after = snapshot()
  local seller_after = after.balances[tostring(synthetic_bulk_full_seller_id)] or 0
  local buyer_after = after.balances[tostring(checkpoint.buyer_id)] or 0
  local source_count = checkpoint.source.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local box_count = checkpoint.box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local live_order = find_order_row(after.orders, checkpoint.box_id)
  finish_bulk_full_stack_case(
    checkpoint.created_ok
      and checkpoint.owner_bind_ok
      and (checkpoint.observed_held_count or 0) > 1
      and seller_after - checkpoint.seller_before == 50
      and buyer_after == 50
      and source_count == 0
      and box_count == 5
      and (live_order and live_order.total_units_traded == 5 and live_order.total_traded == 50 or false),
    {
      created_ok = checkpoint.created_ok,
      owner_bind_ok = checkpoint.owner_bind_ok,
      observed_held_count = checkpoint.observed_held_count or 0,
      seller_before = checkpoint.seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      source_count = source_count,
      box_count = box_count,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
      order_total_traded = live_order and live_order.total_traded or 0,
    }
  )
end

local function setup_bulk_partial_stack_case()
  clear_area({{244, -4}, {256, 4}})
  remote_call("credit_player", 54, 20)
  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_bulk_partial_seller_id)] or 0

  local source = create_container("steel-chest", {244, 0})
  local box = create_trade_box({246, 0})
  local inserter, bind_result = create_powered_bulk_inserter({245, 0}, defines.direction.west, synthetic_bulk_partial_seller_id)
  source.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 5})
  local created = remote_call("create_order", box.unit_number, 54, "iron-ore", 10)

  ensure_state().checkpoints["scenario_s"] = {
    stage = "wait_hold",
    started_tick = game.tick,
    seller_before = seller_before,
    buyer_id = 54,
    source = source,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
    owner_bind_ok = bind_result.ok,
  }
end

local function finish_bulk_partial_stack_case(ok, details)
  add_result(
    "Scenario S: Bulk inserter picks up only the affordable portion of a stack",
    ok,
    "A powered bulk inserter should limit its held stack to the affordable amount when the buyer cannot pay for the full natural pickup size.",
    {
      "Create a powered bulk inserter feeding a trade box from a source chest.",
      "Give the player force bulk inserter capacity bonus, then fund the buyer for exactly 2 matching items while the source chest contains 5.",
      "Verify the held stack count becomes 2 and only 2 items settle.",
    },
    details
  )
  ensure_state().checkpoints["scenario_s"] = nil
  ensure_state().bulk_partial_stack_done = true
end

local function check_bulk_partial_stack_case()
  local checkpoint = ensure_state().checkpoints["scenario_s"]
  if not checkpoint then
    return
  end

  if checkpoint.stage == "wait_hold" then
    if checkpoint.inserter.held_stack.valid_for_read and checkpoint.inserter.held_stack.name == "iron-ore" then
      checkpoint.observed_held_count = checkpoint.inserter.held_stack.count
      checkpoint.stage = "wait_settlement"
      checkpoint.due_tick = game.tick + 120
      return
    end

    if game.tick > checkpoint.started_tick + 240 then
      finish_bulk_partial_stack_case(false, {
        reason = "bulk_inserter_never_held_stack",
        created_ok = checkpoint.created_ok,
        owner_bind_ok = checkpoint.owner_bind_ok,
      })
    end
    return
  end

  if game.tick < checkpoint.due_tick then
    return
  end

  local after = snapshot()
  local seller_after = after.balances[tostring(synthetic_bulk_partial_seller_id)] or 0
  local buyer_after = after.balances[tostring(checkpoint.buyer_id)] or 0
  local source_count = checkpoint.source.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local box_count = checkpoint.box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local live_order = find_order_row(after.orders, checkpoint.box_id)
  finish_bulk_partial_stack_case(
    checkpoint.created_ok
      and checkpoint.owner_bind_ok
      and checkpoint.observed_held_count == 2
      and seller_after - checkpoint.seller_before == 20
      and buyer_after == 0
      and source_count == 3
      and box_count == 2
      and (live_order and live_order.total_units_traded == 2 and live_order.total_traded == 20 or false),
    {
      created_ok = checkpoint.created_ok,
      owner_bind_ok = checkpoint.owner_bind_ok,
      observed_held_count = checkpoint.observed_held_count or 0,
      seller_before = checkpoint.seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      source_count = source_count,
      box_count = box_count,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
      order_total_traded = live_order and live_order.total_traded or 0,
    }
  )
end

local function run_fast_transfer_overflow_event_case()
  clear_area({{258, -4}, {266, 4}})

  local seller_id = 69
  local before = snapshot()
  local seller_before = before.balances[tostring(seller_id)] or 0
  remote_call("credit_player", 60, 20)

  local box = create_trade_box({262, 0})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 60, "iron-ore", 10)
  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 5})
  local transferred = remote_call("test_handle_fast_transfer", box.unit_number, seller_id, true)

  local after = snapshot()
  local seller_after = after.balances[tostring(seller_id)] or 0
  local buyer_after = after.balances["60"] or 0
  local box_count = box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local live_order = find_order_row(after.orders, box_id)

  add_result(
    "Event path: fast-transfer overflow sells only the affordable subset",
    created.ok
      and transferred.ok
      and seller_after - seller_before == 20
      and buyer_after == 0
      and box_count == 2
      and (live_order and live_order.total_traded == 20 and live_order.total_units_traded == 2 or false),
    "A player->box fast-transfer should settle only what the buyer can afford and refund the rest immediately.",
    {
      "Credit buyer account 60 with only enough gold for 2 items.",
      "Create a 10-gold iron-ore order, insert 5 items, and invoke the fast-transfer event path.",
      "Verify only 2 items settle and the remaining 3 are refunded out of the box.",
    },
    {
      created_ok = created.ok,
      transferred_ok = transferred.ok,
      seller_before = seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      box_count = box_count,
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
    }
  )
end

local function run_fast_transfer_without_order_case()
  clear_area({{268, -4}, {276, 4}})

  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_seller_id)] or 0

  local box = create_trade_box({272, 0})
  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 2})
  local transferred = remote_call("test_handle_fast_transfer", box.unit_number, synthetic_seller_id, true)

  local after = snapshot()
  local seller_after = after.balances[tostring(synthetic_seller_id)] or 0
  local box_count = box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")

  add_result(
    "Event path: fast-transfer into a box with no order leaves inventory untouched",
    transferred.ok and seller_after == seller_before and box_count == 2,
    "A fast-transfer into an unowned trade box should not settle anything or mutate the inserted inventory.",
    {
      "Create a trade box without an active order.",
      "Insert 2 items and invoke the player->box fast-transfer event path.",
      "Verify no payout occurs and the box still contains the inserted items.",
    },
    {
      transferred_ok = transferred.ok,
      seller_before = seller_before,
      seller_after = seller_after,
      box_count = box_count,
    }
  )
end

local function run_unknown_manual_source_refund_case()
  clear_area({{278, -4}, {286, 4}})

  local before = snapshot()
  local seller_before = before.balances[tostring(synthetic_seller_id)] or 0
  remote_call("credit_player", 61, 10)

  local box = create_trade_box({282, 0})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 61, "iron-ore", 10)
  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 1})
  remote_call("reconcile_now")

  local after = snapshot()
  local seller_after = after.balances[tostring(synthetic_seller_id)] or 0
  local buyer_after = after.balances["61"] or 0
  local box_count = box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local spill_count = count_ground_items({{281, -1}, {283, 1}}, "iron-ore")
  local live_order = find_order_row(after.orders, box_id)

  add_result(
    "Reconcile path: unknown manual source is refunded instead of paid",
    created.ok
      and seller_after == seller_before
      and buyer_after == 10
      and box_count == 0
      and spill_count >= 1
      and (live_order and live_order.total_traded == 0 and live_order.total_units_traded == 0 or false),
    "Matching items with no manual hint and no attributable automation should be refunded out of the trade box rather than credited to anyone.",
    {
      "Create a funded order with no nearby inserters.",
      "Insert a matching item directly into the box without any manual-insertion hint.",
      "Reconcile and verify the item is refunded to the ground with no payout.",
    },
    {
      created_ok = created.ok,
      seller_before = seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      box_count = box_count,
      spill_count = spill_count,
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
    }
  )
end

local function run_nearby_owned_inserter_no_claim_case()
  clear_area({{288, -4}, {298, 4}})

  local before = snapshot()
  local seller_before = before.balances["57"] or 0
  remote_call("credit_player", 62, 10)

  create_container("steel-chest", {288, 0})
  local box = create_trade_box({292, 0})
  local box_id = util.id_key(box.unit_number)
  local inserter, bind_result = create_burner_inserter({291, 0}, defines.direction.west, 57)
  local created = remote_call("create_order", box.unit_number, 62, "iron-ore", 10)
  box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 1})
  remote_call("reconcile_now")

  local after = snapshot()
  local seller_after = after.balances["57"] or 0
  local buyer_after = after.balances["62"] or 0
  local box_count = box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local spill_count = count_ground_items({{291, -1}, {293, 1}}, "iron-ore")
  local inserter_stat = after.inserter_stats[util.id_key(inserter.unit_number)]
  local payout = inserter_stat and inserter_stat.lifetime_payout or 0
  local live_order = find_order_row(after.orders, box_id)

  add_result(
    "Automation attribution: a nearby owned inserter does not claim unattributed manual items",
    created.ok
      and bind_result.ok
      and seller_after == seller_before
      and buyer_after == 10
      and box_count == 0
      and spill_count >= 1
      and payout == 0
      and (live_order and live_order.total_traded == 0 and live_order.total_units_traded == 0 or false),
    "A nearby owned inserter should not get paid for a matching item that appeared in the box without any inserter delivery or manual attribution hint.",
    {
      "Create a funded order with one owned burner inserter nearby but no inserter delivery in flight.",
      "Insert a matching item directly into the box without any attribution hint.",
      "Reconcile and verify the item is refunded instead of being credited to the inserter owner.",
    },
    {
      created_ok = created.ok,
      owner_bind_ok = bind_result.ok,
      seller_before = seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      box_count = box_count,
      spill_count = spill_count,
      inserter_payout = payout,
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
    }
  )
end

local function setup_unowned_inserter_refund_case()
  clear_area({{300, -4}, {308, 4}})
  remote_call("credit_player", 63, 10)

  local source = create_container("steel-chest", {300, 0})
  local box = create_trade_box({302, 0})
  local inserter, bind_result = create_burner_inserter({301, 0}, defines.direction.west, nil)
  source.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 1})
  local created = remote_call("create_order", box.unit_number, 63, "iron-ore", 10)

  ensure_state().checkpoints["event_unowned_inserter"] = {
    due_tick = game.tick + 240,
    source = source,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
    owner_bind_skipped = bind_result.skipped == true,
  }
end

local function check_unowned_inserter_refund_case()
  local checkpoint = ensure_state().checkpoints["event_unowned_inserter"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  local after = snapshot()
  local buyer_after = after.balances["63"] or 0
  local box_count = checkpoint.box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local source_count = checkpoint.source.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local held_count = checkpoint.inserter.held_stack.valid_for_read and checkpoint.inserter.held_stack.count or 0
  local spill_count = count_ground_items({{301, -1}, {303, 1}}, "iron-ore")
  local live_order = find_order_row(after.orders, checkpoint.box_id)

  add_result(
    "Automation path: unowned inserter deliveries are refunded with no payout",
    checkpoint.created_ok
      and checkpoint.owner_bind_skipped
      and buyer_after == 10
      and box_count == 0
      and (source_count + held_count + spill_count) >= 1
      and (live_order and live_order.total_traded == 0 and live_order.total_units_traded == 0 or false),
    "A matching item near an unowned inserter should never produce a paid settlement without an attributable seller.",
    {
      "Create a funded order and feed it with a burner inserter that has no owner binding.",
      "Let the real automation run for several seconds.",
      "Verify no paid settlement occurs and the order still records no trade.",
    },
    {
      created_ok = checkpoint.created_ok,
      owner_bind_skipped = checkpoint.owner_bind_skipped,
      buyer_after = buyer_after,
      box_count = box_count,
      source_count = source_count,
      held_count = held_count,
      spill_count = spill_count,
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
    }
  )

  ensure_state().checkpoints["event_unowned_inserter"] = nil
  ensure_state().event_unowned_inserter_done = true
end

local function run_order_item_filter_retarget_case()
  clear_area({{310, -4}, {318, 4}})

  local box = create_trade_box({314, 0})
  local created = remote_call("create_order", box.unit_number, 64, "iron-ore", 10)
  local initial_filter = box_filter_item(box)
  local updated = remote_call("update_order_item", box.unit_number, "copper-ore")
  local updated_filter = box_filter_item(box)

  add_result(
    "Order update: changing the requested item retargets trade-box filters",
    created.ok and initial_filter == "iron-ore" and updated.ok and updated_filter == "copper-ore",
    "Changing an order's item should immediately retarget the trade-box inventory filter to the new item.",
    {
      "Create an iron-ore order on a fresh trade box.",
      "Record the initial inventory filter.",
      "Update the order item to copper-ore and verify the filter changes with it.",
    },
    {
      created_ok = created.ok,
      initial_filter = initial_filter,
      updated_ok = updated.ok,
      updated_filter = updated_filter,
    }
  )
end

local function run_cancel_order_clears_filters_case()
  clear_area({{320, -4}, {328, 4}})

  local box = create_trade_box({324, 0})
  local created = remote_call("create_order", box.unit_number, 65, "iron-ore", 10)
  local before_filter = box_filter_item(box)
  local cancelled = remote_call("update_order_status", box.unit_number, "cancelled")
  remote_call("reconcile_now")
  local after_filter = box_filter_item(box)

  add_result(
    "Order lifecycle: cancelling an order clears trade-box filters",
    created.ok and before_filter == "iron-ore" and cancelled.ok and after_filter == nil,
    "Cancelling an order should clear any inventory filter that was enforcing the old requested item.",
    {
      "Create an iron-ore order on a fresh trade box.",
      "Cancel the order and run reconciliation once.",
      "Verify the trade-box inventory filter is cleared.",
    },
    {
      created_ok = created.ok,
      before_filter = before_filter,
      cancelled_ok = cancelled.ok,
      after_filter = after_filter,
    }
  )
end

local function setup_team_wallet_credit_budget_case()
  clear_area({{330, -4}, {340, 4}})
  remote_call("test_set_player_force", 64, "team-c")
  remote_call("test_set_player_force", 65, "team-c")

  local box = create_trade_box({334, 0})
  local inserter = create_burner_inserter({333, 0}, defines.direction.west, synthetic_seller_id)
  local created = remote_call("create_order", box.unit_number, 64, "iron-ore", 10)
  reset_reconcile_stats(false)
  ensure_state().checkpoints["event_team_wallet_budget"] = {
    stage = "wait_disabled",
    due_tick = game.tick + 8,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
  }
end

local function check_team_wallet_credit_budget_case()
  local checkpoint = ensure_state().checkpoints["event_team_wallet_budget"]
  if not checkpoint or game.tick < checkpoint.due_tick then
    return
  end

  if checkpoint.stage == "wait_disabled" then
    checkpoint.disabled_before_credit = checkpoint.inserter.disabled_by_script
    reset_reconcile_stats(false)
    remote_call("credit_player", 65, 10)
    checkpoint.stage = "wait_enabled"
    checkpoint.due_tick = game.tick + 5
    return
  end

  local after = snapshot()
  local stats = reconcile_stats()
  local processed = processed_count_for_box(stats, checkpoint.box_id)
  add_result(
    "Event queue: teammate wallet credit wakes shared-wallet budgets",
    checkpoint.created_ok
      and checkpoint.disabled_before_credit == true
      and checkpoint.inserter.disabled_by_script == false
      and processed >= 1
      and (after.balances["64"] or 0) == 10
      and (after.balances["65"] or 0) == 10,
    "Crediting a teammate on the same shared wallet should wake active order budgets for that wallet's trade boxes.",
    {
      "Track players 64 and 65 onto the same team wallet.",
      "Create an unfunded order for player 64 with a nearby inserter and wait for it to disable.",
      "Credit player 65 and verify the shared-wallet order re-enables its inserter budget.",
    },
    {
      created_ok = checkpoint.created_ok,
      disabled_before_credit = checkpoint.disabled_before_credit,
      disabled_after_credit = checkpoint.inserter.disabled_by_script,
      processed = processed,
      buyer_after = after.balances["64"] or 0,
      teammate_after = after.balances["65"] or 0,
      queue_size = stats.queue_size,
    }
  )

  ensure_state().checkpoints["event_team_wallet_budget"] = nil
  ensure_state().event_team_wallet_budget_done = true
end

local function setup_bulk_locked_price_case()
  clear_area({{342, -4}, {354, 4}})
  remote_call("credit_player", 66, 100)
  local before = snapshot()
  local seller_before = before.balances["58"] or 0

  local source = create_container("steel-chest", {342, 0})
  local box = create_trade_box({344, 0})
  local inserter, bind_result = create_powered_bulk_inserter({343, 0}, defines.direction.west, 58)
  source.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 5})
  local created = remote_call("create_order", box.unit_number, 66, "iron-ore", 10)

  ensure_state().checkpoints["scenario_t"] = {
    stage = "wait_hold",
    started_tick = game.tick,
    seller_before = seller_before,
    buyer_id = 66,
    source = source,
    box = box,
    box_id = util.id_key(box.unit_number),
    inserter = inserter,
    created_ok = created.ok,
    owner_bind_ok = bind_result.ok,
  }
end

local function finish_bulk_locked_price_case(ok, details)
  add_result(
    "Scenario T: Bulk inserter stacks settle at their locked pickup price",
    ok,
    "A held bulk stack should settle at the price locked when it was picked up, even if the order price changes before drop.",
    {
      "Create a funded 10-gold order for a powered bulk inserter delivering 5 items.",
      "Wait for the inserter to hold the stack, then lower the order price to 6 before settlement.",
      "Verify the entire stack still settles at the original 10-gold pickup price.",
    },
    details
  )
  ensure_state().checkpoints["scenario_t"] = nil
  ensure_state().bulk_locked_price_done = true
end

local function check_bulk_locked_price_case()
  local checkpoint = ensure_state().checkpoints["scenario_t"]
  if not checkpoint then
    return
  end

  if checkpoint.stage == "wait_hold" then
    if checkpoint.inserter.held_stack.valid_for_read and checkpoint.inserter.held_stack.name == "iron-ore" then
      checkpoint.hold_detected_tick = checkpoint.hold_detected_tick or game.tick
      checkpoint.observed_held_count = checkpoint.inserter.held_stack.count
      if game.tick > checkpoint.hold_detected_tick then
        local updated = remote_call("update_order_price", checkpoint.box.unit_number, 6)
        checkpoint.price_update_ok = updated and updated.ok == true
        checkpoint.stage = "wait_settlement"
        checkpoint.due_tick = game.tick + 240
      end
      return
    end

    if game.tick > checkpoint.started_tick + 240 then
      finish_bulk_locked_price_case(false, {
        reason = "bulk_inserter_never_held_stack",
        created_ok = checkpoint.created_ok,
        owner_bind_ok = checkpoint.owner_bind_ok,
      })
    end
    return
  end

  if game.tick < checkpoint.due_tick then
    return
  end

  local after = snapshot()
  local seller_after = after.balances["58"] or 0
  local buyer_after = after.balances[tostring(checkpoint.buyer_id)] or 0
  local live_order = find_order_row(after.orders, checkpoint.box_id)
  finish_bulk_locked_price_case(
    checkpoint.created_ok
      and checkpoint.owner_bind_ok
      and checkpoint.price_update_ok
      and (checkpoint.observed_held_count or 0) > 1
      and seller_after - checkpoint.seller_before == 50
      and buyer_after == 50
      and (live_order and live_order.total_units_traded == 5 and live_order.total_traded == 50 and live_order.last_trade_unit_price == 10 or false),
    {
      created_ok = checkpoint.created_ok,
      owner_bind_ok = checkpoint.owner_bind_ok,
      price_update_ok = checkpoint.price_update_ok,
      observed_held_count = checkpoint.observed_held_count or 0,
      seller_before = checkpoint.seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
      order_total_traded = live_order and live_order.total_traded or 0,
      last_trade_unit_price = live_order and live_order.last_trade_unit_price or 0,
    }
  )
end

local function run_drop_into_entity_overflow_case()
  clear_area({{356, -4}, {364, 4}})

  local seller_id = 70
  local before = snapshot()
  local seller_before = before.balances[tostring(seller_id)] or 0
  remote_call("credit_player", 67, 14)

  local box = create_trade_box({360, 0})
  local box_id = util.id_key(box.unit_number)
  local created = remote_call("create_order", box.unit_number, 67, "iron-ore", 7)
  local drop_results = {}
  for i = 1, 3 do
    box.get_inventory(defines.inventory.chest).insert({name = "iron-ore", count = 1})
    drop_results[i] = remote_call("test_handle_drop_into_entity", box.unit_number, seller_id)
  end

  local after = snapshot()
  local seller_after = after.balances[tostring(seller_id)] or 0
  local buyer_after = after.balances["67"] or 0
  local box_count = box.get_inventory(defines.inventory.chest).get_item_count("iron-ore")
  local live_order = find_order_row(after.orders, box_id)

  add_result(
    "Event path: repeated drop-into-entity inserts respect affordability",
    created.ok
      and drop_results[1].ok
      and drop_results[2].ok
      and drop_results[3].ok
      and seller_after - seller_before == 14
      and buyer_after == 0
      and box_count == 2
      and (live_order and live_order.total_traded == 14 and live_order.total_units_traded == 2 or false),
    "Repeated dropped-item inserts should keep settling until funds run out and then refund later inserts without overpaying.",
    {
      "Create a 7-gold order with buyer funds for exactly 2 items.",
      "Insert 3 items one at a time through the drop-into-entity event path.",
      "Verify only 2 sales settle and the third insert is refunded out of the box.",
    },
    {
      created_ok = created.ok,
      first_drop_ok = drop_results[1].ok,
      second_drop_ok = drop_results[2].ok,
      third_drop_ok = drop_results[3].ok,
      seller_before = seller_before,
      seller_after = seller_after,
      buyer_after = buyer_after,
      box_count = box_count,
      order_total_traded = live_order and live_order.total_traded or 0,
      order_total_units_traded = live_order and live_order.total_units_traded or 0,
    }
  )
end

local function write_report()
  local test_state = ensure_state()
  local pure = test_state.pure_result
  local passed = pure.passed
  local failed = pure.failed
  local skipped = 0
  for _, result in ipairs(test_state.results) do
    local details = result.details or {}
    if result.ok and (details.skipped or (details.joined and details.joined.skipped)) then
      skipped = skipped + 1
    elseif result.ok then
      passed = passed + 1
    else
      failed = failed + 1
    end
  end

  local runtime_coverage = remote_call("test_coverage_report")
  local report = {
    coverage = merge_coverage_reports(coverage.finish(coverage_start), runtime_coverage),
    pure = pure,
    scenarios = test_state.results,
    summary = {
      passed = passed,
      failed = failed,
      skipped = skipped,
    },
  }

  log(report_log_prefix .. helpers.table_to_json(report))
  test_state.finished = true
end

script.on_init(function()
  ensure_state()
end)

script.on_event(defines.events.on_tick, function(event)
  local test_state = ensure_state()
  if test_state.finished then
    return
  end

  if not test_state.started and event.tick >= 10 then
    test_state.started = true
    test_state.pure_result = pure_suite.run()
    run_manual_trade_case()
    run_manual_overflow_case()
    setup_event_idle_boxes_case()
  end

  check_automated_trade_case()
  check_insufficient_funds_case()
  check_automated_overflow_case()
  check_price_lock_and_approval_case()
  check_event_idle_boxes_case()
  check_event_order_queue_case()
  check_event_active_watch_pause_case()
  check_event_credit_budget_case()
  check_event_cancel_releases_budget_case()
  check_event_destroy_releases_budget_case()
  check_event_manual_dirty_settlement_case()
  check_event_price_update_budget_case()
  check_event_rotate_reconfigure_case()
  check_bulk_full_stack_case()
  check_bulk_partial_stack_case()
  check_unowned_inserter_refund_case()
  check_team_wallet_credit_budget_case()
  check_bulk_locked_price_case()

  if test_state.started and test_state.event_idle_done and not test_state.event_order_queue_started then
    setup_event_order_queue_case()
    test_state.event_order_queue_started = true
  end

  if test_state.started and test_state.event_order_queue_done and not test_state.event_watch_pause_started then
    setup_event_active_watch_pause_case()
    test_state.event_watch_pause_started = true
  end

  if test_state.started and test_state.event_watch_pause_done and not test_state.event_credit_budget_started then
    setup_event_credit_budget_case()
    test_state.event_credit_budget_started = true
  end

  if test_state.started and test_state.event_credit_budget_done and not test_state.event_cancel_release_started then
    setup_event_cancel_releases_budget_case()
    test_state.event_cancel_release_started = true
  end

  if test_state.started and test_state.event_cancel_release_done and not test_state.event_destroy_release_started then
    setup_event_destroy_releases_budget_case()
    test_state.event_destroy_release_started = true
  end

  if test_state.started and test_state.event_queue_cases_done and not test_state.core_scenarios_started then
    setup_automated_trade_case("scenario_b", 10, 20, 100, 3)
    setup_automated_trade_case("scenario_c", 24, 21, 0, 1)
    setup_automated_overflow_case()
    run_ubi_scaling_case()
    run_script_destroy_cleanup_case()
    run_team_wallet_cross_force_trade_case()
    run_player_force_individual_wallet_case()
    test_state.core_scenarios_started = true
  end

  if
    test_state.core_scenarios_started and
    not test_state.price_lock_case_started and
    not test_state.checkpoints["scenario_b"] and
    not test_state.checkpoints["scenario_c"] and
    not test_state.checkpoints["scenario_g"]
  then
    setup_price_lock_and_approval_case()
    setup_bulk_full_stack_case()
    setup_bulk_partial_stack_case()
    test_state.price_lock_case_started = true
    test_state.bulk_full_stack_started = true
    test_state.bulk_partial_stack_started = true
  end

  if
    test_state.core_scenarios_started and
    not test_state.contract_case_done and
    test_state.price_lock_case_done and
    not test_state.checkpoints["scenario_k"]
  then
    run_contract_case()
    test_state.contract_case_done = true
  end

  if
    test_state.core_scenarios_started and
    test_state.contract_case_done and
    not test_state.event_manual_dirty_started and
    not test_state.checkpoints["event_manual_dirty"]
  then
    run_event_manual_dirty_settlement_case()
    test_state.event_manual_dirty_started = true
  end

  if
    test_state.core_scenarios_started and
    test_state.contract_case_done and
    test_state.event_manual_dirty_done and
    not test_state.extra_event_paths_started
  then
    run_fast_transfer_withdrawal_redeposit_case()
    run_drop_into_entity_event_case()
    run_paused_order_fast_transfer_case()
    setup_event_price_update_budget_case()
    test_state.extra_event_paths_started = true
  end

  if
    test_state.core_scenarios_started and
    not test_state.edge_case_scenarios_started and
    not test_state.checkpoints["scenario_b"] and
    not test_state.checkpoints["scenario_c"] and
    not test_state.checkpoints["scenario_g"]
  then
    run_fast_transfer_overflow_event_case()
    run_fast_transfer_without_order_case()
    run_unknown_manual_source_refund_case()
    run_nearby_owned_inserter_no_claim_case()
    run_order_item_filter_retarget_case()
    run_cancel_order_clears_filters_case()
    run_drop_into_entity_overflow_case()
    setup_unowned_inserter_refund_case()
    setup_team_wallet_credit_budget_case()
    setup_bulk_locked_price_case()
    test_state.edge_case_scenarios_started = true
  end

  if
    test_state.extra_event_paths_started and
    test_state.event_price_budget_done and
    not test_state.event_rotate_reconfigure_started
  then
    setup_event_rotate_reconfigure_case()
    test_state.event_rotate_reconfigure_started = true
  end

  if
    test_state.core_scenarios_started and
    test_state.contract_case_done and
    test_state.event_manual_dirty_done and
    test_state.event_price_budget_done and
    test_state.event_rotate_reconfigure_done and
    test_state.bulk_full_stack_done and
    test_state.bulk_partial_stack_done and
    test_state.event_unowned_inserter_done and
    test_state.event_team_wallet_budget_done and
    test_state.bulk_locked_price_done and
    not test_state.app_event_cases_done
  then
    run_app_player_lifecycle_case()
    run_app_force_events_case()
    run_app_gui_context_case()
    run_app_chart_tag_event_case()
    local player = game.get_player(1)
    local inventory = player.get_main_inventory()
    local kit = {}
    local complete = true
    for _, stack in ipairs(constants.starter_rail_kit) do
      kit[stack.name] = inventory.get_item_count(stack.name)
      complete = complete and kit[stack.name] == stack.count
    end
    add_result("New player receives one rail kit", complete, "The kit is present after creation and another join.", {}, kit)
    local ubi_settings = remote_call("test_economy_ubi_settings", 1)
    add_result("Admin can save UBI rates from the Economy tab", ubi_settings.ok, "Only admins can save the base and progression rates.", {}, ubi_settings)
    test_state.app_event_cases_done = true
  end

  if
    test_state.core_scenarios_started and
    test_state.contract_case_done and
    test_state.event_manual_dirty_done and
    test_state.event_price_budget_done and
    test_state.event_rotate_reconfigure_done and
    test_state.bulk_full_stack_done and
    test_state.bulk_partial_stack_done and
    test_state.event_unowned_inserter_done and
    test_state.event_team_wallet_budget_done and
    test_state.bulk_locked_price_done and
    test_state.app_event_cases_done and
    not test_state.finished
  then
    if not test_state.market_started then
      run_ui_open_case()
      test_state.market_started = true
    end
    local result = remote_call("test_market_chests")
    if not result then return end
    add_result("Multi-item trade, shop checkout and sink", result.ok, "Only approved goods move and wallets settle exactly.", {}, result)
    local tracking = remote_call("test_inserter_tracking")
    add_result("Inserter neighborhood and pending deliveries survive lifecycle changes", tracking.ok,
      "Cached arms follow rotation, teleportation, replacement and capacity changes. In-flight deliveries are indexed, migrated and cleared.",
      {}, tracking)
    local wallet = remote_call("test_wallet_api")
    add_result("Other mods can use team gold when the host enables wallet writes", wallet.ok,
      "The public calls update valid team wallets and count only completed trades.", {}, wallet)
    write_report()
  end
end)
