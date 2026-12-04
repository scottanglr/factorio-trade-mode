[Back to Guide Contents](README.md)

# Rules And Limitations

This page collects the practical limits and expectations that matter during real play.

## Trade Box Rules

- A trade box can host one current buy order per item type.
- Only `active` orders settle deliveries.
- `Paused` orders remain visible but do not process payouts.
- `Cancelled` orders are removed from the live box slot.
- The box inventory is filtered to the normal-quality version of the ordered item while an order exists, including when Space Age is enabled.
- In Space Age, build trade boxes on planets. Trade boxes follow the same placement rules as steel chests.

## Delivery Rules

- Players only get paid when the mod can attribute the delivery to a real supplier.
- Manual delivery and automated delivery are both supported.
- Inserters use the first offer from the trade box they face as their minimum price. Offers at or above that price trade automatically.
- Offers below the minimum pause new deliveries until the supplier clicks **Accept new price** or the buyer raises the price back to the minimum.
- In-flight inserter deliveries settle at their locked pickup price.
- If a delivery cannot be attributed safely, the mod refuses to pay blindly.
- Failed settlements refund or spill the items instead of letting them disappear unpaid.

## Contract Rules

- The creator cannot assign their own contract to themselves.
- Only the current assignee can unassign themselves.
- Only the creator can pay the contract.
- A contract must be assigned before it can be paid.
- A completed contract is final.

## Economy Rules

- Trade orders and contracts draw from the same gold balance system.
- In team play, each force shares one wallet across all members.
- Cross-force trade is allowed; settlement moves value between those force wallets.
- A team receives UBI while at least one of its players is online.
- Economy and recent-activity views use rolling 60-second windows.

## Map Tag Limitation

- Teams share the same set of active trade box listings on their maps as they chart each box's location.
- The mod cannot make chart-tag visibility personal to each player without leaving Factorio's normal chart-tag model.

## Current Scope Of The Mod

The mod is centered on:

- Buy orders
- Contract rewards
- UBI-driven currency injection
- Inserter-aware delivery tracking

It is not trying to be a full stock exchange, auction house, or train-scheduler replacement. The focus is readable multiplayer trade with strong automation support.

[Back to Guide Contents](README.md)
