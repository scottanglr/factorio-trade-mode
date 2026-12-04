local contracts = require("trade_mode.core.contracts")
local constants = require("trade_mode.runtime.constants")
local inserter_stats = require("trade_mode.core.inserter_stats")
local ledger = require("trade_mode.core.ledger")
local metrics = require("trade_mode.core.metrics")
local orders = require("trade_mode.core.orders")
local ubi = require("trade_mode.core.ubi")

local state = {}

local FORCE_WALLET_PREFIX = "force:"

local function empty_economy_snapshot()
  return {
    gold_per_second = 0,
    recent_raw_ore_per_minute = 0,
    breakdown_per_minute = {},
  }
end

local function ensure_runtime(runtime_state)
  runtime_state.players = runtime_state.players or {}
  runtime_state.trade_boxes = runtime_state.trade_boxes or {}
  runtime_state.market_chests = runtime_state.market_chests or {}
  runtime_state.shop_arms = runtime_state.shop_arms or {}
  runtime_state.sink_remainders = runtime_state.sink_remainders or {}
  runtime_state.inserters = runtime_state.inserters or {}
  if not runtime_state.pending_inserters then
    local pending = {}
    for id, record in pairs(runtime_state.inserters) do
      if record.pending_box_id and record.pending_item_name then pending[id] = true end
    end
    runtime_state.pending_inserters = pending
  end
  runtime_state.tracked_destructions = runtime_state.tracked_destructions or {}
  runtime_state.manual_insertions = runtime_state.manual_insertions or {}
  runtime_state.dirty_trade_boxes = runtime_state.dirty_trade_boxes or {}
  runtime_state.dirty_trade_box_ids = runtime_state.dirty_trade_box_ids or {}
  runtime_state.reconcile_stats = runtime_state.reconcile_stats or {
    processed_total = 0,
    last_tick = nil,
    last_processed_count = 0,
    last_processed_box_ids = {},
    processed_by_box_id = {},
  }
  runtime_state.market_tags = runtime_state.market_tags or {}
  runtime_state.delivery_notification_cooldowns = runtime_state.delivery_notification_cooldowns or {}
  runtime_state.player_ui = runtime_state.player_ui or {}
  runtime_state.charts = runtime_state.charts or {}
  runtime_state.economy_snapshot = runtime_state.economy_snapshot or empty_economy_snapshot()
  runtime_state.economy_snapshots = runtime_state.economy_snapshots or {}
  return runtime_state
end

local function is_reserved_force(force_name)
  return force_name == "enemy" or force_name == "neutral"
end

local function force_wallet_id(force_name)
  if
    not force_name or
    force_name == "" or
    is_reserved_force(force_name)
  then
    return nil
  end
  return FORCE_WALLET_PREFIX .. force_name
end

local function normalize_root()
  storage.trade_mode = storage.trade_mode or {}
  storage.trade_mode.version = constants.storage_version
  storage.trade_mode.ledger = ledger.normalize(storage.trade_mode.ledger or {})
  storage.trade_mode.orders = orders.normalize(storage.trade_mode.orders or {})
  storage.trade_mode.contracts = contracts.normalize(storage.trade_mode.contracts or {})
  storage.trade_mode.metrics = metrics.normalize(storage.trade_mode.metrics or {})
  storage.trade_mode.ubi = ubi.normalize(storage.trade_mode.ubi or {})
  storage.trade_mode.ubi_by_force = storage.trade_mode.ubi_by_force or {}
  for force_name, force_state in pairs(storage.trade_mode.ubi_by_force) do
    storage.trade_mode.ubi_by_force[force_name] = ubi.normalize(force_state or {})
  end
  storage.trade_mode.inserter_stats = inserter_stats.normalize(storage.trade_mode.inserter_stats or {})
  storage.trade_mode.runtime = ensure_runtime(storage.trade_mode.runtime or {})
  return storage.trade_mode
end

function state.initialize()
  return normalize_root()
end

function state.root()
  if not storage.trade_mode then
    return normalize_root()
  end
  return storage.trade_mode
end

function state.runtime()
  local runtime = state.root().runtime
  if not runtime.market_chests or not runtime.pending_inserters then ensure_runtime(runtime) end
  return runtime
end

function state.ubi_config()
  return state.root().ubi_config or constants.ubi
end

function state.current_second(tick)
  return math.floor((tick or game.tick) / constants.ticks.second)
end

function state.track_player(player)
  local runtime_state = state.runtime()
  local existing = runtime_state.players[player.index] or {}
  existing.player_index = player.index
  existing.name = player.name
  existing.force_name = player.force.name
  runtime_state.players[player.index] = existing
end

