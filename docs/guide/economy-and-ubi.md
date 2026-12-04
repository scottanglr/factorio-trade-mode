[Back to Guide Contents](README.md)

# Economy And UBI

The mod uses force-shared wallets. Everyone on the same team spends from and earns into one shared wallet. Trade and contracts move existing gold between teams. UBI and Sink Chests add gold.

## Gold Flow

Gold moves through four main activities.

- `Trade box settlements` move gold from the buyer force wallet to the supplier force wallet.
- `Contract payouts` move gold from the contract creator's force wallet to the assignee's force wallet.
- `Sell Chest purchases` transfer gold from the buyer team to the seller team.
- `UBI` injects new gold into force wallets at a shared rate per team with players online.
- `Sink Chests` consume deposited goods and credit the chest owner's team.

## How UBI Works

UBI uses raw ore throughput across all teams over a rolling 60-second window. The mod divides that throughput by the number of teams with players online to calculate one shared gold rate.

The tracked resources are:

- `Iron ore`
- `Copper ore`
- `Coal`
- `Stone`
- `Uranium ore`

Important behavior:

- Every team with a player online is eligible for the base UBI rate and the ore bonus.
- More recent raw ore throughput increases the payout rate.
- Each payout credits the same whole-gold amount to every eligible team wallet, regardless of team size.
- The mod carries fractional gold forward in the shared per-team calculation.

The default base rate is 0 gold per second per online team, with an ore progression multiplier of 0.004. Admins can change both values under **Economy → UBI settings**. Saved rates apply to every team.

## What The Economy Tab Shows

The `Economy` tab gives a player-facing snapshot of the current economy:

- `UBI per team` shows the shared rate.
- `UBI by team` lists each team's online player count, current team rate, and gold credited in the last minute.
- **Compare teams** starts with every team visible. Click team names to hide or restore lines across all graphs. **Show all** resets your selection. Each player has independent filters.
- The graphs compare sales, purchases, UBI, sink payouts and raw ore consumption over five minutes. Each row shows the latest interval, average per interval, peak and total. Teams receiving equal UBI can have overlapping lines.
- Gross income adds sales, UBI and sink payouts. Purchases are shown separately. Contracts and deliveries within one wallet do not count towards these team trade figures.
- Team figures follow the wallet at settlement. The player graph shows up to four individual recipients by current team and includes local deliveries. The ore breakdown is for your team.
- On older saves, newly tracked figures accumulate from the upgrade onwards. Existing UBI history is retained.
- `Top team balances` ranks the five highest team wallet balances across the game.
- `Top earners` and `Top spenders` summarize your team's trade activity.

The last-minute views use a rolling 60-second window.

## Reading The Balance And Leaderboards

- `Top team balances` shows a single wallet total for each ranked team.
- `Top earners` shows who received the most gold recently.
- `Top spenders` shows who spent the most on buy orders recently.

These views are useful for seeing whether the market is active, who is consuming the most, and who is supplying the most.

## What Happens If A Player Runs Out Of Gold

- Trade box settlements fail if the buyer cannot afford the delivery.
- Contract payouts fail if the creator cannot cover the reward.
- Failed trade deliveries are refunded rather than silently accepted.

## Practical Multiplayer Impact

The UBI system means the economy does not depend only on a starting purse. Even if trading slows down, active mining keeps injecting fresh money into the game and helps new or poorer players re-enter the market.

[Back to Guide Contents](README.md)
