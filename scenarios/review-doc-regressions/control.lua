local state = require("__factorio-trade-mode__.trade_mode.runtime.state")
local entities = require("__factorio-trade-mode__.trade_mode.runtime.entities")
local trade = require("__factorio-trade-mode__.trade_mode.runtime.trade")
local orders = require("__factorio-trade-mode__.trade_mode.core.orders")
local contracts = require("__factorio-trade-mode__.trade_mode.core.contracts")
local ledger = require("__factorio-trade-mode__.trade_mode.core.ledger")
local function emit(name,data)
  local checks = {
    hand_removal_payment=function(d) return d.buyer_balance==100 and d.supplier_paid==0 and d.box_items==0 end,
    cancel_prepaused_order=function(d) return d.disabled_while_paused and not d.disabled_after_cancel end,
    ordinary_clone_settings=function(d) return d.clone_override==d.source_override and d.clone_disabled==d.source_disabled end,
    cross_team_contract=function(d) return d.visible_to_supplier==1 and d.assignment_ok end,
    cancelled_order_after_500_ticks=function(d) return not d.inserter_disabled and d.box_items>0 end
  }
  assert(checks[name](data), name .. ': ' .. helpers.table_to_json(data))
  log('DOC_REGRESSION ' .. name .. ' ' .. helpers.table_to_json(data))
end
local function call(method,...) return remote.call("factorio-trade-mode",method,...) end
script.on_init(function()
  game.surfaces.nauvis.request_to_generate_chunks({0,0},2)
  game.surfaces.nauvis.force_generate_chunk_requests()
end)
script.on_event(defines.events.on_tick,function(event)
  if event.tick==1 then
    state.initialize()
    local root=state.root()
    local surface=game.surfaces.nauvis
    local function make(name,x)
      return assert(surface.create_entity{name=name,position={x,0},direction=defines.direction.west,force="player"})
    end
    local box=make("trade-box",0)
    local br=entities.register_trade_box(box)
    orders.create_order(root.orders,{box_id=br.box_id,buyer_id=2001,item_name="iron-ore",unit_price=10})
    ledger.credit(root.ledger,2001,100,"test")
    local arm=make("inserter",-1)
    local ar=entities.register_inserter(arm)
    ar.owner_player_index=2002
    entities.set_inserter_min_price(ar,1)
    arm.held_stack.set_stack{name="iron-ore",count=1}
    trade.reconcile_all_boxes(event.tick)
    local other_inventory=game.create_inventory(1)
    assert(other_inventory[1].transfer_stack(arm.held_stack))
    trade.reconcile_all_boxes(event.tick)
    emit("hand_removal_payment",{buyer_balance=ledger.get_balance(root.ledger,2001),supplier_paid=ledger.get_balance(root.ledger,2002),box_items=box.get_item_count("iron-ore"),other_inventory_items=other_inventory.get_item_count("iron-ore")})
    other_inventory.destroy()

    local paused_box=make("trade-box",10)
    script.raise_script_built{entity=paused_box}
    call("create_order",paused_box.unit_number,2003,"iron-ore",10)
    call("credit_player",2003,100)
    call("update_order_status",paused_box.unit_number,"paused")
    local paused_arm=make("burner-inserter",9)
    script.raise_script_built{entity=paused_arm}
    paused_arm.get_fuel_inventory().insert{name="coal",count=10}
    make("iron-chest",8).insert{name="iron-ore",count=5}
    call("test_set_inserter_min_price",paused_arm.unit_number,1)
    call("reconcile_now")
    local disabled_while_paused=paused_arm.disabled_by_script
    call("update_order_status",paused_box.unit_number,"cancelled")
    call("reconcile_now")
    storage.paused_arm=paused_arm
    storage.paused_box=paused_box
    emit("cancel_prepaused_order",{disabled_while_paused=disabled_while_paused,disabled_after_cancel=paused_arm.disabled_by_script})

    local ordinary=make("bulk-inserter",20)
    game.forces.player.bulk_inserter_capacity_bonus=4
    ordinary.inserter_stack_size_override=1
    ordinary.disabled_by_script=true
    local clone=assert(ordinary.clone{position={25,0},surface=surface,force="player"})
    emit("ordinary_clone_settings",{source_override=ordinary.inserter_stack_size_override,clone_override=clone.inserter_stack_size_override,source_disabled=ordinary.disabled_by_script,clone_disabled=clone.disabled_by_script})

    game.create_force("review-contract-buyer")
    game.create_force("review-contract-supplier")
    state.set_tracked_player_force(2004,"review-contract-buyer")
    state.set_tracked_player_force(2005,"review-contract-supplier")
    local contract=contracts.create_contract(root.contracts,{creator_id=2004,creator_wallet_id=state.wallet_id_for_player(2004),force_name="review-contract-buyer",title="Global job",description="Cross-team delivery",amount=100}).contract
    ledger.credit(root.ledger,state.wallet_id_for_player(2004),100,"test")
    local assigned=contracts.assign_self(root.contracts,contract.id,2005,event.tick,"review-contract-supplier",state.wallet_id_for_player(2005))
    emit("cross_team_contract",{visible_to_supplier=#contracts.list_all(root.contracts,"review-contract-supplier"),assignment_ok=assigned.ok,error=assigned.error})
  elseif event.tick==500 then
    emit("cancelled_order_after_500_ticks",{inserter_disabled=storage.paused_arm.disabled_by_script,box_items=storage.paused_box.get_item_count("iron-ore")})
  end
end)
