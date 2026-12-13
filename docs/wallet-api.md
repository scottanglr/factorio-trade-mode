# Wallet API for Other Mods

Factorio mods can use the `trade-mode-wallet` remote interface to work with the same team gold used by Trade Mode shops, contracts, and UBI. The interface accepts current Factorio force names such as `player`. A player's team is available through `team_for_player`.

Balance lookups are available by default. To allow writes through this API, enable **Allow other mods to change Trade Mode gold** under **Settings → Mod settings → Map**. This setting allows every enabled mod to use the write functions. Journal entries carry the prefix `external:` followed by the caller's reason. Use `your-mod:action` so hosts can recognize the intended source.

| Call | Success response |
| --- | --- |
| `api_version()` | `1` |
| `writes_enabled()` | Boolean showing whether write calls are enabled |
| `team_for_player(player_index)` | `{ok = true, team = force_name}` for an existing player on a trading team |
| `balance(team)` | `{ok = true, balance = gold}` |
| `credit(team, amount, reason)` | `{ok = true, balance = gold}` after adding gold |
| `debit(team, amount, reason)` | `{ok = true, balance = gold}` after removing gold |
| `transfer(from_team, to_team, amount, reason)` | `{ok = true, from_balance, to_balance}` after moving gold between teams |
| `settle_trade(buyer_team, seller_team, amount, reason, buyer_index?, seller_index?)` | `{ok = true, from_balance, to_balance}` after paying the seller and updating the Economy tab |

Payments use positive whole gold up to `9,007,199,254,740,991`. `reason` must contain a non-whitespace character. The `enemy` and `neutral` forces have no trade wallet. Optional player indexes on `settle_trade` attribute spending and earnings to players on their respective teams. A successful `transfer` changes balances only. Use `settle_trade` for a purchase that should count toward both teams' sales and purchases.

Calls that cannot complete return `{ok = false, error = code}`. Possible codes include `game_unavailable`, `writes_disabled`, `invalid_team`, `invalid_player`, `same_team`, `invalid_amount`, `invalid_reason`, `insufficient_funds` and `balance_out_of_range`. Failed payments leave balances and trade totals unchanged. An `insufficient_funds` result also includes the current balance or balances.

Add `"? factorio-trade-mode"` to your mod's `info.json` dependencies for an optional integration. Check for the interface and call it from a runtime event with access to the game. The example below should run once for each completed sale. Your mod manages the goods and handles any payment failure.

```lua
local interface = "trade-mode-wallet"
if remote.interfaces[interface] and remote.call(interface, "api_version") == 1 then
  local payment = remote.call(interface, "settle_trade", buyer_force.name, seller_force.name,
    25, "my-market:sale", buyer_player_index, seller_player_index)
  if payment.ok then
    -- Complete delivery of the goods.
  else
    -- Cancel the sale and surface payment.error to the buyer.
  end
end
```
