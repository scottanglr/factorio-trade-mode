if mods["space-age"] then
  local containers = data.raw.container
  for _, name in ipairs({"trade-box", "trade-sell-chest", "trade-sink-chest"}) do
    if containers[name] then
      containers[name].surface_conditions = table.deepcopy(containers["steel-chest"].surface_conditions)
    end
  end
end
