[Back to Guide Contents](README.md)

# Admin Tools

The mod includes an admin-facing diagnostics layer for checking market health, economy activity, and live gameplay state.

## In-Window Diagnostics

There is no dedicated admin tab.

Admin-relevant live diagnostics are split between:

- The `Market` tab summary shows last-minute trade and UBI for your team, plus the server ore throughput and shared per-team UBI calculation.
- The `Economy` tab compares team income, purchases, UBI, sink payouts and ore consumption. Each viewer can choose which teams appear.

## Slash Commands

These commands require admin privileges:

- `/trade_status`
- `/trade_money_last_minute`
- `/trade_ubi_last_minute`
- `/trade_orders`
- `/trade_contracts`

## What Each Command Is For

- `/trade_status` shows the broadest summary, including UBI, throughput, trade volume, active counts, top payers, top recipients, and top inserter payouts.
- `/trade_money_last_minute` shows recent trade volume only.
- `/trade_ubi_last_minute` shows recent UBI payout only.
- `/trade_orders` shows the current live order snapshot.
- `/trade_contracts` shows the current contract snapshot.

## When To Use GUI Versus Commands

- Use the `Market` and `Economy` tabs when you want live visual diagnostics while playing.
- Use the slash commands when you want a quick text report in chat, logs, or remote administration workflows.

## What Admins Can Learn Quickly

- Whether the economy is active or stalled.
- Whether players are actually using trade boxes.
- Who is spending the most.
- Who is earning the most.
- Which inserters are producing the highest lifetime payouts.
- Whether contracts are piling up or completing normally.

[Back to Guide Contents](README.md)
