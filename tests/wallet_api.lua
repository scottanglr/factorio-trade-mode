local lib = require("tests.test_lib")
local metrics = require("trade_mode.core.metrics")
local state = require("trade_mode.runtime.state")

local wallet_test = {}
local setting = "trade-mode-enable-wallet-writes"

local function call(method, ...)
  return remote.call("trade-mode-wallet", method, ...)
end

local function trade_total()
  local report = remote.call("factorio-trade-mode", "state_snapshot").reports.trade_money_last_minute
  return tonumber(report:match("value: (%d+)"))
end

local function exercise_wallet()
  local player = game.get_player(1)
  local buyer = player.force.name
  local seller = game.create_force("wallet-test-seller").name
  local reason = "test-market:checkout"
  local starting_balance = call("balance", buyer).balance
  local starting_total = trade_total()
  local root = state.root()
  local second = state.current_second()
  local starting_purchases = metrics.sum_window(root.metrics, "purchases", second, 60, buyer)

  lib.assert_equal(call("api_version"), 1)
  lib.assert_equal(call("team_for_player", player.index).team, buyer)
  lib.assert_equal(call("team_for_player", 4294967295).error, "invalid_player")
  lib.assert_equal(call("balance", "neutral").error, "invalid_team")
  lib.assert_equal(call("balance", "wallet-test-missing-team").error, "invalid_team")
  lib.assert_false(call("writes_enabled"))
  lib.assert_equal(call("credit", buyer, 100, reason).error, "writes_disabled")
  lib.assert_equal(call("debit", buyer, 3, reason).error, "writes_disabled")
  lib.assert_equal(call("transfer", buyer, seller, 20, reason).error, "writes_disabled")
  lib.assert_equal(call("settle_trade", buyer, seller, 20, reason).error, "writes_disabled")
  lib.assert_equal(call("balance", buyer).balance, starting_balance)

  settings.global[setting] = {value = true}
  lib.assert_true(call("writes_enabled"))
  lib.assert_equal(call("credit", "wallet-test-missing-team", 1, reason).error, "invalid_team")
  lib.assert_equal(call("credit", buyer, 0.5, reason).error, "invalid_amount")
  lib.assert_equal(call("credit", buyer, 1, " ").error, "invalid_reason")
  lib.assert_equal(call("credit", buyer, 100, reason).balance, starting_balance + 100)
  lib.assert_equal(call("debit", buyer, 3, reason).balance, starting_balance + 97)
  lib.assert_equal(call("transfer", buyer, seller, 20, reason).to_balance, 20)
  lib.assert_equal(call("transfer", seller, seller, 1, reason).error, "same_team")
  lib.assert_equal(call("settle_trade", buyer, seller, 25, reason, nil, player.index).error, "invalid_player")
  lib.assert_equal(call("settle_trade", seller, buyer, 21, reason).error, "insufficient_funds")
  lib.assert_equal(trade_total(), starting_total)

  local payment = call("settle_trade", buyer, seller, 25, reason, player.index)
  lib.assert_true(payment.ok)
  lib.assert_equal(payment.from_balance, starting_balance + 52)
  lib.assert_equal(payment.to_balance, 45)
  lib.assert_equal(trade_total(), starting_total + 25)
  lib.assert_equal(metrics.sum_window(root.metrics, "purchases", second, 60, buyer), starting_purchases + 25)
  lib.assert_equal(metrics.sum_window(root.metrics, "sales", second, 60, seller), 25)
  lib.assert_equal(root.ledger.journal[#root.ledger.journal].reason, "external:" .. reason)

  local max_gold = 9007199254740991
  lib.assert_equal(call("credit", seller, max_gold - 45, reason).balance, max_gold)
  lib.assert_equal(call("transfer", buyer, seller, 1, reason).error, "balance_out_of_range")
  lib.assert_equal(call("balance", buyer).balance, starting_balance + 52)
  lib.assert_equal(call("debit", seller, max_gold, reason).balance, 0)
  settings.global[setting] = {value = false}
  lib.assert_equal(call("debit", buyer, 1, reason).error, "writes_disabled")
end

function wallet_test.run()
  local original_setting = settings.global[setting].value
  local ok, err = pcall(exercise_wallet)
  settings.global[setting] = {value = original_setting}
  return {ok = ok, error = err}
end

return wallet_test
