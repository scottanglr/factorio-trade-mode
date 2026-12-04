local constants = {
  mod_name = "factorio-trade-mode",
  storage_version = 1,

  entity_name = "trade-box",
  item_name = "trade-box",
  shortcut_name = "trade-mode-open-panel",
  custom_input_name = "trade-mode-toggle-market",

  setting_enable_chart_tags = "trade-mode-enable-chart-tags",

  gui = {
    screen_root = "trade_mode_screen_root",
    main_tabs = "trade_mode_main_tabs",
    mod_button = "trade_mode_mod_button",
    hud_root = "trade_mode_hud_root",
    hud_balance = "trade_mode_hud_balance",
    market_filter = "trade_mode_market_filter",
    market_online_only = "trade_mode_market_online_only",
    market_results = "trade_mode_market_results",
    market_orders_table = "trade_mode_market_orders_table",
    contract_title = "trade_mode_contract_title",
    contract_description = "trade_mode_contract_description",
    contract_amount = "trade_mode_contract_amount",
    contract_list = "trade_mode_contract_list",
    contract_count = "trade_mode_contract_count",
    contract_feedback = "trade_mode_contract_feedback",
    contract_list_prefix = "trade_mode_contract_select_",
    buy_order_item = "trade_mode_buy_order_item",
    buy_order_price = "trade_mode_buy_order_price",
    buy_order_feedback = "trade_mode_buy_order_feedback",
    buy_order_fill_suggested = "trade_mode_buy_order_fill_suggested",
    buy_order_save = "trade_mode_buy_order_save",
    buy_order_cancel = "trade_mode_buy_order_cancel",
    buy_order_close = "trade_mode_buy_order_close",
    buy_order_toggle = "trade_mode_buy_order_toggle",
    buy_order_delete = "trade_mode_buy_order_delete",
    buy_order_reset_locks = "trade_mode_buy_order_reset_locks",
    trade_box_root = "trade_mode_trade_box_root",
    contract_create = "trade_mode_contract_create",
    contract_assign = "trade_mode_contract_assign",
    contract_unassign = "trade_mode_contract_unassign",
    contract_pay = "trade_mode_contract_pay",
    contract_delete = "trade_mode_contract_delete",
    market_tab = "trade_mode_market_tab",
    contracts_tab = "trade_mode_contracts_tab",
    economy_tab = "trade_mode_economy_tab",
    admin_tab = "trade_mode_admin_tab",
    admin_scroll = "trade_mode_admin_scroll",
    window_balance = "trade_mode_window_balance",
    selected_contract = "trade_mode_selected_contract",
    inserter_panel = "trade_mode_inserter_panel",
    inserter_accept_price = "trade_mode_inserter_accept_price",
    inserter_reset_pending = "trade_mode_inserter_reset_pending",
    inserter_debug_toggle = "trade_mode_inserter_debug_toggle",
    inserter_feedback = "trade_mode_inserter_feedback",
  },

  ubi = {
    base_income = 0,
    income_scale = 0.004,
    income_exponent = 0.85,
  },

  starter_rail_kit = {
    {name = "rail", count = 300},
    {name = "locomotive", count = 1},
    {name = "cargo-wagon", count = 5},
    {name = "train-stop", count = 2},
  },

  ore_names = {
    "iron-ore",
    "copper-ore",
    "coal",
    "stone",
    "uranium-ore",
  },

  ticks = {
    second = 60,
    ui_refresh = 30,
  },

  metrics = {
    retention_seconds = 300,
    graph_window_seconds = 300,
    graph_bucket_count = 12,
  },
}

return constants
