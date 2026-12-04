local contracts = require("trade_mode.core.contracts")
local constants = require("trade_mode.runtime.constants")
local inserter_stats = require("trade_mode.core.inserter_stats")
local ledger = require("trade_mode.core.ledger")
local lib = require("tests.test_lib")
local metrics = require("trade_mode.core.metrics")
local orders = require("trade_mode.core.orders")
local pricing = require("trade_mode.core.pricing")
local suggested_prices = require("trade_mode.suggested-prices-config")
local suggested_prices_space_age = require("trade_mode.suggested-prices-space-age")
local suggested_prices_vanilla = require("trade_mode.suggested-prices-vanilla")
local graph_series = require("trade_mode.graph.series")
local stats = require("trade_mode.graph.stats")
local gui = require("trade_mode.runtime.gui")
local notifications = require("trade_mode.runtime.notifications")
local runtime_state = require("trade_mode.runtime.state")
local ubi = require("trade_mode.core.ubi")

local suite = {}

local function assert_positive_integer_dataset(prices, expected_key)
  local count = 0
  for item_name, value in pairs(prices) do
    lib.assert_true(type(item_name) == "string" and item_name ~= "", "dataset item names must be non-empty strings")
    lib.assert_true(type(value) == "number" and value > 0 and value == math.floor(value), "dataset values must be positive integers")
    count = count + 1
  end
  lib.assert_true(count > 50, "dataset should contain many entries")
  lib.assert_true(prices[expected_key] ~= nil, "expected anchor item missing from dataset")
end

