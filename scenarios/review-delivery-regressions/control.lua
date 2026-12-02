local function call(name, ...)
  return remote.call("factorio-trade-mode", name, ...)
end
local function emit(name, data)
  local checks = {simultaneous_deliveries = function(d) return d.seller91 == 10 and d.seller92 == 10 end, force_merge_delivery = function(d) return d.wallets["94"] == 10 and d.wallets["force:review-destination"] == 90 end}
  assert(checks[name](data), name .. ": " .. helpers.table_to_json(data))
  log("REVIEW_REPRO " .. name .. " " .. helpers.table_to_json(data))
end
script.on_init(function()
  local s = game.surfaces.nauvis
  s.request_to_generate_chunks({0, 0}, 2)
  s.force_generate_chunk_requests()
end)
script.on_event(defines.events.on_tick, function()
  if storage.done then
    if storage.mergebox then
      local mergebox = storage.mergebox
      storage.mergebox = nil
      mergebox.insert({name="iron-ore",count=1})
      call("test_handle_fast_transfer", mergebox.unit_number, 94, true)
      local merged = call("state_snapshot")
      emit("force_merge_delivery", {wallets=merged.wallet_balances, orders=merged.orders, box_count=mergebox.get_item_count("iron-ore")})
    end
    return
  end
  storage.done = true
  local s = game.surfaces.nauvis
  local function make(name, x, y, direction, force)
    local e = s.create_entity({name=name, position={x,y}, direction=direction, force=force or "player"})
    assert(e, name)
    script.raise_script_built({entity=e})
    return e
  end
  local box = make("trade-box", 0, 0)
  local first = make("inserter", -1, 0, defines.direction.west)
  local second = make("inserter", 1, 0, defines.direction.east)
  call("test_set_inserter_owner", first.unit_number, 91)
  call("test_set_inserter_owner", second.unit_number, 92)
  call("test_set_inserter_min_price", first.unit_number, 1)
  call("test_set_inserter_min_price", second.unit_number, 1)
  call("credit_player", 90, 100)
  assert(call("create_order", box.unit_number, 90, "iron-ore", 10).ok)
  first.held_stack.set_stack({name="iron-ore",count=1})
  second.held_stack.set_stack({name="iron-ore",count=1})
  call("reconcile_now")
  first.held_stack.clear()
  second.held_stack.clear()
  box.insert({name="iron-ore",count=2})
  call("reconcile_now")
  local snap = call("state_snapshot")
  emit("simultaneous_deliveries", {seller91=snap.wallet_balances["91"] or 0, seller92=snap.wallet_balances["92"] or 0, expected_each=10})

  game.create_force("review-source")
  game.create_force("review-destination")
  call("test_set_player_force", 93, "review-source")
  call("credit_player", 93, 100)
  local mergebox = make("trade-box", 5, 0, nil, "review-source")
  assert(call("create_order", mergebox.unit_number, 93, "iron-ore", 10).ok)
  game.merge_forces("review-source", "review-destination")
  storage.mergebox = mergebox
end)
