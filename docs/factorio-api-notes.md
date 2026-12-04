# Factorio API Research Notes

This document captures the official API/runtime references used for every Factorio-connected part of the mod before adapter code was written.

## Source References

- Runtime events: [Events](https://lua-api.factorio.com/latest/events.html)
- Runtime bootstrap and nth-tick handlers: [LuaBootstrap](https://lua-api.factorio.com/latest/classes/LuaBootstrap.html)
- Entity APIs for inventories, inserters, ownership, and identity: [LuaEntity](https://lua-api.factorio.com/latest/classes/LuaEntity.html)
- Player GUI state: [LuaPlayer](https://lua-api.factorio.com/latest/classes/LuaPlayer.html)
- Force-wide messaging and map/chart scope: [LuaForce](https://lua-api.factorio.com/latest/classes/LuaForce.html)
- GUI construction: [LuaGuiElement](https://lua-api.factorio.com/latest/classes/LuaGuiElement.html)
- Commands: [LuaCommandProcessor](https://lua-api.factorio.com/latest/classes/LuaCommandProcessor.html)
- Production statistics: [LuaForce](https://lua-api.factorio.com/latest/classes/LuaForce.html) and [LuaFlowStatistics](https://lua-api.factorio.com/latest/classes/LuaFlowStatistics.html)
- Inventory mutation/filtering: [LuaInventory](https://lua-api.factorio.com/latest/classes/LuaInventory.html)
- Recipe timing baseline: [RecipePrototype::energy_required](https://lua-api.factorio.com/latest/prototypes/RecipePrototype.html)
- Machine energy semantics: [CraftingMachinePrototype](https://lua-api.factorio.com/latest/prototypes/CraftingMachinePrototype.html)
- Fuel value semantics: [ItemPrototype::fuel_value](https://lua-api.factorio.com/latest/prototypes/ItemPrototype.html) and [Energy type](https://lua-api.factorio.com/latest/types/Energy.html)
- Shortcut prototypes: [ShortcutPrototype](https://lua-api.factorio.com/latest/prototypes/ShortcutPrototype.html)
- Persistent storage guidance: [Storage](https://lua-api.factorio.com/latest/auxiliary/storage.html)
- Mod file layout guidance: [Mod Structure](https://lua-api.factorio.com/latest/auxiliary/mod-structure.html)
- Modding concepts/tutorial baseline: [Factorio Wiki Modding Tutorial](https://wiki.factorio.com/Tutorial:Modding_tutorial)

## Runtime Hooks Used

### Core lifecycle and polling

- `script.on_init`, `script.on_load`, `script.on_configuration_changed`, `script.on_event`, and `script.on_nth_tick` come from `LuaBootstrap`.
- `on_nth_tick` is the documented way to run deterministic periodic reconciliation and metric sampling.
- `on_player_changed_force` is used to refresh tracked player metadata after team changes.
- `on_forces_merged` is used to merge source-force wallet balances into destination-force wallets after force merges.

### Box/inserter/entity integration

- `on_built_entity` / `on_robot_built_entity` are used to register trade boxes and nearby inserters.
- `on_space_platform_built_entity` and `script_raised_revive` are also relevant in 2.0 because entities can be built by platforms or revived by other mods, not only by players and robots.
- `on_pre_player_mined_item`, `on_robot_pre_mined`, `on_space_platform_pre_mined`, and `script_raised_destroy` are used to tear down tracked entities cleanly across player, robot, platform, and scripted destruction paths.
- `LuaBootstrap::on_event(..., filters)` and `LuaBootstrap::set_event_filter()` support `name`/`type` event filters for built/mined/died entity events, so the runtime can subscribe only to `trade-box` and `inserter` entity changes instead of every entity event.
- `LuaEntity::get_inventory()` is used to access chest inventories.
- `LuaEntity::unit_number` is used as the stable save-lifetime identifier for tracked trade boxes and inserters.
- `LuaEntity::last_user` is used as the documented ownership hint for entity-with-owner objects, including buyer/inserter attribution fallbacks.
- `LuaEntity::drop_target`, `LuaEntity::pickup_target`, `LuaEntity::held_stack`, and `LuaEntity::active` are used for automated inserter attribution and affordability throttling.
- `LuaEntity::disabled_by_script` is the documented write path for enabling/disabling updatable entities in 2.0; the docs say writes to `LuaEntity::active` are deprecated and only proxy that script-disabled state.

### Manual insertion attribution

- `on_player_dropped_item_into_entity` is documented as firing when a player drops a single item into an entity.
- `on_player_fast_transferred` is documented as firing when a player fast-transfers something to or from an entity.
- `on_player_main_inventory_changed` is used as a reconciliation signal for player-driven transfers that do not expose precise quantity in their event payload.

Inference:
Factorio does not expose a single pre-insert chest event that gives both exact quantity and actor for every inventory movement path. The adapter therefore uses the documented player insertion events for explicit attribution first, then deterministic inventory reconciliation as fallback.

### GUI and UX

- `on_gui_click`, `on_gui_closed`, `on_gui_elem_changed`, `on_gui_text_changed`, `on_gui_opened`, and `on_lua_shortcut` come from the runtime events list.
- `LuaGuiElement::add()` supports the controls used in this mod, including frames, flows, tables, textfields, scroll-panes, tabbed panes, buttons, and choose-element buttons.
- `ShortcutPrototype` with `action = "lua"` raises `on_lua_shortcut`, which is used to open the global market/contracts/economy window.
- `LuaControl::opened` is the documented close target for `Esc`/`E`, and is paired with `on_gui_closed` handling for the custom market window lifecycle.
- `on_gui_closed` provides an optional `element` field for custom GUI closures, so close handlers must tolerate missing elements.
- `LuaPlayer::opened` and `on_gui_opened` are used to show the trade-box configuration panel when a player interacts with a trade box.
- `LuaStyle::width` and `LuaStyle::height` set both minimal and maximal size, which is used to keep main window dimensions bounded and predictable.
- `on_runtime_mod_setting_changed` is the documented hook for reacting immediately when the runtime-global chart-tag setting is toggled.

### Map tags

- `LuaForce::add_chart_tag()` only creates a valid tag if the chunk is already charted for that force.
- `on_chunk_charted` is therefore needed to retry trade-box tag creation when a force charts the box location after the order already exists.

### Economy sampling and admin reporting

- `LuaForce::get_item_production_statistics(surface)` returns `LuaFlowStatistics` for a force/surface pair.
- `LuaFlowStatistics::get_output_count(name)` and `get_input_count(name)` are used to derive recent ore throughput for `iron-ore`, `copper-ore`, `coal`, `stone`, and `uranium-ore`.
- In the item production GUI, `output` corresponds to item consumption rather than mined production, so this should be described as ore throughput/consumption unless the implementation is changed to use a different signal.
- `commands.add_command` from `LuaCommandProcessor` is used for admin slash commands.

### Team wallet and notification messaging

- `LuaForce::print()` is the documented force-wide print path and `LuaPlayer::print()` is the documented per-player chat path.
- The notification layer uses `LuaPlayer::print()` to target contract creators/order owners without broadcasting to unrelated players.

### Persistence and schema

- The Factorio 2.0 storage guidance explicitly uses the `storage` table for mod-persisted state.
- The schema in this mod is versioned and normalized during `on_init` and `on_configuration_changed`.

## Implementation Decisions Driven By Research

### Trade box path

- Chosen path: custom trade box entity instead of patching all vanilla chests.
- Rationale: it gives us a dedicated surface for GUI behavior, deterministic box registration, filterable inventory setup, and cleaner order ownership rules without invasive vanilla-chest heuristics.

### Automated trade blocking

- The documented `LuaEntity::disabled_by_script` inserter control plus `held_stack` / `pickup_target` / `drop_target` support lets the adapter prevent unaffordable automated deliveries before the item settles into the trade box in the normal case.
- `LuaEntity::inserter_stack_size_override` is used as a dynamic affordability cap while automated trading is enabled, so regular inserters stay at `1` while bulk inserters can move full or partial affordable stacks.

### Inserter offer approval and in-flight price locking

- `LuaEntity::held_stack` is sampled to detect an in-flight inserter delivery and lock a per-delivery unit price before settlement.
- `LuaEntity::disabled_by_script` is used to block new inserter deliveries when the order price is below the inserter's accepted minimum.
- `on_gui_click` records the displayed offer when the supplier clicks **Accept new price**.
- While `LuaPlayer::controller_type` is `remote`, trade panels appear in `LuaGui::left` as the player opens an entity.

Inference:
Factorio does not expose a dedicated "item picked up by inserter" event with immutable per-stack metadata. The adapter therefore locks delivery price from repeated `held_stack` observation and preserves that locked value until settlement/refund.

### Suggested-price energy model

- `RecipePrototype::energy_required` is explicitly documented as crafting time at crafting speed `1`, so it is safe to treat it as deterministic per-recipe time input.
- Suggested pricing now derives a recipe energy surcharge from coal value (`coal_price / coal_energy_units`) and applies it to recipe craft time.

### Manual trade failure handling

- Because manual insert events fire after the interaction, insufficient-funds handling removes the inserted item immediately and returns it to the player inventory when possible, with spill fallback only if the return insert cannot fit.

## Checklist: Price Lock And Offer Approval

- [x] `LuaEntity::held_stack` used to capture and preserve in-flight delivery unit price.
- [x] `LuaEntity::disabled_by_script` used to block new deliveries while an offer below the minimum awaits approval.
- [x] `LuaEntity::inserter_stack_size_override` used in documented reset-safe mode (`0` reset, dynamic affordable cap while enabled).
- [x] Offer approval uses a button and `on_gui_click`.
- [x] Integration tests cover:
  - locked in-flight price settlement despite later order price edits,
  - automatic deliveries at or above the accepted price and approval for lower offers,
  - pre-existing automated and overflow paths with automatic initial acceptance.
