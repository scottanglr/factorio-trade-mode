local state = require("__factorio-trade-mode__.trade_mode.runtime.state")
local entities = require("__factorio-trade-mode__.trade_mode.runtime.entities")
local trade = require("__factorio-trade-mode__.trade_mode.runtime.trade")
local orders = require("__factorio-trade-mode__.trade_mode.core.orders")
local ledger = require("__factorio-trade-mode__.trade_mode.core.ledger")
local gui = require("__factorio-trade-mode__.trade_mode.runtime.gui")
local constants = require("__factorio-trade-mode__.trade_mode.runtime.constants")
local commands = require("__factorio-trade-mode__.trade_mode.runtime.commands")
local function emit(name,data)
  local checks = {flow_summary=function(d) return d.underpaid==0 end,flow_underpayment=function(d) return false end}
  if checks[name] then assert(checks[name](data),name .. ': ' .. helpers.table_to_json(data)) end
  log('REGRESSION ' .. name .. ' ' .. helpers.table_to_json(data))
end
script.on_init(function()
  game.surfaces.nauvis.request_to_generate_chunks({0,50}, 4)
  game.surfaces.nauvis.force_generate_chunk_requests()
end)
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
script.on_event(defines.events.on_tick,function(event)
  if not storage.started then
    storage.started=true
    state.initialize()
    storage.lines={}
    local root=state.root()
    local surface=game.surfaces.nauvis
    for delay=37,37 do
      local y=delay*2
      local source=surface.create_entity{name="iron-chest",position={-2,y},force="player"}
      local incoming=surface.create_entity{name="burner-inserter",position={-1,y},direction=defines.direction.west,force="player"}
      local box=surface.create_entity{name="trade-box",position={0,y},force="player"}
      local outgoing=surface.create_entity{name="burner-inserter",position={1,y},direction=defines.direction.west,force="player"}
      local sink=surface.create_entity{name="iron-chest",position={2,y},force="player"}
      source.insert{name="iron-ore",count=30}
      box.insert{name="iron-ore",count=10}
      incoming.get_fuel_inventory().insert{name="coal",count=10}
      outgoing.get_fuel_inventory().insert{name="coal",count=10}
      outgoing.disabled_by_script=true
      local buyer=600+delay
      local seller=700+delay
      local record=entities.register_trade_box(box)
      orders.create_order(root.orders,{box_id=record.box_id,buyer_id=buyer,item_name="iron-ore",unit_price=10})
      entities.register_trade_box(box)
      local arm=entities.register_inserter(incoming)
      arm.owner_player_index=seller
      entities.set_inserter_min_price(arm,1)
      ledger.credit(root.ledger,buyer,10000,"test")
      storage.lines[#storage.lines+1]={source=source,incoming=incoming,box=box,outgoing=outgoing,sink=sink,seller=seller,delay=delay}
    end

  end
  for _,line in ipairs(storage.lines) do
    if event.tick > line.delay then line.outgoing.disabled_by_script=false end
  end
  trade.reconcile_all_boxes(event.tick)
  if event.tick==1500 then
    local missing=0
    for _,line in ipairs(storage.lines) do
      local removed=30-line.source.get_item_count("iron-ore")
      local held=line.incoming.held_stack.valid_for_read and line.incoming.held_stack.count or 0
      local delivered=removed-held
      local paid=ledger.get_balance(state.root().ledger,line.seller)/10
      if paid < delivered then
        missing=missing+1
        emit("flow_underpayment",{delay=line.delay,delivered=delivered,paid_units=paid,box_count=line.box.get_item_count("iron-ore"),sink_count=line.sink.get_item_count("iron-ore"),outgoing_held=line.outgoing.held_stack.valid_for_read and line.outgoing.held_stack.count or 0})
      end
    end
    emit("flow_summary",{lines=#storage.lines,underpaid=missing})
  end
end)
