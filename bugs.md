# Bug Review Notes

## [P1] Manual withdrawals leave stale tracked counts

File: `trade_mode/runtime/trade.lua:492-510`

`handle_player_fast_transfer` returns immediately when `event.from_player` is false, but Factorio 2.0 documents that this is the entity-to-player transfer path. With the global per-tick sweep removed, taking items out of a trade box no longer reconciles `tracked_item_count`; the next deposit can be ignored or undercounted because `delta` is computed against the stale higher count.

Factorio 2.0 docs checked: `on_player_fast_transferred` includes `from_player`, where `false` means the transfer was from entity to player.

## [P1] Inserter rotation/flips do not wake the queue

File: `trade_mode/runtime/app.lua:594-603`

The dirty queue is only woken for build/remove and order/wallet/manual events. Factorio 2.0 exposes `on_player_rotated_entity` and `on_player_flipped_entity`; without subscribing to those, rotating an existing inserter into a trade box will not queue the active order, and rotating one away can leave budget state stale now that there is no global sweep to rediscover topology changes.

Factorio 2.0 docs checked: `on_player_rotated_entity` and `on_player_flipped_entity` fire when an entity orientation or mirroring actually changes.

## Runtime crash: HUD panel adds children to a frame with flow-only syntax

File: `trade_mode/runtime/gui.lua:312`

Screenshot shows a non-recoverable error on `on_player_created`:

```text
Expected Table or Flow or VerticalFlow or TabbedPane style type but was Frame
stack traceback:
[C]: in function '__newindex'
__factorio-trade-mode__/trade_mode/runtime/gui.lua:312: in function 'ensure_hud_panel'
__factorio-trade-mode__/trade_mode/runtime/gui.lua:454: in function 'refresh_mod_button'
__factorio-trade-mode__/trade_mode/runtime/gui.lua:1967: in function 'refresh_context_panels'
__factorio-trade-mode__/trade_mode/runtime/app.lua:108: in function <.../trade_mode/runtime/app.lua:103>
```

This appears during player creation while refreshing context panels. The likely issue is that `ensure_hud_panel` writes a style property that only exists on table/flow/vertical-flow/tabbed-pane elements, but the element is currently a frame.
