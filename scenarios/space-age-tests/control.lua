local mod_name = "factorio-trade-mode"
local buyer_id = 201
local seller_id = 202
local chest_inventory = defines.inventory.chest
local charts = require("__factorio-trade-mode__.trade_mode.runtime.charts")
local state = require("__factorio-trade-mode__.trade_mode.runtime.state")

local function trade_call(name, ...)
  return remote.call(mod_name, name, ...)
end

local function build(surface, name, position, direction)
  local placement = {
    name = name,
    position = position,
    direction = direction,
    force = game.forces.player,
    raise_built = true,
  }
  assert(surface.can_place_entity(placement), "Cannot place " .. name .. " on " .. surface.name)
  return assert(surface.create_entity(placement))
end

local function create_order(surface, position, item_name)
  local box = build(surface, "trade-box", position)
  assert(trade_call("create_order", box.unit_number, buyer_id, item_name, 10).ok)
  return box, box.get_inventory(chest_inventory)
end

local function sell_manually(box, inventory, stack)
  assert(inventory.insert(stack) == stack.count)
  assert(trade_call("test_note_manual_insertion", box.unit_number, seller_id, stack.name, stack.count).ok)
  trade_call("reconcile_now")
end

local function check_planet_trade()
  local surface = game.planets.gleba.create_surface()
  surface.request_to_generate_chunks({0, 0}, 1)
  surface.force_generate_chunk_requests()
  for _, entity in ipairs(surface.find_entities_filtered({area = {{0, 0}, {2, 1}}})) do
    entity.destroy()
  end
  surface.set_tiles({
    {name = "landfill", position = {0, 0}},
    {name = "landfill", position = {1, 0}},
  })
  local box, inventory = create_order(surface, {0.5, 0.5}, "bioflux")
  assert(inventory.insert({name = "bioflux", quality = "uncommon", count = 1}) == 0)
  sell_manually(box, inventory, {name = "bioflux", count = 2, spoil_percent = 0.6})
  assert(trade_call("state_snapshot").balances[tostring(seller_id)] == 20)
  assert(inventory[1].spoil_percent > 0.59)

  local outgoing = build(surface, "inserter", {1.5, 0.5}, defines.direction.west)
  assert(outgoing.pickup_position.x == box.position.x and outgoing.pickup_position.y == box.position.y)
  assert(outgoing.held_stack.set_stack({name = "bioflux", quality = "uncommon", count = 1}))
  assert(trade_call("test_note_manual_insertion", box.unit_number, seller_id, "bioflux", 1).ok)
  trade_call("reconcile_now")
  assert(trade_call("state_snapshot").balances[tostring(seller_id)] == 20, "A higher-quality pickup from the box must not generate a payout")

  assert(trade_call("update_order_status", box.unit_number, "paused").ok)
  sell_manually(box, inventory, {name = "bioflux", count = 1, spoil_percent = 0.6})
  local spills = surface.find_entities_filtered({position = box.position, radius = 2, type = "item-entity"})
  assert(#spills == 1 and spills[1].stack.name == "bioflux" and spills[1].stack.spoil_percent > 0.59)
  assert(inventory.get_item_count("bioflux") == 2)
end

local function check_platform_placement()
  local platform = assert(game.forces.player.create_space_platform({
    name = "Trade test",
    planet = "nauvis",
    starter_pack = "space-platform-starter-pack",
  }))
  assert(platform.apply_starter_pack(true))
  local chest_conditions = prototypes.entity["steel-chest"].surface_conditions
  local blocked = false
  for _, name in ipairs({"trade-box", "trade-sell-chest", "trade-sink-chest"}) do
    local conditions = prototypes.entity[name].surface_conditions
    assert(#conditions == #chest_conditions)
    for index, condition in ipairs(chest_conditions) do
      local actual = conditions[index]
      assert(actual.property == condition.property and actual.min == condition.min and actual.max == condition.max)
    end
  end
  for _, condition in ipairs(chest_conditions) do
    local value = platform.surface.get_property(condition.property)
    blocked = blocked or (condition.min and value < condition.min) or (condition.max and value > condition.max)
  end
  assert(blocked, "Trade boxes should follow the Space Age chest placement rules")
end

local function check_chart_upgrade()
  local player = {valid = true, index = 1}
  local camera
  local parent = {
    add = function(properties)
      camera = properties
      return {style = {}}
    end,
  }
  assert(charts.render_series_camera(player, parent, "trade", {1, 3, 2}))
  local chart_state = state.runtime().charts
  local surface = chart_state.surface_data.surface
  local render_state = chart_state.render_states_by_player[player.index].trade
  assert(camera.type == "camera" and camera.surface_index == surface.index and camera.zoom > 0)
  assert(#render_state.line_ids > 0)

  local chunk = render_state.chunk
  surface.set_tiles({{name = "lab-dark-1", position = chunk.coord}}, false)
  surface.always_day = false
  assert(surface.get_tile(chunk.coord).name == "lab-dark-1")
  charts.initialize()
  assert(surface.always_day and surface.get_tile(chunk.coord).name == "out-of-map")
  assert(charts.render_series_camera(player, parent, "trade", {2, 4, 3}))
  charts.destroy_player_state(player.index)
end

script.on_event(defines.events.on_tick, function(event)
  if event.tick == 1 then
    assert(script.active_mods["space-age"], "Enable Space Age to run this scenario")
    trade_call("credit_player", buyer_id, 100)
    check_planet_trade()
    check_platform_placement()
    check_chart_upgrade()
    log("SPACE_AGE_TRADE_TESTS_PASSED")
  end
end)
