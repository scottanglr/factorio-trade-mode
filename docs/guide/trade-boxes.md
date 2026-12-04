[Back to Guide Contents](README.md)

# Trade Boxes And Buy Orders

Each Trade Box can host one buy order per item type, with its own price and status.

## What A Trade Box Does

- Buys listed items at their respective prices.
- Reserves inventory slots for each requested item.
- Pays suppliers automatically when valid deliveries arrive.
- Exposes a map tag for active orders when chart tags are enabled.
- Sends a one-time notification to the order creator when the first valid supplier starts filling that order.

## Creating Or Updating An Order

Open the trade box in person or from remote view to show its trade panel. The panel lets you:

- Choose the item.
- Enter the price.
- Use the generated suggested price.
- Save the order.

Saving an existing order updates it in place. Saving a new order creates a new live order for that box.
Use **Add item** to create another order and click a listing to edit, pause, or cancel it.

## Sell Chests

Craft and place a **Sell Chest**, choose an item, and click **List item**. Enter a quantity and click **Stock**, or feed goods into it with an inserter. Click **Edit** on a listing to change its price.

In the Market, **Buy goods** groups shops by item and shows the cheapest stocked offer first. **Supply orders** shows the highest active offer first for each item. Click a charted location to view the chest on the map.

Open a shop within reach, choose a quantity and check the total on the purchase button. **Max** fills in the largest quantity your team can afford that fits in your inventory and is in stock. Click **Buy** to transfer the goods and gold.

Open a buyer's inserter and click **Set filter and accept** on each item it should buy. The current price becomes that item's maximum. Lower prices apply automatically. For a higher price, click **Accept price**. Use **Stop** to clear an item's approval. The shop lists normal-quality goods. The owning team can take its own stock for free and can mine the chest once it is empty.

## Sink Chests

Choose an item in **Check payout** to preview its value for one item or a full stack, rounded down to whole gold. Put goods into a **Sink Chest** by hand or with an inserter. The chest consumes goods with a suggested price and credits its team at one third of RRP by default. Fractional gold carries forward per team. Items without a suggested price stay in the chest. Admins can change the payout under per-map mod settings.

Suggested prices include ingredient value and a recipe-energy surcharge derived from coal value.

## Order States

- `Active`: the box will accept delivery and attempt settlement.
- `Paused`: the order stays listed, but it does not settle deliveries.
- `Cancelled`: the order is removed from the box's live slot and from the current market listing.

## What Suppliers See In Practice

When a player or inserter delivers the requested item into an active trade box:

1. The mod attributes the delivery to a supplier.
2. It checks whether the buyer can afford the full delivery.
3. It transfers gold from the buyer to the supplier.
4. It records trade statistics and last-trade information.
5. If this is the first successful fill for that order, the order creator is notified and the supplier name is included.

Cross-force trading is supported. Orders can be supplied by players from other teams, and settlements move money between force wallets.

## Manual Deliveries

Manual deliveries include:

- Dropping items directly into the trade box.
- Fast-transferring items into the trade box.

If the delivery can be matched to the player who inserted the items, that player gets paid immediately.

## Automated Deliveries

Automated deliveries are built around nearby inserters feeding the box.

- The mod tracks inserters around the box.
- An inserter facing the box automatically takes its current offer as its minimum, or takes its first offer if the box has no buy order yet.
- It tries to identify which inserter supplied the incoming stack.
- The inserter owner receives the payout when the delivery settles.
- The inserter can also accumulate lifetime payout stats.

### Accepting A Changed Offer

Offers at or above the accepted minimum trade automatically at the current price. If an offer drops below the minimum, open the inserter in person or from remote view and click **Accept new price** to set the lower minimum and resume deliveries. A stack already in flight keeps its locked price.

## Affordability Protection

The mod tries to stop automated over-delivery before it happens:

- Nearby inserters are capped to the affordable pickup size while an order is active.
- Stack-capable inserters can move a full natural stack when the buyer can afford it, or only the affordable portion when they cannot.
- If the buyer's wallet cannot afford even the next unit at the current order price, the inserter can be disabled by script.
- If the buyer cannot afford a delivery that still arrives, the items are refunded instead of being silently consumed.

## Price Locking During Delivery

To prevent buyer-side mid-delivery price tampering:

- Inserter deliveries lock the unit price when the mod observes the stack on the arm.
- Settlement for that delivery uses the locked unit price.
- New deliveries use the current offer when it meets the inserter's accepted minimum.

## Refund Behavior

When settlement fails, the mod does not keep the items without paying:

- Manual deliveries are returned to the player when possible.
- Inserter deliveries are returned toward the source inventory when possible.
- If the source cannot be restored cleanly, the items are spilled into the world.

## Trade Box Panel Information

The side panel shows:

- Suggested price for the selected item.
- Current order status.
- Number of matching items stored in the box.
- Last trade time.
- Lifetime traded value for the order.

## Map Tags

Active orders can appear as chart tags on the map:

- The tag shows the requested item and the unit price.
- Each team can see active orders from any team once it charts the box's location.
- Only active orders get tags.
- Paused or cancelled orders do not stay tagged.
- Chart-tag visibility is controlled by a runtime-global setting.

[Back to Guide Contents](README.md)
