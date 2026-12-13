local ledger = require("trade_mode.core.ledger")
local metrics = require("trade_mode.core.metrics")
local util = require("trade_mode.core.util")
local state = require("trade_mode.runtime.state")
local pickups = require("trade_mode.runtime.pickups")
local trade = require("trade_mode.runtime.trade")
local prices = require("trade_mode.suggested-prices-config")

local shops = {sell = "trade-sell-chest", sink = "trade-sink-chest"}

function shops.book(force)
  local runtime = state.runtime()
  runtime.price_books = runtime.price_books or {}
  local books = runtime.price_books
  books[force.index] = books[force.index] or {buy = {}, sell = {}, sellers = {}}
  return books[force.index]
end

function shops.container(e)
  return e and e.valid and (e.type=="container" or e.type=="cargo-wagon") and e.name~=shops.sink and e.name~="trade-box"
end

function shops.inventory(e)
  return e.get_inventory(e.type=="cargo-wagon" and defines.inventory.cargo_wagon or defines.inventory.chest)
end

function shops.can_use_inventory(entity, force)
  return entity.force == force or entity.force.is_friend(force)
end

-- Fast transfer runs before its notification. Lock the native interaction while
-- a non-friendly player targets private stock, and restore only locks we acquired.
function shops.guard_selection()
  local runtime = state.runtime()
  local locks = runtime.selection_locks or {}
  local selected = {}
  for _, player in pairs(game.connected_players) do
    local e = player.selected
    if shops.container(e) and not runtime.market_chests[e.unit_number] and not shops.can_use_inventory(e, player.force) then
      local id = e.unit_number
      selected[id] = true
      if e.operable then
        locks[id] = e
        e.operable = false
      end
    end
  end
  for id, e in pairs(locks) do
    if not selected[id] then
      if e.valid and not runtime.market_chests[id] then e.operable = true end
      locks[id] = nil
    end
  end
  runtime.selection_locks = locks
end

function shops.register(entity)
  local chests = state.runtime().market_chests
  local id = entity.unit_number
  if not chests[id] then pickups.changed(entity) end
  local shop = chests[id] or {entity = entity, prices = {}, sellers = {}, paid = 0}
  chests[id] = shop
  -- Direct transfers would bypass checkout. The shop opens through the normal open control.
  if entity.name ~= shops.sink then
    local book = shops.book(entity.force)
    shop.prices, shop.sellers = book.sell, book.sellers
    if shop.was_minable == nil then shop.was_minable = entity.minable_flag end
    entity.operable = false
    entity.minable_flag = shop.was_minable ~= false and shops.inventory(entity).is_empty()
  end
  return shop
end

local function source(arm)
  return arm.pickup_target or arm.surface.find_entities_filtered{position=arm.pickup_position,type={"container","cargo-wagon"},limit=1}[1]
end

function shops.at_pickup(arm)
  local e=source(arm)
  if shops.container(e) then return state.runtime().market_chests[e.unit_number] end
end

function shops.rate()
  return settings.global["trade-mode-sink-rate"].value
end

function shops.whole_gold(value)
  return math.floor(value + 1e-10)
end

local function consume(shop)
  local chest = shop.entity
  local wallet = state.wallet_id_for_force(chest.force.name)
  local rate = shops.rate()
  local inventory = shops.inventory(chest)
  if not wallet or rate == 0 or inventory.is_empty() then return end
  local value = 0
  for slot = 1, #inventory do
    local stack = inventory[slot]
    if stack.valid_for_read and prices[stack.name] then
      local amount = prices[stack.name] * stack.count
      value = value + amount
      shop.history = shop.history or {}
      table.insert(shop.history, 1, string.format("[item=%s] × %d     %.2f gold", stack.name, stack.count, amount * rate))
      shop.history[6] = nil
      stack.clear()
    end
  end
  if value == 0 then return end
  local fractions = state.runtime().sink_remainders
  local total = value * rate + (fractions[wallet] or 0)
  -- Three separate one-third payments must settle to the same whole gold as a batch.
  local gold = shops.whole_gold(total)
  fractions[wallet] = math.max(0, total - gold)
  if gold > 0 then
    ledger.credit(state.root().ledger, wallet, gold, "sink")
    metrics.record_team_amount(state.root().metrics, "sink", state.current_second(), chest.force.name, gold)
    shop.paid = shop.paid + gold
    for _, player in pairs(chest.force.connected_players) do
      if player.opened == chest then
        player.create_local_flying_text{position = chest.position, text = "+" .. gold .. " gold", color = {1, 0.8, 0.2}}
      end
    end
    trade.mark_orders_for_wallet_dirty(wallet)
  end
end

function shops.deposit(event)
  local e = event.entity
  if e and e.valid and e.name == shops.sink then consume(shops.register(e)) end
