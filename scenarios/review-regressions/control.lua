local state = require("__factorio-trade-mode__.trade_mode.runtime.state")
local entities = require("__factorio-trade-mode__.trade_mode.runtime.entities")
local trade = require("__factorio-trade-mode__.trade_mode.runtime.trade")
local orders = require("__factorio-trade-mode__.trade_mode.core.orders")
local ledger = require("__factorio-trade-mode__.trade_mode.core.ledger")
local gui = require("__factorio-trade-mode__.trade_mode.runtime.gui")
local constants = require("__factorio-trade-mode__.trade_mode.runtime.constants")
local function emit(name, data)
  local expected = {manual_queue = function(d) return d.processed_after_inventory_event == 1 and d.seller_before_explicit_wake == 10 end, refund_metadata = function(d) return d.refunded_ammo == 1 end, buyer_resets_price_lock = function(d) return d.locked_before == 10 and d.locked_after == 10 and d.seller_payment == 10 end, non_owner_cancels_order = function(d) return d.handler_ok and d.status == "active" end}
  assert(expected[name](data), name .. ": " .. helpers.table_to_json(data))
  log("REVIEW_EXTRA " .. name .. " " .. helpers.table_to_json(data))
end
script.on_init(function()
  game.surfaces.nauvis.request_to_generate_chunks({0,0}, 2)
  game.surfaces.nauvis.force_generate_chunk_requests()
end)
script.on_event(defines.events.on_tick, function()
  if storage.started then return end
  storage.started = true
  state.initialize()
  local root = state.root()
  local surface = game.surfaces.nauvis
  local function make(name,x,y,direction)
    return assert(surface.create_entity({name=name,position={x,y},direction=direction,force="player"}))
  end
  local function buy(box,buyer,item,price)
    local record = entities.register_trade_box(box)
    local order = orders.create_order(root.orders,{box_id=record.box_id,buyer_id=buyer,item_name=item,unit_price=price}).order
    entities.sync_box_filters(record.box_id)
    return order
  end

  local manual = make("trade-box",0,0)
  buy(manual,200,"iron-ore",10)
  ledger.credit(root.ledger,200,100,"review")
  trade.reconcile_all_boxes(game.tick)
  trade.note_trade_box_context(201,manual)
  manual.insert({name="iron-ore",count=1})
  -- Explicit deposit evidence accompanies the inventory event; merely viewing a box is insufficient.
  trade.note_manual_insertion(201,manual,"iron-ore",1,game.tick)
  trade.note_inventory_change(201,game.tick)
  local processed = trade.process_reconcile_queue(game.tick)
  local balance_before_wake = ledger.get_balance(root.ledger,201)
  trade.mark_box_dirty(manual.unit_number)
  trade.process_reconcile_queue(game.tick)
  emit("manual_queue",{processed_after_inventory_event=processed,seller_before_explicit_wake=balance_before_wake,seller_after_explicit_wake=ledger.get_balance(root.ledger,201)})

  local refundbox = make("trade-box",10,0)
  buy(refundbox,202,"firearm-magazine",10)
  local inv = refundbox.get_inventory(defines.inventory.chest)
  inv[1].set_stack({name="firearm-magazine",count=1})
  inv[1].ammo = 1
  trade.note_manual_insertion(203,refundbox,"firearm-magazine",1,game.tick)
  trade.process_reconcile_queue(game.tick)
  local refunded_ammo = nil
  for _,drop in pairs(surface.find_entities_filtered({type="item-entity",position={10,0},radius=3})) do
    if drop.stack.name == "firearm-magazine" then refunded_ammo=drop.stack.ammo end
  end
  emit("refund_metadata",{original_ammo=1,refunded_ammo=refunded_ammo,remaining_items=inv.get_item_count("firearm-magazine")})

  local lockbox = make("trade-box",20,0)
  local arm = make("inserter",19,0,defines.direction.west)
  local record = entities.register_inserter(arm)
  record.owner_player_index = 205
  entities.set_inserter_min_price(record,1)
  local locked_order = buy(lockbox,204,"iron-ore",10)
  ledger.credit(root.ledger,204,100,"review")
  arm.held_stack.set_stack({name="iron-ore",count=1})
  trade.reconcile_all_boxes(game.tick)
  local locked_before = record.pending_unit_price
  orders.update_order(root.orders,locked_order.id,{unit_price=1})
  trade.note_trade_box_context(204,lockbox)
  local original_game = game
  local fake_player = {index=204,valid=true,force=original_game.forces.player,gui={relative={},left={},screen={}}}
  game = setmetatable({players={[204]=fake_player}}, {__index=function(_,key) return original_game[key] end})
  local click_ok,click_error = pcall(gui.handle_click,{player_index=204,element={name=constants.gui.buy_order_reset_locks}})
  game = original_game
  assert(click_ok,click_error)
  trade.reconcile_all_boxes(game.tick)
  local locked_after = record.pending_unit_price
  arm.held_stack.clear()
  lockbox.insert({name="iron-ore",count=1})
  trade.reconcile_all_boxes(game.tick)
  emit("buyer_resets_price_lock",{locked_before=locked_before,locked_after=locked_after,seller_payment=ledger.get_balance(root.ledger,205)})

  local otherbox = make("trade-box",30,0)
  local otherorder = buy(otherbox,206,"iron-ore",5)
  trade.note_trade_box_context(207,otherbox)
  local function gui_node(name)
    local node = {name=name,valid=true,children={},style={}}
    node.add = function(spec)
      local child = gui_node(spec.name)
      node.children[#node.children+1]=child
      if spec.name then node[spec.name]=child end
      child.destroy = function() child.valid=false; if spec.name then node[spec.name]=nil end end
      return child
    end
    return node
  end
  fake_player = {index=207,valid=true,force=original_game.forces.player,set_shortcut_available=function() end,gui={relative=gui_node(),left=gui_node(),screen=gui_node(),top=gui_node(),center=gui_node(),goal=gui_node()}}
  game = setmetatable({players={[207]=fake_player}}, {__index=function(_,key) return original_game[key] end})
  local delete_ok,delete_error = pcall(gui.handle_click,{player_index=207,element={name=constants.gui.buy_order_delete}})
  game = original_game
  emit("non_owner_cancels_order",{handler_ok=delete_ok,handler_error=tostring(delete_error),buyer_id=206,actor_id=207,status=otherorder.status})
end)
