local state = require("__factorio-trade-mode__.trade_mode.runtime.state")
local entities = require("__factorio-trade-mode__.trade_mode.runtime.entities")
local trade = require("__factorio-trade-mode__.trade_mode.runtime.trade")
local orders = require("__factorio-trade-mode__.trade_mode.core.orders")
local ledger = require("__factorio-trade-mode__.trade_mode.core.ledger")
local function emit(name, value) log("LIFECYCLE2 " .. name .. " " .. helpers.table_to_json(value)) end
local function call(method, ...) return remote.call("factorio-trade-mode", method, ...) end
script.on_init(function()
  game.surfaces.nauvis.request_to_generate_chunks({0,0}, 1)
  game.surfaces.nauvis.force_generate_chunk_requests()
end)
script.on_event(defines.events.on_tick, function(event)
  if event.tick == 1 then
    state.initialize()
    local root = state.root()
    state.set_tracked_player_force(501, "player")
    ledger.credit(root.ledger, 501, 100, "test")
    local box = game.surfaces.nauvis.create_entity{name="trade-box",position={0,0},force="player"}
    local record = entities.register_trade_box(box)
    local created = orders.create_order(root.orders,{box_id=record.box_id,buyer_id=501,buyer_wallet_id=501,force_name="player",item_name="iron-ore",unit_price=10})
    entities.sync_box_filters(record.box_id)
    state.set_tracked_player_force(501, "new-team")
    state.ensure_player_wallet(501)
    state.migrate_legacy_player_wallet(501)
    box.insert{name="iron-ore",count=1}
    trade.note_manual_insertion(502, box, "iron-ore", 1, event.tick)
    trade.process_reconcile_queue(event.tick)
    emit("force_change", {current_wallet=state.wallet_id_for_player(501),current_balance=state.player_balance(501),order_wallet=state.order_wallet_id(created.order),order_balance=ledger.get_balance(root.ledger,state.order_wallet_id(created.order)),seller_paid=ledger.get_balance(root.ledger,502),box_count=box.get_item_count("iron-ore")})

    local surface = game.create_surface("review-delete-me", {width=32,height=32})
    surface.request_to_generate_chunks({0,0}, 1)
    surface.force_generate_chunk_requests()
    local doomed = surface.create_entity{name="trade-box",position={0,0},force="player"}
    script.raise_script_built{entity=doomed}
    storage.doomed_id = tostring(doomed.unit_number)
    call("credit_player", 503, 100)
    call("create_order", doomed.unit_number, 503, "iron-ore", 10)
    call("reconcile_now")
    emit("before_delete", call("state_snapshot"))
    game.delete_surface(surface)
  elseif event.tick == 120 then
    local snapshot = call("state_snapshot")
    local found
    for _,order in ipairs(snapshot.orders) do
      if order.box_id == storage.doomed_id then found = order end
    end
    emit("after_delete", {surface_exists=game.surfaces["review-delete-me"] ~= nil,order=found,tracked_trade_boxes=snapshot.tracked_trade_boxes,queue_size=snapshot.reconcile.queue_size,report=snapshot.reports.trade_orders})
  end
end)
