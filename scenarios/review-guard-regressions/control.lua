local state = require("__factorio-trade-mode__.trade_mode.runtime.state")
local entities = require("__factorio-trade-mode__.trade_mode.runtime.entities")
local trade = require("__factorio-trade-mode__.trade_mode.runtime.trade")
local orders = require("__factorio-trade-mode__.trade_mode.core.orders")
local ledger = require("__factorio-trade-mode__.trade_mode.core.ledger")
local gui = require("__factorio-trade-mode__.trade_mode.runtime.gui")
local constants = require("__factorio-trade-mode__.trade_mode.runtime.constants")
local function emit(name,data)
  local checks = {opponent_price_approval=function(d) return d.handler_ok and d.accepted_price_after==10 and d.disabled_after and d.seller_received==0 end, unconfigured_box_override=function(d) return d.actual_override==1 end, simultaneous_in_out=function(d) return d.supplier_paid==10 end}
  if checks[name] then assert(checks[name](data),name .. ': ' .. helpers.table_to_json(data)) end
  log('REGRESSION ' .. name .. ' ' .. helpers.table_to_json(data))
end
local function node(name, parent)
  local n={name=name,valid=true,children={},style={}}
  n.add=function(spec)
    local child=node(spec.name,n)
    n.children[#n.children+1]=child
    if spec.name then n[spec.name]=child end
    return child
  end
  n.destroy=function()
    n.valid=false
    for _,child in ipairs(n.children) do child.destroy() end
    if parent and name then parent[name]=nil end
  end
  return n
end
script.on_init(function()
  game.surfaces.nauvis.request_to_generate_chunks({0,0},2)
  game.surfaces.nauvis.force_generate_chunk_requests()
end)
script.on_event(defines.events.on_tick,function(event)
  if storage.started then return end
  storage.started=true
  state.initialize()
  local root=state.root()
  local surface=game.surfaces.nauvis
  local supplier_force=game.create_force("review-supplier")
  local buyer_force=game.create_force("review-buyer")
  state.set_tracked_player_force(1001,buyer_force.name)
  state.set_tracked_player_force(1002,supplier_force.name)
  local box=surface.create_entity{name="trade-box",position={0,0},force=buyer_force}
  local br=entities.register_trade_box(box)
  local order=orders.create_order(root.orders,{box_id=br.box_id,buyer_id=1001,buyer_wallet_id=state.wallet_id_for_player(1001),force_name=buyer_force.name,item_name="iron-ore",unit_price=10}).order
  local arm=surface.create_entity{name="inserter",position={-1,0},direction=defines.direction.west,force=supplier_force}
  local ar=entities.register_inserter(arm)
  ar.owner_player_index=1002
  entities.inserter_trade_context(ar)
  orders.update_order(root.orders,order.id,{unit_price=1})
  ledger.credit(root.ledger,state.wallet_id_for_player(1001),100,"test")
  trade.reconcile_all_boxes(event.tick)
  local disabled_before=arm.disabled_by_script
  local original_game=game
  local player={index=1001,valid=true,force=buyer_force,selected=arm,opened=arm,set_shortcut_available=function() end,gui={}}
  for _,key in ipairs{"top","left","relative","screen","center","goal"} do player.gui[key]=node() end
  game=setmetatable({players={[1001]=player}},{__index=function(_,key) return original_game[key] end})
  local ok,err=pcall(function()
    gui.handle_click{player_index=1001,element={name=constants.gui.inserter_accept_price,tags={inserter_id=ar.inserter_id,order_id=order.id,item_name=order.item_name,unit_price=order.unit_price}}}
  end)
  game=original_game
  trade.reconcile_all_boxes(event.tick)
  local disabled_after=arm.disabled_by_script
  arm.held_stack.set_stack{name="iron-ore",count=1}
  trade.reconcile_all_boxes(event.tick)
  arm.held_stack.clear()
  box.insert{name="iron-ore",count=1}
  trade.reconcile_all_boxes(event.tick)
  emit("opponent_price_approval",{handler_ok=ok,error=tostring(err),accepted_price_before=10,accepted_price_after=ar.accepted_unit_price,disabled_before=disabled_before,disabled_after=disabled_after,seller_received=state.player_balance(1002),inserter_force=arm.force.name,actor_force=buyer_force.name})

  game.forces.player.bulk_inserter_capacity_bonus=4
  local plain=surface.create_entity{name="trade-box",position={10,0},force="player"}
  local bulk=surface.create_entity{name="bulk-inserter",position={9,0},direction=defines.direction.west,force="player"}
  bulk.inserter_stack_size_override=1
  entities.register_trade_box(plain)
  entities.register_inserter(bulk)
  trade.reconcile_all_boxes(event.tick)
  emit("unconfigured_box_override",{requested_override=1,actual_override=bulk.inserter_stack_size_override,effective_pickup=bulk.inserter_target_pickup_count})

  local flowbox=surface.create_entity{name="trade-box",position={20,0},force="player"}
  flowbox.insert{name="iron-ore",count=10}
  local flowrecord=entities.register_trade_box(flowbox)
  local floworder=orders.create_order(root.orders,{box_id=flowrecord.box_id,buyer_id=1003,item_name="iron-ore",unit_price=10}).order
  entities.register_trade_box(flowbox)
  local feeder=surface.create_entity{name="inserter",position={19,0},direction=defines.direction.west,force="player"}
  local output=surface.create_entity{name="inserter",position={21,0},direction=defines.direction.west,force="player"}
  local feeder_record=entities.register_inserter(feeder)
  feeder_record.owner_player_index=1004
  ledger.credit(root.ledger,1003,100,"test")
  feeder.held_stack.set_stack{name="iron-ore",count=1}
  trade.reconcile_all_boxes(event.tick)
  feeder.held_stack.clear()
  output.held_stack.set_stack{name="iron-ore",count=flowbox.remove_item{name="iron-ore",count=1}}
  flowbox.insert{name="iron-ore",count=1}
  trade.reconcile_all_boxes(event.tick)
  emit("simultaneous_in_out",{box_before=10,box_after=flowbox.get_item_count("iron-ore"),supplier_delivered=1,supplier_paid=ledger.get_balance(root.ledger,1004),order_units=floworder.total_units_traded})
end)
