local ledger = require("trade_mode.core.ledger")
local metrics = require("trade_mode.core.metrics")
local state = require("trade_mode.runtime.state")
local trade = require("trade_mode.runtime.trade")
local util = require("trade_mode.core.util")

local wallet_api = {}
local max_gold = 9007199254740991

local function failure(code)
  return {ok = false, error = code}
end

local function team_wallet(team)
  if type(team) ~= "string" then return nil end
  local wallet = state.wallet_id_for_force(team)
  if wallet and game.forces[team] then return wallet end
  return nil
end

local function get_player(index)
  if not util.is_positive_integer(index) then return nil end
  -- The engine raises on indexes outside its player range.
  local ok, player = pcall(game.get_player, index)
  if ok then return player end
  return nil
end

local function writes_enabled()
  return settings.global["trade-mode-enable-wallet-writes"].value
end

local function write_error(amount, reason)
  if not game then return "game_unavailable" end
  if not writes_enabled() then return "writes_disabled" end
  if not util.is_positive_integer(amount) or amount > max_gold then return "invalid_amount" end
  if type(reason) ~= "string" or not reason:find("%S") then return "invalid_reason" end
  return nil
end

local function team_for_player(index)
  if not game then return failure("game_unavailable") end
  local player = get_player(index)
  if not player then return failure("invalid_player") end
  local team = player.force.name
  if not team_wallet(team) then return failure("invalid_team") end
  return {ok = true, team = team}
end

local function balance(team)
  if not game then return failure("game_unavailable") end
  local wallet = team_wallet(team)
  if not wallet then return failure("invalid_team") end
  return {ok = true, balance = state.root().ledger.balances[wallet] or 0}
end

local function change_balance(team, amount, reason, add_gold)
  local err = write_error(amount, reason)
  if err then return failure(err) end
  local wallet = team_wallet(team)
  if not wallet then return failure("invalid_team") end

  local accounts = state.root().ledger
  local current_balance = accounts.balances[wallet] or 0
  if current_balance > max_gold then return failure("balance_out_of_range") end
  local journal_reason = "external:" .. reason
  if add_gold then
    if current_balance > max_gold - amount then return failure("balance_out_of_range") end
    local result = ledger.credit(accounts, wallet, amount, journal_reason)
    trade.mark_orders_for_wallet_dirty(wallet)
    return result
  end
  if current_balance < amount then
    return {ok = false, error = "insufficient_funds", balance = current_balance}
  end
  return ledger.debit(accounts, wallet, amount, journal_reason)
end

local function belongs_to_team(index, team)
  if index == nil then return true end
  local player = get_player(index)
  return player ~= nil and player.force.name == team
end

local function transfer(from_team, to_team, amount, reason, sale)
  local err = write_error(amount, reason)
  if err then return failure(err) end
  local source, destination = team_wallet(from_team), team_wallet(to_team)
  if not source or not destination then return failure("invalid_team") end
  if source == destination then return failure("same_team") end
  if sale and (not belongs_to_team(sale.buyer, from_team) or not belongs_to_team(sale.seller, to_team)) then
    return failure("invalid_player")
  end

  local root = state.root()
  local from_balance = root.ledger.balances[source] or 0
  local to_balance = root.ledger.balances[destination] or 0
  if from_balance < amount then
    return {ok = false, error = "insufficient_funds", from_balance = from_balance, to_balance = to_balance}
  end
  if from_balance > max_gold or to_balance > max_gold - amount then return failure("balance_out_of_range") end
  local result = ledger.transfer(root.ledger, source, destination, amount, "external:" .. reason)
  if sale then
    metrics.record_trade(root.metrics, state.current_second(), amount, sale.buyer, sale.seller, from_team, to_team)
  end
  trade.mark_orders_for_wallet_dirty(destination)
  return result
end

function wallet_api.register()
  remote.add_interface("trade-mode-wallet", {
    api_version = function() return 1 end,
    writes_enabled = writes_enabled,
    team_for_player = team_for_player,
    balance = balance,
    credit = function(team, amount, reason) return change_balance(team, amount, reason, true) end,
    debit = function(team, amount, reason) return change_balance(team, amount, reason, false) end,
    transfer = function(from_team, to_team, amount, reason) return transfer(from_team, to_team, amount, reason) end,
    settle_trade = function(buyer_team, seller_team, amount, reason, buyer_index, seller_index)
      return transfer(buyer_team, seller_team, amount, reason, {buyer = buyer_index, seller = seller_index})
    end,
  })
end

return wallet_api
