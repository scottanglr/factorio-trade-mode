local entities = require("trade_mode.runtime.entities")
local constants = require("trade_mode.runtime.constants")
local ledger = require("trade_mode.core.ledger")
local orders = require("trade_mode.core.orders")
local state = require("trade_mode.runtime.state")
local trade = require("trade_mode.runtime.trade")

local tests = {}

local function place(surface, name, x, y, direction, force)
  return assert(surface.create_entity({
    name = name, position = {x + 0.5, y + 0.5},
    force = force or "player", direction = direction or defines.direction.west,
  }))
end

local function add_order(box, buyer)
  local result = orders.create_order(state.root().orders, {
    box_id = box.box_id, buyer_id = buyer, item_name = "iron-plate", unit_price = 5, tick = game.tick,
  })
  assert(result.ok)
  return result.order
end

local function check_neighborhood(surface)
  local box = entities.register_trade_box(place(surface, "trade-box", 0, 0))
  local feeder = place(surface, "burner-inserter", -1, 0)
  local extractor = place(surface, "burner-inserter", 1, 0)
  local alternate = place(surface, "burner-inserter", 12, 0)
  local function check(inserter, output)
    local incoming, outgoing = entities.box_arms(box)
    assert(#incoming == (inserter and 1 or 0) and (not inserter or incoming[1].entity == inserter),
      "unexpected cached feeder")
    assert(#outgoing == (output and 1 or 0) and outgoing[1] == output, "unexpected cached extractor")
  end
  check(feeder, extractor)
  check(feeder, extractor)
  feeder.direction = defines.direction.north
  check(nil, extractor)
  feeder.direction = defines.direction.west
  check(feeder, extractor)
  extractor.direction = defines.direction.north
  check(feeder, nil)
  extractor.direction = defines.direction.west
  check(feeder, extractor)

  -- Both changes are silent and leave the same number of arms in the area.
  assert(feeder.teleport({8.5, 0.5}))
  assert(alternate.teleport({-0.5, 0.5}))
  check(alternate, extractor)
  assert(alternate.destroy())
  local rebuilt = place(surface, "burner-inserter", -1, 0)
  check(rebuilt, extractor)

  assert(box.entity.teleport({9.5, 0.5}))
  check(feeder, nil)

  local inventory = entities.box_inventory(box.entity)
  assert(inventory.insert({name = "iron-plate", count = 1}) == 1)
  entities.snapshot_box_inventory(box)
  assert(next(box.inventory_baseline))
  inventory.clear()
  entities.snapshot_box_inventory(box)
  assert(not next(box.inventory_baseline), "an empty box must discard its old refund baseline")
end

local function check_teleport_event(surface)
  local left = entities.register_trade_box(place(surface, "trade-box", 0, 8))
  local right = entities.register_trade_box(place(surface, "trade-box", 8, 8))
  local arm = place(surface, "burner-inserter", -1, 8)
  local record = entities.register_inserter(arm)
  add_order(left, 8201)
  add_order(right, 8202)
  ledger.credit(state.root().ledger, 8202, 20, "teleport test")
  trade.mark_box_dirty(left.box_id)
  trade.process_reconcile_queue(game.tick)
  assert(arm.disabled_by_script and record.budget_box_id == left.box_id)
  assert(not state.runtime().dirty_trade_box_ids[right.box_id])

  assert(arm.teleport({7.5, 8.5}, nil, true))
  assert(not arm.disabled_by_script and not record.budget_box_id, "teleport should release the old budget")
  assert(state.runtime().dirty_trade_box_ids[right.box_id], "teleport should wake an unwatched destination")
  trade.process_reconcile_queue(game.tick)
  assert(not arm.disabled_by_script and record.budget_box_id == right.box_id)
end

local function check_capacity(surface)
  local force = game.create_force("inserter-capacity-test")
  local box = entities.register_trade_box(place(surface, "trade-box", 0, 16))
  local arm = place(surface, "bulk-inserter", -1, 16, defines.direction.west, force)
  arm.inserter_stack_size_override = 1
  local incoming = entities.box_arms(box)
  local record = assert(incoming[1])
  local initial = record.natural_stack_size
  force.bulk_inserter_capacity_bonus = force.bulk_inserter_capacity_bonus + 4
  entities.box_arms(box)
  assert(record.natural_stack_size == initial + 4 and arm.inserter_stack_size_override == 1,
    "cached arm must see live capacity research without changing the player's cap")

  local behavior = arm.get_or_create_control_behavior()
  behavior.circuit_set_stack_size = true
  entities.box_arms(box)
  assert(not record.capacity_regular_bonus and not record.capacity_bulk_bonus and arm.inserter_stack_size_override == 1)
  behavior.circuit_set_stack_size = false
  entities.box_arms(box)
  assert(record.capacity_bulk_bonus == force.bulk_inserter_capacity_bonus and arm.inserter_stack_size_override == 1)
end

local function check_pending(surface)
  local box = entities.register_trade_box(place(surface, "trade-box", 0, 24))
  local order = add_order(box, 8203)
  local sweep_tick = game.tick - game.tick % constants.ticks.second
  local function capture(x, y)
    local arm = place(surface, "burner-inserter", x, y)
    local record = entities.register_inserter(arm)
    record.owner_player_index = 8204
    assert(arm.held_stack.set_stack({name = order.item_name, count = 1}))
    entities.capture_inserter_candidates(box, order, game.tick, {record})
    assert(state.runtime().pending_inserters[record.inserter_id])
    return record
  end
  local fresh = capture(-1, 24)
  local stale = capture(1, 24)
  local cleared = capture(0, 23)
  local removed = capture(0, 25)
  stale.last_seen_tick = sweep_tick - 2 * constants.ticks.second - 1
  local runtime = state.runtime()
  runtime.pending_inserters = nil
  assert(state.runtime().pending_inserters[fresh.inserter_id], "older saves must recover their in-flight deliveries")

  entities.clear_inserter_pending(cleared)
  assert(not runtime.pending_inserters[cleared.inserter_id])
  assert(removed.entity.destroy({raise_destroy = true}))
  assert(not runtime.pending_inserters[removed.inserter_id])
  assert(box.entity.destroy({raise_destroy = true}))
  local queue, queued_ids = runtime.dirty_trade_boxes, runtime.dirty_trade_box_ids
  trade.clear_reconcile_queue()
  trade.process_reconcile_queue(sweep_tick)
  runtime.dirty_trade_boxes, runtime.dirty_trade_box_ids = queue, queued_ids
  assert(not fresh.pending_box_id and not runtime.pending_inserters[fresh.inserter_id])
  assert(runtime.delivery_notification_cooldowns[fresh.inserter_id .. ":missing-box"] == sweep_tick)
  assert(not runtime.pending_inserters[stale.inserter_id]
    and not runtime.delivery_notification_cooldowns[stale.inserter_id .. ":missing-box"])
end

function tests.run()
  local surface = game.create_surface("inserter-tracking-test", {width = 128, height = 128})
  surface.generate_with_lab_tiles = true
  surface.request_to_generate_chunks({0, 0}, 1)
  surface.force_generate_chunk_requests()
  check_neighborhood(surface)
  check_teleport_event(surface)
  check_capacity(surface)
  check_pending(surface)
  game.delete_surface(surface)
  return {ok = true}
end

return tests