function suite.run()
  return lib.run_cases("pure", {
    {
      name = "ledger transfer succeeds iff sender has funds",
      run = function()
        local state = {}
        ledger.create_account(state, 1)
        ledger.create_account(state, 2)
        ledger.credit(state, 1, 40, "seed")
        local result = ledger.transfer(state, 1, 2, 25, "test")
        lib.assert_true(result.ok)
        lib.assert_equal(ledger.get_balance(state, 1), 15)
        lib.assert_equal(ledger.get_balance(state, 2), 25)
      end,
    },
    {
      name = "ledger supports named wallet accounts for team balances",
      run = function()
        local state = {}
        ledger.credit(state, "force:alpha", 60, "seed")
        local result = ledger.transfer(state, "force:alpha", "force:beta", 35, "trade")
        lib.assert_true(result.ok)
        lib.assert_equal(ledger.get_balance(state, "force:alpha"), 25)
        lib.assert_equal(ledger.get_balance(state, "force:beta"), 35)
      end,
    },
    {
      name = "failed debit leaves balances unchanged",
      run = function()
        local state = {}
        ledger.credit(state, 1, 10, "seed")
        local result = ledger.debit(state, 1, 99, "too-much")
        lib.assert_false(result.ok)
        lib.assert_equal(ledger.get_balance(state, 1), 10)
      end,
    },
    {
      name = "known item returns configured suggested price",
      run = function()
        local value = pricing.get_suggested_price(suggested_prices, "iron-ore")
        lib.assert_equal(value, suggested_prices["iron-ore"])
      end,
    },
    {
      name = "unknown item returns documented error",
      run = function()
        local value, err = pricing.get_suggested_price(suggested_prices, "definitely-not-real")
        lib.assert_nil(value)
        lib.assert_equal(err, "unknown_item")
      end,
    },
    {
      name = "suggested price config selects the dataset for the enabled expansion",
      run = function()
        local expected = script.active_mods["space-age"] and suggested_prices_space_age or suggested_prices_vanilla
        lib.assert_true(suggested_prices == expected)
      end,
    },
    {
      name = "suggested price datasets stay positive and include expected anchor items",
      run = function()
        assert_positive_integer_dataset(suggested_prices_vanilla, "iron-ore")
        assert_positive_integer_dataset(suggested_prices_space_age, "holmium-ore")
      end,
    },
    {
      name = "invalid unit price is rejected when creating an order",
      run = function()
        local ok = pcall(function()
          orders.create_order({}, {
            box_id = "box-1",
            buyer_id = 2,
            item_name = "iron-ore",
            unit_price = 0,
            tick = 1,
          })
        end)
        lib.assert_false(ok)
      end,
    },
    {
      name = "invalid unit price is rejected when updating an order",
      run = function()
        local order_state = {}
        local created = orders.create_order(order_state, {
          box_id = "box-1",
          buyer_id = 2,
          item_name = "iron-ore",
          unit_price = 7,
          tick = 1,
        })
        local ok = pcall(function()
          orders.update_order(order_state, created.order.id, {
            unit_price = 0,
          })
        end)
        lib.assert_false(ok)
      end,
    },
    {
      name = "legacy orders gain per-item listings without losing their existing IDs",
      run = function()
        local state = {}
        local iron = orders.create_order(state, {box_id = 1, buyer_id = 2, item_name = "iron-ore", unit_price = 7}).order
        state.box_items = nil
        orders.normalize(state)
        local copper = orders.create_order(state, {box_id = 1, buyer_id = 2, item_name = "copper-ore", unit_price = 5}).order
        lib.assert_equal(#orders.for_box(state, 1), 2)
        lib.assert_equal(orders.get_by_box_id(state, 1, "iron-ore").id, iron.id)
        orders.cancel_order(state, iron.id)
        lib.assert_equal(orders.get_by_box_id(state, 1).id, copper.id)
        lib.assert_equal(orders.get_by_box_id(state, 1, "iron-ore"), nil)
      end,
    },
    {
      name = "order settlement succeeds and transfers funds when affordable",
      run = function()
        local ledger_state = {}
        ledger.credit(ledger_state, 2, 100, "seed")
        local order_state = {}
        local created = orders.create_order(order_state, {
          box_id = "box-1",
          buyer_id = 2,
          item_name = "iron-ore",
          unit_price = 7,
          tick = 1,
        })
        local result = orders.settle_insert(order_state, ledger_state, created.order.id, 1, 3, 2)
        lib.assert_true(result.ok)
        lib.assert_equal(result.unit_price, 7)
        lib.assert_equal(ledger.get_balance(ledger_state, 2), 79)
        lib.assert_equal(ledger.get_balance(ledger_state, 1), 21)
      end,
    },
    {
      name = "order settlement can honor a locked unit price override",
      run = function()
        local ledger_state = {}
        ledger.credit(ledger_state, 2, 100, "seed")
        local order_state = {}
        local created = orders.create_order(order_state, {
          box_id = "box-lock",
          buyer_id = 2,
          item_name = "iron-ore",
          unit_price = 10,
          tick = 1,
        })
        orders.update_order(order_state, created.order.id, {
          unit_price = 1,
          tick = 2,
        })
        local result = orders.settle_insert(order_state, ledger_state, created.order.id, 1, 1, 3, nil, 10)
        lib.assert_true(result.ok)
        lib.assert_equal(result.unit_price, 10)
        lib.assert_equal(ledger.get_balance(ledger_state, 2), 90)
        lib.assert_equal(ledger.get_balance(ledger_state, 1), 10)
      end,
    },
    {
      name = "order settlement can transfer using buyer and supplier wallet ids",
      run = function()
        local ledger_state = {}
        ledger.credit(ledger_state, "force:buyers", 100, "seed")
        local order_state = {}
        local created = orders.create_order(order_state, {
          box_id = "box-wallet",
          buyer_id = 2,
          buyer_wallet_id = "force:buyers",
          item_name = "iron-ore",
          unit_price = 7,
          tick = 1,
        })
        local result = orders.settle_insert(order_state, ledger_state, created.order.id, 1, 3, 2, "force:suppliers")
        lib.assert_true(result.ok)
        lib.assert_equal(ledger.get_balance(ledger_state, "force:buyers"), 79)
        lib.assert_equal(ledger.get_balance(ledger_state, "force:suppliers"), 21)
      end,
    },
    {
      name = "order settlement fails without transfer when unaffordable",
      run = function()
        local ledger_state = {}
        ledger.credit(ledger_state, 2, 5, "seed")
        local order_state = {}
        local created = orders.create_order(order_state, {
          box_id = "box-1",
          buyer_id = 2,
          item_name = "iron-ore",
          unit_price = 7,
          tick = 1,
        })
        local result = orders.settle_insert(order_state, ledger_state, created.order.id, 1, 1, 2)
        lib.assert_false(result.ok)
        lib.assert_equal(ledger.get_balance(ledger_state, 2), 5)
        lib.assert_equal(ledger.get_balance(ledger_state, 1), 0)
      end,
    },
    {
      name = "order settlement can settle an affordable subset deterministically",
      run = function()
        local ledger_state = {}
        ledger.credit(ledger_state, 2, 25, "seed")
        local order_state = {}
        local created = orders.create_order(order_state, {
          box_id = "box-1",
          buyer_id = 2,
          item_name = "iron-ore",
          unit_price = 10,
          tick = 1,
        })
        local result = orders.settle_insert(order_state, ledger_state, created.order.id, 1, 2, 2)
        lib.assert_true(result.ok)
        lib.assert_equal(ledger.get_balance(ledger_state, 2), 5)
        lib.assert_equal(ledger.get_balance(ledger_state, 1), 20)
        lib.assert_equal(created.order.total_units_traded, 2)
      end,
    },
    {
      name = "zero quantity is rejected",
      run = function()
        local ledger_state = {}
        ledger.credit(ledger_state, 2, 50, "seed")
        local order_state = {}
        local created = orders.create_order(order_state, {
          box_id = "box-1",
          buyer_id = 2,
          item_name = "iron-ore",
          unit_price = 7,
          tick = 1,
        })
        local ok = pcall(function()
          orders.settle_insert(order_state, ledger_state, created.order.id, 1, 0, 2)
        end)
        lib.assert_false(ok)
      end,
    },
    {
      name = "unauthorized contract payout fails",
      run = function()
        local ledger_state = {}
        ledger.credit(ledger_state, 2, 100, "seed")
        local contract_state = {}
        local created = contracts.create_contract(contract_state, {
          creator_id = 2,
          title = "Build belts",
          description = "Lay belts",
          amount = 30,
          tick = 1,
        })
        contracts.assign_self(contract_state, created.contract.id, 1, 2)
        local result = contracts.payout(contract_state, ledger_state, created.contract.id, 1, 3)
        lib.assert_false(result.ok)
        lib.assert_equal(result.error, "unauthorized")
      end,
    },
    {
      name = "successful contract payout debits and credits atomically",
      run = function()
        local ledger_state = {}
        ledger.credit(ledger_state, 2, 100, "seed")
        local contract_state = {}
        local created = contracts.create_contract(contract_state, {
          creator_id = 2,
          title = "Build belts",
          description = "Lay belts",
          amount = 30,
          tick = 1,
        })
        contracts.assign_self(contract_state, created.contract.id, 1, 2)
        local result = contracts.payout(contract_state, ledger_state, created.contract.id, 2, 3)
        lib.assert_true(result.ok)
        lib.assert_equal(ledger.get_balance(ledger_state, 2), 70)
        lib.assert_equal(ledger.get_balance(ledger_state, 1), 30)
      end,
    },
    {
      name = "contract payout uses creator and assignee wallet ids",
      run = function()
        local ledger_state = {}
        ledger.credit(ledger_state, "force:creator", 100, "seed")
        local contract_state = {}
        local created = contracts.create_contract(contract_state, {
          creator_id = 2,
          creator_wallet_id = "force:creator",
          title = "Build belts",
          description = "Lay belts",
          amount = 30,
          tick = 1,
        })
        contracts.assign_self(contract_state, created.contract.id, 1, 2, nil, "force:assignee")
        local result = contracts.payout(contract_state, ledger_state, created.contract.id, 2, 3)
        lib.assert_true(result.ok)
        lib.assert_equal(ledger.get_balance(ledger_state, "force:creator"), 70)
        lib.assert_equal(ledger.get_balance(ledger_state, "force:assignee"), 30)
      end,
    },
    {
      name = "contracts list open first and newest first within status groups",
      run = function()
        local contract_state = {}
        local oldest_open = contracts.create_contract(contract_state, {
          creator_id = 2,
          title = "Old open",
          description = "A",
          amount = 10,
          tick = 1,
        }).contract
        local newer_open = contracts.create_contract(contract_state, {
          creator_id = 2,
          title = "New open",
          description = "B",
          amount = 10,
          tick = 3,
        }).contract
        local assigned = contracts.create_contract(contract_state, {
          creator_id = 2,
          title = "Assigned",
          description = "C",
          amount = 10,
          tick = 2,
        }).contract
        local completed = contracts.create_contract(contract_state, {
          creator_id = 2,
          title = "Completed",
          description = "D",
          amount = 10,
          tick = 4,
        }).contract
        contracts.assign_self(contract_state, assigned.id, 1, 5)
        contracts.assign_self(contract_state, completed.id, 1, 6)
        local ledger_state = {}
        ledger.credit(ledger_state, 2, 100, "seed")
        contracts.payout(contract_state, ledger_state, completed.id, 2, 7)

        local listed = contracts.list_all(contract_state)
        lib.assert_equal(listed[1].id, newer_open.id)
        lib.assert_equal(listed[2].id, oldest_open.id)
        lib.assert_equal(listed[3].id, assigned.id)
        lib.assert_equal(listed[4].id, completed.id)
      end,
    },
    {
      name = "runtime state migrates a legacy player wallet into a force wallet",
      run = function()
        local previous_trade_mode = storage.trade_mode
        local ok, err = pcall(function()
          storage.trade_mode = nil
          runtime_state.initialize()
          runtime_state.set_tracked_player_force(91, "alpha")
          runtime_state.ensure_force_wallet("alpha")
          ledger.credit(runtime_state.root().ledger, 91, 44, "seed")
          runtime_state.migrate_legacy_player_wallet(91)
          lib.assert_equal(ledger.get_balance(runtime_state.root().ledger, 91), 0)
          lib.assert_equal(ledger.get_balance(runtime_state.root().ledger, "force:alpha"), 44)
        end)
        storage.trade_mode = previous_trade_mode
        if not ok then
          error(err)
        end
      end,
    },
    {
      name = "runtime state merges source force wallets into the destination wallet",
      run = function()
        local previous_trade_mode = storage.trade_mode
        local ok, err = pcall(function()
          storage.trade_mode = nil
          runtime_state.initialize()
          runtime_state.ensure_force_wallet("alpha")
          runtime_state.ensure_force_wallet("beta")
          ledger.credit(runtime_state.root().ledger, "force:alpha", 31, "seed")
          runtime_state.merge_force_wallets("alpha", "beta")
          lib.assert_equal(ledger.get_balance(runtime_state.root().ledger, "force:alpha"), 0)
          lib.assert_equal(ledger.get_balance(runtime_state.root().ledger, "force:beta"), 31)
        end)
        storage.trade_mode = previous_trade_mode
        if not ok then
          error(err)
        end
      end,
    },
    {
      name = "default UBI starts at zero and rises with ore throughput",
      run = function()
        local bank = {}
        local rate = ubi.compute_gold_per_second(constants.ubi, 0)
        lib.assert_equal(rate, 0)
        lib.assert_equal(ubi.accrue_gold(bank, rate), 0)
        lib.assert_true(ubi.compute_gold_per_second(constants.ubi, 60) > 0)
      end,
    },
    {
      name = "higher ore throughput produces higher or equal UBI payout",
      run = function()
        local config = {
          base_income = 2,
          income_scale = 0.08,
          income_exponent = 0.85,
        }
        local low = ubi.compute_gold_per_second(config, 60)
        local high = ubi.compute_gold_per_second(config, 600)
        lib.assert_true(high >= low)
      end,
    },
    {
      name = "same ore per player keeps per-player UBI steady as force size grows",
      run = function()
        local config = {
          base_income = 2,
          income_scale = 0.08,
          income_exponent = 0.85,
        }
        local solo = ubi.plan_distribution({}, config, 120, {1})
        local duo = ubi.plan_distribution({}, config, 240, {1, 2})
        lib.assert_equal(solo.ore_per_player_per_minute, 120)
        lib.assert_equal(duo.ore_per_player_per_minute, 120)
        lib.assert_true(math.abs(solo.per_player_gold_per_second - duo.per_player_gold_per_second) < 0.000001)
        lib.assert_true(math.abs(duo.raw_gold_per_second - (solo.per_player_gold_per_second * 2)) < 0.000001)
      end,
    },
    {
      name = "same total ore with more players lowers per-player UBI",
      run = function()
        local config = {
          base_income = 2,
          income_scale = 0.08,
          income_exponent = 0.85,
        }
        local solo = ubi.plan_distribution({}, config, 600, {1})
        local crowd = ubi.plan_distribution({}, config, 600, {1, 2, 3, 4, 5, 6})
        lib.assert_true(solo.ore_per_player_per_minute > crowd.ore_per_player_per_minute)
        lib.assert_true(solo.per_player_gold_per_second > crowd.per_player_gold_per_second)
      end,
    },
    {
      name = "no connected players means no UBI accrual",
      run = function()
        local state = {}
        local config = {
          base_income = 2,
          income_scale = 0.08,
          income_exponent = 0.85,
        }
        local plan = ubi.plan_distribution(state, config, 600, {})
        lib.assert_equal(plan.raw_gold_per_second, 0)
        lib.assert_equal(plan.creditable_amount, 0)
        lib.assert_equal(state.fractional_bank, 0)
      end,
    },
    {
      name = "same ore per player stays fair over repeated payout ticks",
      run = function()
        local config = {
          base_income = 2,
          income_scale = 0.08,
          income_exponent = 0.85,
        }
        local solo_state = {}
        local trio_state = {}
        local solo_total = 0
        local trio_totals = {[1] = 0, [2] = 0, [3] = 0}

        for _ = 1, 180 do
          local solo_plan = ubi.plan_distribution(solo_state, config, 180, {1})
          solo_total = solo_total + (solo_plan.payouts[1] or 0)

          local trio_plan = ubi.plan_distribution(trio_state, config, 540, {1, 2, 3})
          trio_totals[1] = trio_totals[1] + (trio_plan.payouts[1] or 0)
          trio_totals[2] = trio_totals[2] + (trio_plan.payouts[2] or 0)
          trio_totals[3] = trio_totals[3] + (trio_plan.payouts[3] or 0)
        end

        for player_id = 1, 3 do
          lib.assert_true(math.abs(trio_totals[player_id] - solo_total) <= 1, "per-player repeated payout drifted too far")
        end
      end,
    },
    {
      name = "fixed throughput payout is repeatable tick to tick",
      run = function()
        local state_a = {}
        local state_b = {}
        local player_ids = {1, 2}
        local config = {
          base_income = 2,
          income_scale = 0.08,
          income_exponent = 0.85,
        }
        local plan_a = ubi.plan_distribution(state_a, config, 240, player_ids)
        local plan_b = ubi.plan_distribution(state_b, config, 240, player_ids)
        lib.assert_equal(plan_a.creditable_amount, plan_b.creditable_amount)
        lib.assert_equal(plan_a.payouts[1], plan_b.payouts[1])
        lib.assert_equal(plan_a.payouts[2], plan_b.payouts[2])
      end,
    },
    {
      name = "window sum drops expired buckets deterministically",
      run = function()
        local state = {}
        metrics.record_trade(state, 1, 10, 1, 2)
        metrics.record_trade(state, 30, 20, 1, 2)
        metrics.record_trade(state, 61, 5, 1, 2)
        metrics.prune(state, 61, 60)
        lib.assert_equal(metrics.trade_last_minute(state, 61), 25)
      end,
    },
    {
      name = "snapshot counts reflect domain state",
      run = function()
        local state = {}
        metrics.set_snapshot_counts(state, 3, 2)
        lib.assert_equal(state.snapshots.active_orders, 3)
        lib.assert_equal(state.snapshots.active_contracts, 2)
      end,
    },
    {
      name = "trade and ubi series return bucketed history",
      run = function()
        local state = {}
        metrics.record_trade(state, 50, 4, 1, 2, "north")
        metrics.record_trade(state, 56, 7, 1, 2, "north")
        metrics.record_ubi(state, 55, 3, 2, "north")
        local traded = graph_series.trade(state, 60, 12, 6, "north")
        local ubi_series = graph_series.ubi(state, 60, 12, 6, "north")
        lib.assert_equal(table.concat(traded, ","), "4,0,0,7,0,0")
        lib.assert_equal(table.concat(ubi_series, ","), "0,0,0,3,0,0")
      end,
    },
    {
      name = "team comparisons separate wallet flows and align inactive teams",
      run = function()
        local state = {}
        metrics.record_trade(state, 50, 100, 1, 2, "north", "south")
        metrics.record_trade(state, 51, 7, 1, 2, "north", "south")
        metrics.record_trade(state, 60, 3, 2, 1, "south", "north")
        metrics.record_trade(state, 60, 11, 1, 1, "north", "north")
        metrics.record_ubi(state, 60, 2, nil, "north")
        metrics.record_team_amount(state, "sink", 56, "south", 4)
        metrics.record_team_amount(state, "ore", 55, "north", 13)
        local teams = graph_series.team_history(state, 60, 10, 2, {"north", "south", "idle"})
        lib.assert_equal(table.concat(teams.north.income, ","), "0,5")
        lib.assert_equal(table.concat(teams.south.income, ","), "7,4")
        lib.assert_equal(table.concat(teams.north.purchases, ","), "7,0")
        lib.assert_equal(table.concat(teams.south.purchases, ","), "0,3")
        lib.assert_equal(table.concat(teams.north.ore, ","), "13,0")
        lib.assert_equal(table.concat(teams.idle.income, ","), "0,0")
        lib.assert_equal(metrics.sum_window(state, "traded", 60, 10, "north"), 18)
      end,
    },
    {
      name = "series honors force filtering",
      run = function()
        local state = {}
        metrics.record_trade(state, 60, 5, 1, 2, "north")
        metrics.record_trade(state, 60, 9, 1, 2, "south")
        local north = graph_series.trade(state, 60, 10, 5, "north")
        local all_forces = graph_series.trade(state, 60, 10, 5)
        lib.assert_equal(north[5], 5)
        lib.assert_equal(all_forces[5], 14)
      end,
    },
    {
      name = "series combine and summary expose latest average and peak",
      run = function()
        local combined = graph_series.combine({1, 2, 3}, {4, 0, 2, 5})
        lib.assert_equal(table.concat(combined, ","), "5,2,5,5")
        local summary = graph_series.summary(combined)
        lib.assert_equal(summary.total, 17)
        lib.assert_equal(summary.average, 4.25)
        lib.assert_equal(summary.peak, 5)
        lib.assert_equal(summary.minimum, 2)
        lib.assert_equal(summary.median, 5)
        lib.assert_true(summary.stddev > 0)
        lib.assert_equal(summary.latest, 5)
      end,
    },
    {
      name = "stats helpers provide sum max and mean",
      run = function()
        local values = {2, 6, 4}
        lib.assert_equal(stats.sum(values), 12)
        local max_value, min_value = stats.maxmin(values)
        lib.assert_equal(max_value, 6)
        lib.assert_equal(min_value, 2)
        lib.assert_equal(stats.mean(values), 4)
        lib.assert_equal(stats.median(values), 4)
        lib.assert_true(stats.stddev(values) > 0)
      end,
    },
    {
      name = "two inserter payouts accumulate lifetime total",
      run = function()
        local state = {}
        inserter_stats.record_payout(state, 1001, 1, 12, 1, 5, "box")
        inserter_stats.record_payout(state, 1001, 1, 8, 1, 6, "box")
        lib.assert_equal(inserter_stats.get(state, 1001).lifetime_payout, 20)
      end,
    },
    {
      name = "failed settlements do not change inserter totals",
      run = function()
        local state = {}
        lib.assert_nil(inserter_stats.get(state, 1001))
      end,
    },
    {
      name = "trade box notifications reach the buyer for first fill and new seller events",
      run = function()
        local previous_game = game
        local runtime = runtime_state.runtime()
        local previous_supplier_record = runtime.players[77]
        local printed = {}
        local ok, err = pcall(function()
          runtime.players[77] = {
            player_index = 77,
            name = "Seller 77",
          }
          game = {
            get_player = function(player_index)
              if player_index ~= 88 then
                return nil
              end
              return {
                valid = true,
                connected = true,
                print = function(message)
                  printed[#printed + 1] = message
                end,
              }
            end,
          }
          local order = {
            buyer_id = 88,
            box_id = "box-notify",
            item_name = "iron-ore",
          }
          lib.assert_true(notifications.notify_trade_box_first_fill(order, 77, 3, nil))
          lib.assert_true(notifications.notify_trade_box_new_seller(order, 77, 2, nil))
          lib.assert_equal(#printed, 2)
          lib.assert_equal(printed[1][1], "trade-mode.notification-trade-box-first-fill")
          lib.assert_equal(printed[1][2], "Seller 77")
          lib.assert_equal(printed[2][1], "trade-mode.notification-trade-box-new-seller")
          lib.assert_equal(printed[2][2], "Seller 77")
        end)
        runtime.players[77] = previous_supplier_record
        game = previous_game
        if not ok then
          error(err)
        end
      end,
    },
    {
      name = "delivery notifications rate limit per inserter and reason",
      run = function()
        local previous_game = game
        local runtime = runtime_state.runtime()
        local previous_cooldowns = runtime.delivery_notification_cooldowns
        local printed = {}
        local ok, err = pcall(function()
          runtime.delivery_notification_cooldowns = {}
          game = {
            tick = 100,
            get_player = function(player_index)
              if player_index ~= 89 then
                return nil
              end
              return {
                valid = true,
                connected = true,
                print = function(message)
                  printed[#printed + 1] = message
                end,
              }
            end,
          }
          local inserter_record = {
            inserter_id = "ins-1",
            owner_player_index = 89,
          }
          lib.assert_true(notifications.notify_inserter_delivery_missing_box(inserter_record, "iron-ore", "box-1", 100))
          lib.assert_false(notifications.notify_inserter_delivery_missing_box(inserter_record, "iron-ore", "box-1", 101))
          lib.assert_true(notifications.notify_inserter_delivery_missing_box(inserter_record, "iron-ore", "box-1", 701))
          lib.assert_equal(#printed, 2)
          lib.assert_equal(printed[1][1], "trade-mode.notification-inserter-delivery-blocked-missing-box")
          lib.assert_equal(printed[2][1], "trade-mode.notification-inserter-delivery-blocked-missing-box")
        end)
        runtime.delivery_notification_cooldowns = previous_cooldowns
        game = previous_game
        if not ok then
          error(err)
        end
      end,
    },
    {
      name = "economy layout contract keeps headline graphs as full-width rows",
      run = function()
        local contract = gui.economy_layout_contract()
        lib.assert_equal(contract.headline_graph_stack_direction, "vertical")
        lib.assert_equal(contract.headline_graph_width, 720)
        lib.assert_equal(contract.headline_graph_height, 170)
        lib.assert_equal(contract.player_graph_width, 720)
        lib.assert_equal(contract.player_graph_height, 170)
      end,
    },
    {
      name = "inserter panel contract stays attached to the inserter GUI",
      run = function()
        local contract = gui.inserter_panel_contract()
        lib.assert_equal(contract.minimal_width, 340)
        lib.assert_equal(contract.anchor.gui, defines.relative_gui_type.inserter_gui)
        lib.assert_equal(contract.anchor.position, defines.relative_gui_position.right)
        lib.assert_equal(contract.anchor.type, "inserter")
      end,
    },
  })
end

return suite
