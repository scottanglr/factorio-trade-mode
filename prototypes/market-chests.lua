local function add_chest(name, tint, input_only)
  local chest = table.deepcopy(data.raw.container["trade-box"])
  local item = table.deepcopy(data.raw.item["trade-box"])
  local recipe = table.deepcopy(data.raw.recipe["trade-box"])
  chest.name, item.name, recipe.name = name, name, name
  chest.minable.result, item.place_result, recipe.results[1].name = name, name, name
  chest.localised_name, item.localised_name = {"entity-name." .. name}, {"item-name." .. name}
  chest.localised_description, item.localised_description = {"entity-description." .. name}, {"entity-description." .. name}
  item.order = item.order .. "-" .. name
  chest.icons[1].tint, item.icons[1].tint = tint, tint
  for _, layer in ipairs(chest.picture.layers) do
    if not layer.draw_as_shadow then layer.tint = tint end
  end
  if input_only then
    -- Paid stock leaves only through checkout or a paid inserter hand.
    table.insert(chest.flags, "no-automated-item-removal")
    chest.fast_replaceable_group = nil
  end
  data:extend({chest, item, recipe})
end

add_chest("trade-sell-chest", {r = 0.45, g = 0.75, b = 1}, true)
add_chest("trade-sink-chest", {r = 1, g = 0.67, b = 0.28}, false)

-- The release archive excludes tests. Keep legacy fixtures out of normal games.
local testing = pcall(require, "tests.legacy_prototypes")
for _, name in ipairs({"trade-box", "trade-sell-chest"}) do
  if testing then
    data.raw.recipe[name].enabled = false
    data.raw.recipe[name].hidden = true
    data.raw.item[name].hidden = true
    data.raw.container[name].hidden = true
  else
    data.raw.recipe[name] = nil
    data.raw.item[name] = nil
    data.raw.container[name] = nil
  end
end
