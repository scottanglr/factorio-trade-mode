local state=require("__factorio-trade-mode__.trade_mode.runtime.state")
local entities=require("__factorio-trade-mode__.trade_mode.runtime.entities")
local trade=require("__factorio-trade-mode__.trade_mode.runtime.trade")
local orders=require("__factorio-trade-mode__.trade_mode.core.orders")
local ledger=require("__factorio-trade-mode__.trade_mode.core.ledger")
local gui=require("__factorio-trade-mode__.trade_mode.runtime.gui")
local constants=require("__factorio-trade-mode__.trade_mode.runtime.constants")
local function emit(name,data)
  local checks = {open_during_delivery=function(data) return data.seller_balance == 10 and data.total_traded == 10 end,periodic_gui_refresh=function(data) return data.previous_price_field_valid and data.previous_hud_valid and data.new_price_field_present end}
  assert(checks[name] and checks[name](data), name .. ': ' .. helpers.table_to_json(data))
  log('LIFECYCLE_REVIEW ' .. name .. ' ' .. helpers.table_to_json(data))
end
script.on_init(function()
  game.surfaces.nauvis.request_to_generate_chunks({0,0},2)
  game.surfaces.nauvis.force_generate_chunk_requests()
end)
script.on_event(defines.events.on_tick,function()
  if storage.started then return end
  storage.started=true
  state.initialize()
  local surface=game.surfaces.nauvis
  local box=surface.create_entity{name="trade-box",position={0,0},force="player"}
  local br=entities.register_trade_box(box)
  local order=orders.create_order(state.root().orders,{box_id=br.box_id,buyer_id=401,item_name="iron-ore",unit_price=10}).order
  ledger.credit(state.root().ledger,401,100,"test")
  local arm=surface.create_entity{name="inserter",position={-1,0},direction=defines.direction.west,force="player"}
  local ar=entities.register_inserter(arm)
  ar.owner_player_index=402
  entities.set_inserter_min_price(ar,1)
  arm.held_stack.set_stack{name="iron-ore",count=1}
  trade.reconcile_all_boxes(game.tick)
  arm.held_stack.clear()
  box.insert{name="iron-ore",count=1}
  -- on_gui_opened calls this before showing the panel.
  entities.register_trade_box(box)
  trade.reconcile_all_boxes(game.tick)
  emit("open_during_delivery",{seller_balance=ledger.get_balance(state.root().ledger,402),box_items=box.get_item_count("iron-ore"),total_traded=order.total_traded})

  local function node(name,parent)
    local n={name=name,valid=true,children={},style={}}
    n.add=function(spec)
      local c=node(spec.name,n)
      n.children[#n.children+1]=c
      if spec.name then n[spec.name]=c end
      return c
    end
    n.destroy=function()
      n.valid=false
      for _,child in ipairs(n.children) do child.destroy() end
      if parent and name then parent[name]=nil end
    end
    return n
  end
  local function find(n,name)
    if not n or not n.valid then return nil end
    if n.name==name then return n end
    for _,child in ipairs(n.children) do local got=find(child,name); if got then return got end end
  end
  local original_game=game
  local player={index=403,valid=true,force=game.forces.player,opened=arm,selected=arm,set_shortcut_available=function() end,gui={}}
  for _,key in ipairs{"top","left","relative","screen","center","goal"} do player.gui[key]=node() end
  game=setmetatable({players={[403]=player}},{__index=function(_,key) return original_game[key] end})
  local ok,err=pcall(function()
    gui.show_selected_inserter(player)
    gui.refresh_context_panels(player)
    local field=find(player.gui.relative,constants.gui.inserter_min_price)
    local hud=find(player.gui.top,constants.gui.hud_root)
    gui.refresh_context_panels(player)
    emit("periodic_gui_refresh",{previous_price_field_valid=field.valid,previous_hud_valid=hud.valid,new_price_field_present=find(player.gui.relative,constants.gui.inserter_min_price)~=nil})
  end)
  game=original_game
  if not ok then emit("fixture_error",{error=tostring(err)}) end
end)