function state.set_tracked_player_force(player_index, force_name)
  local runtime_state = state.runtime()
  local existing = runtime_state.players[player_index] or {
    player_index = player_index,
    name = "Player " .. tostring(player_index),
  }
  existing.force_name = force_name
  runtime_state.players[player_index] = existing
end

function state.player_name(player_index)
  local record = state.runtime().players[player_index]
  if record then
    return record.name
  end
  return "Player " .. tostring(player_index)
end

function state.actor_name(actor_id)
  if type(actor_id) == "string" and string.sub(actor_id, 1, #FORCE_WALLET_PREFIX) == FORCE_WALLET_PREFIX then
    return "Force " .. string.sub(actor_id, #FORCE_WALLET_PREFIX + 1)
  end
  return state.player_name(actor_id)
end

function state.player_force_name(player_index)
  local record = state.runtime().players[player_index]
  if record and record.force_name then
    return record.force_name
  end

  local player = game and game.get_player(player_index)
  if player and player.valid then
    return player.force.name
  end

  return nil
end

function state.player_in_force(player_index, force_name)
  if not force_name then
    return true
  end
  local player_force = state.player_force_name(player_index)
  if player_force == nil then
    return true
  end
  return player_force == force_name
end

function state.account_force_name(account_id)
  if type(account_id) == "string" and string.sub(account_id, 1, #FORCE_WALLET_PREFIX) == FORCE_WALLET_PREFIX then
    return string.sub(account_id, #FORCE_WALLET_PREFIX + 1)
  end
  if type(account_id) == "number" then
    return state.player_force_name(account_id)
  end
  return nil
end

function state.wallet_id_for_force(force_name)
  return force_wallet_id(force_name)
end

function state.wallet_id_for_player(player_index)
  local force_name = state.player_force_name(player_index)
  local wallet_id = force_wallet_id(force_name)
  if wallet_id ~= nil then
    return wallet_id
  end
  return player_index
end

function state.ensure_force_wallet(force_name)
  local wallet_id = force_wallet_id(force_name)
  if wallet_id ~= nil then
    ledger.create_account(state.root().ledger, wallet_id)
  end
  return wallet_id
end

function state.ensure_player_wallet(player_index)
  local wallet_id = state.wallet_id_for_player(player_index)
  ledger.create_account(state.root().ledger, wallet_id)
  return wallet_id
end

function state.migrate_legacy_player_wallet(player_index)
  local wallet_id = state.wallet_id_for_player(player_index)
  if wallet_id == player_index then
    return
  end

  local root = state.root()
  -- Existing obligations must follow the personal wallet into the team wallet.
  for _, order in pairs(root.orders.by_id) do
    if order.buyer_wallet_id == player_index then
      order.buyer_wallet_id = wallet_id
      order.force_name = state.player_force_name(player_index)
    end
  end
  for _, contract in pairs(root.contracts.by_id) do
    if contract.creator_id == player_index then
      contract.creator_wallet_id = wallet_id
      contract.force_name = state.player_force_name(player_index)
    end
    if contract.assignee_id == player_index then
      contract.assignee_wallet_id = wallet_id
    end
  end
  local legacy_balance = ledger.get_balance(root.ledger, player_index)
  if legacy_balance <= 0 then
    return
  end

  ledger.create_account(root.ledger, wallet_id)
  ledger.transfer(root.ledger, player_index, wallet_id, legacy_balance, "wallet_migration")
end

function state.merge_force_wallets(source_force_name, destination_force_name)
  if not source_force_name or not destination_force_name or source_force_name == destination_force_name then
    return
  end

  local source_wallet_id = force_wallet_id(source_force_name)
  local destination_wallet_id = force_wallet_id(destination_force_name)
  if not source_wallet_id or not destination_wallet_id then
    return
  end

  local root = state.root()
  ledger.create_account(root.ledger, source_wallet_id)
  ledger.create_account(root.ledger, destination_wallet_id)
  local fractions = root.runtime.sink_remainders
  local combined = (fractions[source_wallet_id] or 0) + (fractions[destination_wallet_id] or 0)
  local whole = math.floor(combined + 1e-10)
  fractions[destination_wallet_id], fractions[source_wallet_id] = math.max(0, combined - whole), nil
  if whole > 0 then
    ledger.credit(root.ledger, destination_wallet_id, whole, "sink")
    metrics.record_team_amount(root.metrics, "sink", state.current_second(), destination_force_name, whole)
  end
  -- Production statistics combine on merge. Start the next delta at the merged counter.
  state.ubi_state(destination_force_name).last_graph_ore = nil
  for _, window in pairs(metrics.normalize(root.metrics).windows) do
    for _, bucket in pairs(window) do
      local amounts = bucket.by_force
      if amounts[source_force_name] then
        amounts[destination_force_name] = (amounts[destination_force_name] or 0) + amounts[source_force_name]
        amounts[source_force_name] = nil
      end
    end
  end
  for _, order in pairs(root.orders.by_id) do
    if order.buyer_wallet_id == source_wallet_id then order.buyer_wallet_id = destination_wallet_id end
    if order.force_name == source_force_name then order.force_name = destination_force_name end
  end
  for _, contract in pairs(root.contracts.by_id) do
    if contract.creator_wallet_id == source_wallet_id then contract.creator_wallet_id = destination_wallet_id end
    if contract.assignee_wallet_id == source_wallet_id then contract.assignee_wallet_id = destination_wallet_id end
    if contract.force_name == source_force_name then contract.force_name = destination_force_name end
  end
  for _, player in pairs(root.runtime.players) do
    if player.force_name == source_force_name then player.force_name = destination_force_name end
  end
  local transferable = ledger.get_balance(root.ledger, source_wallet_id)
  if transferable <= 0 then
    return
  end

  ledger.transfer(
    root.ledger,
    source_wallet_id,
    destination_wallet_id,
    transferable,
    "force_merge:" .. source_force_name .. "->" .. destination_force_name
  )
end

function state.player_balance(player_index)
  return ledger.get_balance(state.root().ledger, state.wallet_id_for_player(player_index))
end

function state.account_in_force(account_id, force_name)
  if not force_name then
    return true
  end
  local account_force = state.account_force_name(account_id)
  if not account_force then
    return true
  end
  return account_force == force_name
end

function state.force_wallet_rows(force_name, limit)
  local rows = {}
  if not game then
    return rows
  end

  local ledger_state = state.root().ledger
  for _, force in pairs(game.forces) do
    local wallet_id = force_wallet_id(force.name)
    if wallet_id and (not force_name or force.name == force_name) then
      local balance = ledger.get_balance(ledger_state, wallet_id)
      if force_name or #force.players > 0 or balance > 0 then
        rows[#rows + 1] = {account_id = wallet_id, balance = balance}
      end
    end
  end

  table.sort(rows, function(left, right)
    if left.balance == right.balance then
      return tostring(left.account_id) < tostring(right.account_id)
    end
    return left.balance > right.balance
  end)

  if limit and #rows > limit then
    while #rows > limit do
      table.remove(rows)
    end
  end
  return rows
end

function state.online_player_ids(force_name)
  local ids = {}
  for _, player in pairs(game.connected_players) do
    if not force_name or player.force.name == force_name then
      ids[#ids + 1] = player.index
    end
  end
  table.sort(ids)
  return ids
end

function state.ubi_state(force_name)
  local root = state.root()
  local key = force_name or "_global"
  root.ubi_by_force[key] = ubi.normalize(root.ubi_by_force[key] or {})
  return root.ubi_by_force[key]
end

function state.economy_snapshot(force_name)
  local runtime_state = state.runtime()
  if not force_name then
    runtime_state.economy_snapshot = runtime_state.economy_snapshot or empty_economy_snapshot()
    return runtime_state.economy_snapshot
  end

  runtime_state.economy_snapshots[force_name] = runtime_state.economy_snapshots[force_name] or empty_economy_snapshot()
  return runtime_state.economy_snapshots[force_name]
end

function state.box_force_name(box_id)
  local record = state.runtime().trade_boxes[box_id]
  if record and record.entity and record.entity.valid then
    return record.entity.force.name
  end
  return nil
end

function state.order_wallet_id(order)
  if not order then
    return nil
  end
  return order.buyer_wallet_id or force_wallet_id(order.force_name) or state.wallet_id_for_player(order.buyer_id)
end

function state.contract_creator_wallet_id(contract)
  if not contract then
    return nil
  end
  return contract.creator_wallet_id or force_wallet_id(contract.force_name) or state.wallet_id_for_player(contract.creator_id)
end

function state.contract_assignee_wallet_id(contract)
  if not contract then
    return nil
  end
  if contract.assignee_wallet_id ~= nil then
    return contract.assignee_wallet_id
  end
  if contract.assignee_id ~= nil then
    return state.wallet_id_for_player(contract.assignee_id)
  end
  return nil
end

function state.order_force_name(order)
  if not order then
    return nil
  end
  return order.force_name or state.account_force_name(order.buyer_wallet_id) or state.box_force_name(order.box_id) or state.player_force_name(order.buyer_id)
end

function state.contract_force_name(contract)
  if not contract then
    return nil
  end
  return contract.force_name or state.account_force_name(contract.creator_wallet_id) or state.player_force_name(contract.creator_id)
end

return state
