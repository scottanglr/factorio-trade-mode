local constants = require("trade_mode.runtime.constants")
local contracts = require("trade_mode.core.contracts")
local ledger = require("trade_mode.core.ledger")
local metrics = require("trade_mode.core.metrics")
local orders = require("trade_mode.core.orders")
local runtime_state = require("trade_mode.runtime.state")
local trade = require("trade_mode.runtime.trade")
local ubi = require("trade_mode.core.ubi")

local economy = {}
local MAX_EXACT_GOLD = 9007199254740991

function economy.set_ubi_rates(player, base_income, income_scale)
  if not player.admin or not base_income or not income_scale
    or not (base_income >= 0 and base_income <= MAX_EXACT_GOLD)
    or not (income_scale >= 0 and income_scale <= MAX_EXACT_GOLD) then
    return false
  end

  runtime_state.root().ubi_config = {
    base_income = base_income,
    income_scale = income_scale,
    income_exponent = constants.ubi.income_exponent,
  }
  return true
end

local function empty_breakdown()
  local breakdown = {}
  for _, ore_name in ipairs(constants.ore_names) do
    breakdown[ore_name] = 0
  end
  return breakdown
end

local function sample_force_raw_ore(force)
  local total = 0
  local breakdown = empty_breakdown()
  for _, surface in pairs(game.surfaces) do
    local stats = force.get_item_production_statistics(surface)
    for _, ore_name in ipairs(constants.ore_names) do
      local amount = stats.get_output_count(ore_name)
      breakdown[ore_name] = breakdown[ore_name] + amount
      total = total + amount
    end
  end
  return total, breakdown
end

function economy.tick_second(second)
  local root = runtime_state.root()
  local runtime = runtime_state.runtime()
  local total_recent_raw_ore_per_minute = 0
  local total_breakdown_per_minute = empty_breakdown()
  local snapshots = {}

  for force_name, force in pairs(game.forces) do
    if runtime_state.wallet_id_for_force(force_name) then
      local total, breakdown = sample_force_raw_ore(force)
      local force_ubi = runtime_state.ubi_state(force_name)
      if force_ubi.last_graph_ore then
        metrics.record_team_amount(root.metrics, "ore", second, force_name, total - force_ubi.last_graph_ore)
      end
      force_ubi.last_graph_ore = total
      ubi.record_ore_sample(force_ubi, second, total, breakdown)
      local snapshot = ubi.get_recent_ore_per_minute(force_ubi)
      snapshot.gold_per_second = 0
      snapshot.online_player_count = 0
      snapshots[force_name] = snapshot

      total_recent_raw_ore_per_minute = total_recent_raw_ore_per_minute + snapshot.recent_raw_ore_per_minute
      for _, ore_name in ipairs(constants.ore_names) do
        total_breakdown_per_minute[ore_name] = total_breakdown_per_minute[ore_name] + snapshot.breakdown_per_minute[ore_name]
      end
    end
  end

  local active_team_count = 0
  for _, player in pairs(game.connected_players) do
    local snapshot = snapshots[player.force.name]
    if snapshot then
      if snapshot.online_player_count == 0 then
        active_team_count = active_team_count + 1
      end
      snapshot.online_player_count = snapshot.online_player_count + 1
    end
  end

  local ore_per_team_per_minute = 0
  local per_team_gold_per_second = 0
  if active_team_count > 0 then
    ore_per_team_per_minute = math.max(0, total_recent_raw_ore_per_minute) / active_team_count
    per_team_gold_per_second = ubi.compute_gold_per_second(runtime_state.ubi_config(), ore_per_team_per_minute)
  end
  local team_payout = ubi.accrue_gold(root.ubi, per_team_gold_per_second)

  for force_name, snapshot in pairs(snapshots) do
    if snapshot.online_player_count > 0 then
      snapshot.gold_per_second = per_team_gold_per_second
      if team_payout > 0 then
        local wallet_id = runtime_state.wallet_id_for_force(force_name)
        ledger.credit(root.ledger, wallet_id, team_payout, "ubi")
        trade.mark_orders_for_wallet_dirty(wallet_id)
        metrics.record_ubi(root.metrics, second, team_payout, nil, force_name)
      end
    end
  end

  runtime.economy_snapshots = snapshots
  runtime.economy_snapshot = {
    gold_per_second = per_team_gold_per_second * active_team_count,
    per_team_gold_per_second = per_team_gold_per_second,
    active_team_count = active_team_count,
    ore_per_team_per_minute = ore_per_team_per_minute,
    recent_raw_ore_per_minute = total_recent_raw_ore_per_minute,
    breakdown_per_minute = total_breakdown_per_minute,
  }

  metrics.prune(root.metrics, second, constants.metrics.retention_seconds)
  metrics.set_snapshot_counts(
    root.metrics,
    orders.count_active(root.orders),
    contracts.count_openish(root.contracts)
  )
end

function economy.snapshot(force_name)
  if force_name then
    return runtime_state.economy_snapshot(force_name)
  end
  return runtime_state.economy_snapshot()
end

return economy
