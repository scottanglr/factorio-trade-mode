local state = require("__factorio-trade-mode__.trade_mode.runtime.state")
local entities = require("__factorio-trade-mode__.trade_mode.runtime.entities")
local trade = require("__factorio-trade-mode__.trade_mode.runtime.trade")
local orders = require("__factorio-trade-mode__.trade_mode.core.orders")
local ledger = require("__factorio-trade-mode__.trade_mode.core.ledger")
local series = require("__factorio-trade-mode__.trade_mode.graph.series")
local function emit(name,data)
  local checks = {partial_delivery=function(data) return data.box_count == 50 and data.payment == 10 and data.held == 4 end,wrong_stack_refund=function(data) return data.returned_ammo == 1 end,unrelated_inventory_change=function(data) return data.inserter_owner_paid == 10 and data.observer_paid == 0 end,export_income_graph=function(data) return data.wallet_received == 10 and data.graph_rows > 0 end}
  assert(checks[name] and checks[name](data), name .. ': ' .. helpers.table_to_json(data))
  log('POSTPATCH ' .. name .. ' ' .. helpers.table_to_json(data))
end
script.on_init(function()
  game.surfaces.nauvis.request_to_generate_chunks({0,0},2)
  game.surfaces.nauvis.force_generate_chunk_requests()
end)
script.on_event(defines.events.on_tick,function()
  if storage.started then return end
  storage.started=true
  state.initialize()
  local root=state.root()
  game.forces.player.bulk_inserter_capacity_bonus=4
  local surface=game.surfaces.nauvis
  local function box(x,buyer,item)
    local b=surface.create_entity{name="trade-box",position={x,0},force="player"}
    local record=entities.register_trade_box(b)
    orders.create_order(root.orders,{box_id=record.box_id,buyer_id=buyer,buyer_wallet_id=state.wallet_id_for_player(buyer),force_name=state.player_force_name(buyer),item_name=item,unit_price=10})
    entities.sync_box_filters(record.box_id)
    return b,record
  end
  local function arm(x,owner)
    local e=surface.create_entity{name="bulk-inserter",position={x,0},direction=defines.direction.west,force="player"}
    local r=entities.register_inserter(e)
    r.owner_player_index=owner
    entities.set_inserter_min_price(r,1)
    return e
  end
  local b,r=box(0,301,"iron-ore")
  local a=arm(-1,302)
  ledger.credit(root.ledger,301,100,"test")
  b.insert{name="iron-ore",count=49}
  b.get_inventory(defines.inventory.chest).set_bar(2)
  r.tracked_item_count=49
  a.held_stack.set_stack{name="iron-ore",count=5}
  trade.reconcile_all_boxes(game.tick)
  a.held_stack.count=4
  b.insert{name="iron-ore",count=1}
  trade.reconcile_all_boxes(game.tick)
  emit("partial_delivery",{box_count=b.get_item_count("iron-ore"),held=a.held_stack.count,payment=ledger.get_balance(root.ledger,302)})
  orders.get_by_box_id(root.orders, r.box_id).unit_price = 1
  b.get_inventory(defines.inventory.chest).set_bar()
  a.held_stack.clear()
  b.insert{name="iron-ore",count=4}
  trade.reconcile_all_boxes(game.tick)
  assert(ledger.get_balance(root.ledger,302) == 50, "remaining partial delivery lost its original price")

  local refund,rr=box(10,303,"firearm-magazine")
  local inv=refund.get_inventory(defines.inventory.chest)
  inv[1].set_stack{name="firearm-magazine",count=1}
  rr.tracked_item_count=1
  inv[2].set_stack{name="firearm-magazine",count=1}
  inv[2].ammo=1
  trade.note_manual_insertion(304,refund,"firearm-magazine",1,game.tick)
  trade.process_reconcile_queue(game.tick)
  local returned
  for _,e in pairs(surface.find_entities_filtered{type="item-entity",position={10,0},radius=3}) do
    if e.stack.name=="firearm-magazine" then returned=e.stack.ammo end
  end
  emit("wrong_stack_refund",{returned_ammo=returned,buyer_remaining_ammo=inv[2].valid_for_read and inv[2].ammo or -1})
  assert(inv[1].valid_for_read and inv[1].ammo == 10, "refund removed buyer's existing ammunition")

  local mixed=box(20,305,"iron-ore")
  local ma=arm(19,306)
  ledger.credit(root.ledger,305,100,"test")
  ma.held_stack.set_stack{name="iron-ore",count=1}
  trade.reconcile_all_boxes(game.tick)
  ma.held_stack.clear()
  mixed.insert{name="iron-ore",count=1}
  trade.note_trade_box_context(307,mixed)
  trade.note_inventory_change(307,game.tick)
  trade.process_reconcile_queue(game.tick)
  emit("unrelated_inventory_change",{inserter_owner_paid=ledger.get_balance(root.ledger,306),observer_paid=ledger.get_balance(root.ledger,307)})

  state.set_tracked_player_force(308,"buyer-team")
  state.set_tracked_player_force(309,"seller-team")
  local cross=box(30,308,"iron-ore")
  ledger.credit(root.ledger,"force:buyer-team",100,"test")
  cross.insert{name="iron-ore",count=1}
  trade.note_manual_insertion(309,cross,"iron-ore",1,game.tick)
  trade.process_reconcile_queue(game.tick)
  local rows=series.per_player_income(root.metrics,state.current_second(),300,12,"seller-team",function(id) return state.player_in_force(id,"seller-team") end)
  emit("export_income_graph",{wallet_received=ledger.get_balance(root.ledger,"force:seller-team"),graph_rows=#rows})
end)
