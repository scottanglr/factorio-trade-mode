local state = require("__factorio-trade-mode__.trade_mode.runtime.state")
local entities = require("__factorio-trade-mode__.trade_mode.runtime.entities")
local trade = require("__factorio-trade-mode__.trade_mode.runtime.trade")
local orders = require("__factorio-trade-mode__.trade_mode.core.orders")
local ledger = require("__factorio-trade-mode__.trade_mode.core.ledger")
local economy = require("__factorio-trade-mode__.trade_mode.runtime.economy")
local ubi = require("__factorio-trade-mode__.trade_mode.core.ubi")
local constants = require("__factorio-trade-mode__.trade_mode.runtime.constants")
local function emit(name,data)
  local checks = {withdrawal_attribution=function(d) return d.depositor_paid==40 and d.withdrawer_paid==0 end, clone_after_500_ticks=function(d) return not d.cloned_disabled and d.registered and d.destination_received>0 end}
  if checks[name] then assert(checks[name](data),name .. ': ' .. helpers.table_to_json(data)) end
  log('REGRESSION ' .. name .. ' ' .. helpers.table_to_json(data))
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
    local arm=make("burner-inserter",-1)
    script.raise_script_built{entity=box}
    script.raise_script_built{entity=arm}
    call("create_order",box.unit_number,1501,"iron-ore",10)
    call("test_set_inserter_min_price",arm.unit_number,1)
    call("reconcile_now")
    local source=make("iron-chest",12)
    local sink=make("iron-chest",14)
    source.insert{name="iron-ore",count=10}
    local cloned=assert(arm.clone{position={13,0},surface=surface,force="player"})
    cloned.get_fuel_inventory().insert{name="coal",count=10}
    storage.cloned=cloned
    storage.sink=sink
    storage.source=source
    emit("clone_start",{original_disabled=arm.disabled_by_script,cloned_disabled=cloned.disabled_by_script})

    local manual=make("trade-box",25)
    local record=entities.register_trade_box(manual)
    orders.create_order(root.orders,{box_id=record.box_id,buyer_id=1502,item_name="iron-ore",unit_price=10})
    ledger.credit(root.ledger,1502,100,"test")
    trade.reconcile_all_boxes(event.tick)
    manual.insert{name="iron-ore",count=5}
    trade.note_manual_insertion(1503,manual,"iron-ore",5,event.tick)
    manual.remove_item{name="iron-ore",count=1}
    trade.handle_player_fast_transfer{entity=manual,player_index=1504,from_player=false,tick=event.tick}
    emit("withdrawal_attribution",{depositor_paid=ledger.get_balance(root.ledger,1503),withdrawer_paid=ledger.get_balance(root.ledger,1504),buyer_balance=ledger.get_balance(root.ledger,1502),box_count=manual.get_item_count("iron-ore")})

    local source_force=game.create_force("review-ubi-source")
    game.create_force("review-ubi-target")
    source_force.get_item_production_statistics(surface).on_flow("iron-ore",-100000)
  elseif event.tick==2 then
    economy.tick_second(10)
    local before=economy.snapshot("review-ubi-target")
    emit("ubi_before_merge",{rate=before.recent_raw_ore_per_minute,source_total=game.forces["review-ubi-source"].get_item_production_statistics(game.surfaces.nauvis).get_output_count("iron-ore")})
    game.merge_forces("review-ubi-source","review-ubi-target")
  elseif event.tick==3 then
    economy.tick_second(11)
    local after=economy.snapshot("review-ubi-target")
    emit("ubi_after_merge",{rate=after.recent_raw_ore_per_minute,new_consumption=0,one_player_gold_per_second=ubi.compute_gold_per_second(constants.ubi,after.recent_raw_ore_per_minute),normal_idle_income=constants.ubi.base_income})
  elseif event.tick==500 then
    local registered=false
    for _,record in ipairs(call("state_snapshot").tracked_inserters) do
      if record.inserter_id==tostring(storage.cloned.unit_number) then registered=true end
    end
    emit("clone_after_500_ticks",{cloned_disabled=storage.cloned.disabled_by_script,registered=registered,source_remaining=storage.source.get_item_count("iron-ore"),destination_received=storage.sink.get_item_count("iron-ore")})
  end
end)