end

function shops.set_price(shop, player, item, price)
  if shop.entity.force ~= player.force or not prototypes.item[item] then return false end
  if price ~= nil and (not util.is_positive_integer(price) or price > 2147483647) then return false end
  shop.prices[item] = price
  shop.sellers[item] = price and player.index
  return true
end

-- Split only for the duration of the transfer. Passing the actual stack preserves
-- quality, spoilage, durability, equipment and other per-stack data.
local function move(source, limit, inventory, hand)
  local original = source.count
  source.count = math.min(original, limit)
  local moved
  if hand then
    moved = hand.set_stack(source) and source.count or 0
  else
    moved = inventory.insert(source)
  end
  source.count = original - moved
  return moved
end

local function in_reach(player, chest)
  return player.controller_type ~= defines.controllers.remote and player.can_reach_entity(chest)
end

function shops.stock(shop, player, item, count)
  if player.force ~= shop.entity.force or not in_reach(player, shop.entity) then return 0 end
  local inventory = player.get_main_inventory()
  if not inventory or not util.is_positive_integer(count) then return 0 end
  local target = shops.inventory(shop.entity)
  local moved = 0
  for i = 1, #inventory do
    local stack = inventory[i]
    if stack.valid_for_read and stack.name == item and stack.quality.name == "normal" then
      moved = moved + move(stack, count - moved, target)
      if moved == count then break end
    end
  end
  if moved > 0 then shop.entity.minable_flag = false end
  return moved
end

local function checkout(shop, force, actor, item, quality, requested, expected, inventory, hand)
  local chest = shop.entity
  if state.runtime().market_chests[chest.unit_number] ~= shop or (chest.type=="cargo-wagon" and chest.speed~=0) then return 0,"unavailable" end
  local owner = chest.force == force
  local price = shop.prices[item]
  if not owner and (quality ~= "normal" or not price or price ~= expected) then return 0, "price-changed" end
  if not util.is_positive_integer(requested) then return 0, "invalid-count" end
  local buyer = state.wallet_id_for_force(force.name)
  local seller = state.wallet_id_for_force(chest.force.name)
  if not buyer or not seller then return 0, "unavailable" end
  local root = state.root()
  if not owner then
    local affordable = math.floor(ledger.get_balance(root.ledger, buyer) / price)
    if affordable < requested and not hand then return 0, "no-gold" end
    requested = math.min(requested, affordable)
    if requested == 0 then return 0, "no-gold" end
  end
  local stock = shops.inventory(chest)
  local moved = 0
  for slot = 1, #stock do
    local stack = stock[slot]
    if stack.valid_for_read and stack.name == item and stack.quality.name == quality then
      moved = moved + move(stack, requested - moved, inventory, hand)
      if hand or moved == requested then break end
    end
  end
  if moved == 0 then return 0, "unavailable" end
  chest.minable_flag = shop.was_minable ~= false and stock.is_empty()
  if not owner then
    local total = moved * price
    -- No other script can spend from this wallet between the balance check and transfer.
    assert(ledger.transfer(root.ledger, buyer, seller, total, "sell_chest:" .. item).ok)
    metrics.record_trade(root.metrics, state.current_second(), total, actor, shop.sellers[item], force.name, chest.force.name)
    trade.mark_orders_for_wallet_dirty(seller)
  end
  return moved
end

function shops.take(shop, player, item, quality, count, price)
  local inventory = player.get_main_inventory()
  if not inventory or not in_reach(player, shop.entity) then return 0, "out-of-reach" end
  return checkout(shop, player.force, player.index, item, quality, count, price, inventory)
end

function shops.filter_slot(arm, item)
  local free
  for slot = 1, arm.filter_slot_count do
    local filter = arm.get_filter(slot)
    if not filter then
      free = free or slot
    elseif filter.name == item then
      return slot, true
    end
  end
  return free, false
end

function shops.set_filter(arm, item, enabled)
  local behavior = arm.get_control_behavior()
  if behavior and behavior.circuit_set_filters then return false end
  local slot, selected = shops.filter_slot(arm, item)
  if not slot then return not enabled end
  if enabled then
    if arm.use_filters and arm.inserter_filter_mode == "blacklist" then return false end
    arm.set_filter(slot, item)
    arm.use_filters = true
    arm.inserter_filter_mode = "whitelist"
  elseif selected then
    arm.set_filter(slot, nil)
  end
  return true
end

function shops.approval(arm, shop)
  local approval = state.runtime().shop_arms[arm.unit_number]
  if approval and approval.chest == shop.entity.unit_number and approval.force == arm.force.index then return approval end
end

