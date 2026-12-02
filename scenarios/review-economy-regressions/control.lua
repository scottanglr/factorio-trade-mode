local ubi = require("__factorio-trade-mode__.trade_mode.core.ubi")
local function call(name, ...)
  return remote.call("factorio-trade-mode", name, ...)
end
local function emit(name, data)
  local checks = {contract_takeover = function(d) return not d.second_assignment_ok and d.final_assignee == 102 end, capacity_research = function(d) return d.override_after == d.natural_capacity_after end, paused_automation = function(d) return d.box_items == 0 and d.source_items == 3 end, ubi_counter_reset = function(d) return d.bank ~= "nan" and d.later_positive_rate_payout ~= "nan" end}
  assert(checks[name](data), name .. ": " .. helpers.table_to_json(data))
  log("REVIEW_MORE " .. name .. " " .. helpers.table_to_json(data))
end
script.on_init(function()
  game.surfaces.nauvis.request_to_generate_chunks({0,0}, 2)
  game.surfaces.nauvis.force_generate_chunk_requests()
end)
script.on_event(defines.events.on_tick, function(event)
  if storage.started then
    if event.tick == 500 then
      local snap = call("state_snapshot")
      emit("paused_automation", {box_items=storage.box.get_item_count("iron-ore"), source_items=storage.source.get_item_count("iron-ore"), seller_balance=snap.wallet_balances["104"] or 0, buyer_balance=snap.wallet_balances["103"], inserter_disabled=storage.arm.disabled_by_script})
    end
    return
  end
  storage.started = true
  local s = game.surfaces.nauvis
  local function make(name, x, y, direction)
    local e = s.create_entity({name=name, position={x,y}, direction=direction, force="player"})
    assert(e, name)
    script.raise_script_built({entity=e})
    return e
  end

  local contract = call("create_contract", 101, "Assigned job", "Already being worked on", 30).contract
  local assigned = call("assign_contract", contract.id, 102)
  local reassigned = call("assign_contract", contract.id, 105)
  emit("contract_takeover", {initial_assignee=assigned.contract.assignee_id, second_assignment_ok=reassigned.ok, final_assignee=assigned.contract.assignee_id})

  local bulkbox = make("trade-box", 0, 0)
  local bulk = make("bulk-inserter", -1, 0, defines.direction.west)
  call("test_set_inserter_owner", bulk.unit_number, 107)
  call("test_set_inserter_min_price", bulk.unit_number, 1)
  call("credit_player", 106, 1000)
  call("create_order", bulkbox.unit_number, 106, "iron-ore", 1)
  call("reconcile_now")
  local before = bulk.inserter_stack_size_override
  game.forces.player.bulk_inserter_capacity_bonus = 4
  call("reconcile_now")
  local after = bulk.inserter_stack_size_override
  bulk.inserter_stack_size_override = 0
  local uncapped = bulk.inserter_target_pickup_count
  emit("capacity_research", {override_before=before, override_after=after, natural_capacity_after=uncapped})

  storage.box = make("trade-box", 20, 0)
  storage.source = make("steel-chest", 18, 0)
  storage.arm = make("burner-inserter", 19, 0, defines.direction.west)
  storage.arm.get_fuel_inventory().insert({name="coal",count=10})
  call("test_set_inserter_owner", storage.arm.unit_number, 104)
  call("test_set_inserter_min_price", storage.arm.unit_number, 1)
  call("credit_player", 103, 100)
  call("create_order", storage.box.unit_number, 103, "iron-ore", 10)
  call("update_order_status", storage.box.unit_number, "paused")
  storage.source.insert({name="iron-ore",count=3})

  local state = {}
  ubi.record_ore_sample(state, 0, 100, {['iron-ore']=100})
  ubi.record_ore_sample(state, 1, 0, {['iron-ore']=0})
  local rate = ubi.get_recent_ore_per_minute(state).recent_raw_ore_per_minute
  local config = {base_income=2,income_scale=0.08,income_exponent=0.85}
  local first = ubi.plan_distribution(state, config, rate, {1})
  local next_plan = ubi.plan_distribution(state, config, 100, {1})
  emit("ubi_counter_reset", {negative_rate=rate, first_payout=tostring(first.payouts[1]), later_positive_rate_payout=tostring(next_plan.payouts[1]), bank=tostring(state.fractional_bank)})
end)
