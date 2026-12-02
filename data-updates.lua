if mods["space-age"] then
  local containers = data.raw.container
  containers["trade-box"].surface_conditions = table.deepcopy(containers["steel-chest"].surface_conditions)
end
