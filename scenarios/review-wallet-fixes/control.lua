local function call(m,...) return remote.call('factorio-trade-mode',m,...) end
local function emit(n,d)
 if n=='default_force_wallets' then assert(d.first==100 and d.second==100)
 elseif n=='assignee_changed_force' then assert(d.assignee_balance==100 and d.old_team_balance==0 and d.new_team_balance==100)
 elseif n=='merge_into_default' then assert(not d.source_force_exists and d.orphaned_balance==0 and d.order_wallet=='force:player' and d.member_balance==350) end
 log('WALLET_REVIEW '..n..' '..helpers.table_to_json(d)) end
script.on_init(function() game.surfaces.nauvis.request_to_generate_chunks({0,0},2);game.surfaces.nauvis.force_generate_chunk_requests() end)
script.on_event(defines.events.on_tick,function(e)
 if e.tick==1 then
  call('test_set_player_force',4001,'player');call('test_set_player_force',4002,'player')
  call('credit_player',4001,100)
  local s=call('state_snapshot')
  emit('default_force_wallets',{first=s.balances['4001'],second=s.balances['4002']})
  for _,name in pairs{'old-team','new-team','client-team','merge-team'} do game.create_force(name) end
  call('test_set_player_force',4011,'client-team');call('test_set_player_force',4012,'old-team')
  call('credit_player',4011,100)
  local c=call('create_contract',4011,'Cross team job','Deliver work',100).contract
  assert(call('assign_contract',c.id,4012).ok)
  call('test_app_player_lifecycle',4012,'changed_force','new-team',0)
  assert(call('pay_contract',c.id,4011).ok)
  s=call('state_snapshot')
  emit('assignee_changed_force',{assignee_balance=s.balances['4012'],old_team_balance=s.wallet_balances['force:old-team'],new_team_balance=s.wallet_balances['force:new-team']})
  call('test_set_player_force',4021,'merge-team');call('credit_player',4021,250)
  local box=assert(game.surfaces.nauvis.create_entity{name='trade-box',position={0,0},force='merge-team'})
  script.raise_script_built{entity=box}
  assert(call('create_order',box.unit_number,4021,'iron-ore',5).ok)
  storage.box=box
  game.merge_forces('merge-team','player')
 elseif e.tick==3 then
  call('test_app_player_lifecycle',4021,'changed_force','player',0)
  local s=call('state_snapshot')
  emit('merge_into_default',{source_force_exists=game.forces['merge-team']~=nil,box_force=storage.box.force.name,member_balance=s.balances['4021'],orphaned_balance=s.wallet_balances['force:merge-team'],order_wallet=s.orders[1].buyer_wallet_id})
 end
end)
