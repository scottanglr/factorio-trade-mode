data:extend({
  {
    type = "double-setting",
    name = "trade-mode-sink-rate",
    setting_type = "runtime-global",
    default_value = 1 / 3,
    minimum_value = 0,
    maximum_value = 1,
    order = "b",
  },
  {
    type = "bool-setting",
    name = "trade-mode-enable-chart-tags",
    setting_type = "runtime-global",
    default_value = true,
    order = "a",
  },
  {
    type = "bool-setting",
    name = "trade-mode-enable-wallet-writes",
    setting_type = "runtime-global",
    default_value = false,
    order = "c",
  },
})