function shops.accept(arm, player, shop, item, expected, enabled)
  if arm.force ~= player.force or shops.at_pickup(arm) ~= shop or shop.prices[item] ~= expected then return false end
  if not shops.set_filter(arm, item, enabled) then return false end
  local approval = shops.approval(arm, shop) or {
    arm = arm, chest = shop.entity.unit_number, force = arm.force.index, prices = {}, next_slot = 1,
  }
  approval.prices[item] = enabled and expected or nil
  approval.actor = player.index
  state.runtime().shop_arms[arm.unit_number] = next(approval.prices) and approval or nil
  return true
end

local function supply_arm(shop, approval)
  local arm = approval.arm
  if arm.held_stack.valid_for_read or not arm.active or arm.disabled_by_script or arm.disabled_by_control_behavior
    then return end
  if arm.energy <= 0 and not (arm.burner and (arm.burner.remaining_burning_fuel > 0 or not arm.get_fuel_inventory().is_empty())) then return end
  local candidates = {}
  local filters = {}
  if arm.use_filters then
    for i = 1, arm.filter_slot_count do
      local f = arm.get_filter(i)
      if f and (not f.quality or f.quality == "normal") then filters[f.name] = true end
    end
  end
  for name in pairs(approval.prices) do
    if not arm.use_filters or (filters[name] == true) == (arm.inserter_filter_mode == "whitelist") then
      candidates[#candidates + 1] = name
    end
  end
  table.sort(candidates)
  local slots = #candidates
  for offset = 0, slots - 1 do
    local slot = (approval.next_slot - 1 + offset) % slots + 1
    local item = candidates[slot]
    local price, limit = shop.prices[item], approval.prices[item]
    if price and limit and price <= limit then
      local target = arm.drop_target
      if not target or target.type == "transport-belt" or target.type == "underground-belt"
        or target.type == "splitter" or target.can_insert({name = item, count = 1}) then
        local moved = checkout(shop, arm.force, approval.actor, item, "normal", arm.inserter_target_pickup_count,
          price, nil, arm.held_stack)
        if moved > 0 then
          approval.next_slot = slot % slots + 1
          return
        end
      end
    end
  end
end

function shops.tick(tick)
  local runtime = state.runtime()
  if tick % 15 == 0 then
    shops.guard_selection()
    for id, shop in pairs(runtime.market_chests) do
      if not shop.entity.valid then
        runtime.market_chests[id] = nil
      elseif shop.entity.name == shops.sink then
        consume(shop)
      else
        local empty = shop.was_minable ~= false and shops.inventory(shop.entity).is_empty()
        if shop.entity.minable_flag ~= empty then shop.entity.minable_flag = empty end
      end
    end
  end
  local pending = pickups.pending(runtime, tick)
  for id, entry in pairs(runtime.shop_arms) do
    if pending[id] then entry.target = nil else pending[id] = entry.arm end
  end
  for id, arm in pairs(pending) do
    if arm.valid then
      local entry = runtime.shop_arms[id]
      local target = entry and entry.target
      if target and target.valid then
        -- Native pickup_target can be nil across forces. Reuse the resolved
        -- source until an event, movement or the staggered audit invalidates it.
        local pickup = arm.pickup_position
        if pickup.x ~= entry.pickup_x or pickup.y ~= entry.pickup_y then
          pickups.changed(arm)
          target = nil
        else
          local pos = target.position
          if pos.x ~= entry.x or pos.y ~= entry.y or target.surface ~= arm.surface then target = nil end
        end
      else
        target = nil
      end
      target = arm.pickup_target or target or source(arm)
      local container = shops.container(target)
      local shop = container and runtime.market_chests[target.unit_number]
      if container and target.force ~= arm.force and (shop or not shops.can_use_inventory(target, arm.force))
        and (target.type ~= "cargo-wagon" or target.speed == 0) then
        entry = entry or {next_slot=1}
        runtime.shop_arms[id] = entry
        if entry.target ~= target then
          local pos, pickup = target.position, arm.pickup_position
          entry.target, entry.x, entry.y = target, pos.x, pos.y
          entry.pickup_x, entry.pickup_y = pickup.x, pickup.y
        end
        entry.arm, entry.force, entry.chest = arm, arm.force.index, target.unit_number
        entry.prices = shops.book(arm.force).buy
        if shop and next(entry.prices) then
          if entry.blocked then
            arm.disabled_by_script = false
            entry.blocked = false
          end
          supply_arm(shop, entry)
        end
        if not arm.held_stack.valid_for_read and not arm.disabled_by_script then
          arm.disabled_by_script = true
          entry.blocked = true
        end
      else
        if entry and entry.blocked then arm.disabled_by_script = false end
        runtime.shop_arms[id] = nil
      end
    else
      runtime.shop_arms[id] = nil
    end
  end
end

return shops
