[Back to Guide Contents](README.md)

# Settings And Controls

The mod keeps its control surface intentionally small. Most interaction happens through the main market window and contextual side panels.

## Main Entry Points

You can open the main market window through:

- The `Economy` button in the bottom-left HUD panel.
- The `Trade Market` shortcut in the shortcut bar.
- The `Toggle Trade Market` control, which can be bound as a hotkey in Factorio controls.

## Contextual Panels

Open a chest or inserter to use its trade controls.

- Opening a `Trade Box` shows the `Trade order` side panel.
- Opening a `Sell Chest` shows its price list and stock. Purchases and withdrawals require reaching the chest.
- Opening an inserter shows its offers and limits. Use **Set filter** for deliveries or **Set filter and accept** for purchases.

This keeps most of the mod's UI close to the entity you are working with.

## Runtime Setting

- **Show Trade Box Chart Tags** displays chests with active buy orders on every team's map where charted.
- **Sink payout as a fraction of RRP** sets the server-wide payout for goods consumed by Sink Chests. It defaults to 0.1 (10% of RRP). A value of 0 pauses consumption.

## Important Setting Scope

`Show Trade Box Chart Tags` is a `runtime-global` setting.

That means:

- It applies to all teams in the game.
- It is not a personal preference per player.
- Admin docs call this out explicitly because it matches how Factorio chart tags work.

## UI Behavior Worth Knowing

- The main market window remembers the selected main tab per player.
- The market filter updates the listing live as you type.
- Contract drafting fields persist while the window stays open.
- Trade-box and contract feedback is shown inline in the relevant panel.

[Back to Guide Contents](README.md)
