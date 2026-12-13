local constants = require("trade_mode.runtime.constants")
local contracts = require("trade_mode.core.contracts")
local charts_runtime = require("trade_mode.runtime.charts")
local economy = require("trade_mode.runtime.economy")
local entities = require("trade_mode.runtime.entities")
local format = require("trade_mode.runtime.format")
local inserter_stats = require("trade_mode.core.inserter_stats")
local ledger = require("trade_mode.core.ledger")
local metrics = require("trade_mode.core.metrics")
local graph_series = require("trade_mode.graph.series")
local notifications = require("trade_mode.runtime.notifications")
local orders = require("trade_mode.core.orders")
local pricing = require("trade_mode.core.pricing")
local runtime_state = require("trade_mode.runtime.state")
local util = require("trade_mode.core.util")
local trade = require("trade_mode.runtime.trade")
local shop_gui = require("trade_mode.runtime.shop_gui")
local shops = require("trade_mode.runtime.shops")
local mod_gui = require("__core__.lualib.mod-gui")

local suggested_prices = require("trade_mode.suggested-prices-config")

local gui = {}

local MARKET_SCROLL = "trade_mode_market_scroll"
local MARKET_SUMMARY = "trade_mode_market_summary"
local TRADE_BOX_SUGGESTED = "trade_mode_suggested_price_label"
local TRADE_BOX_STATUS = "trade_mode_status_label"
local TRADE_BOX_STORED = "trade_mode_stored_count_label"
local TRADE_BOX_LAST_TRADE = "trade_mode_last_trade_label"
local TRADE_BOX_TOTAL = "trade_mode_total_traded_label"
local TRADE_BOX_LOCK_SUMMARY = "trade_mode_trade_box_lock_summary"
local TRADE_BOX_LOCK_ROWS = "trade_mode_trade_box_lock_rows"
local UBI_SETTINGS = "trade_mode_ubi_settings"
local UBI_BASE = "trade_mode_ubi_base"
local UBI_SCALE = "trade_mode_ubi_scale"
local UBI_SAVE = "trade_mode_ubi_save"
local UBI_FEEDBACK = "trade_mode_ubi_feedback"
local ECONOMY_GRAPHS = "trade_mode_economy_graphs"
local INSERTER_CONTENT = "trade_mode_inserter_content"
local LEGACY_CONTROLLER_ROOT = "trade_mode_controller_root"
local FEEDBACK_COLORS = {
  error = {r = 1, g = 0.34, b = 0.34},
  success = {r = 0.62, g = 0.95, b = 0.62},
  info = {r = 0.82, g = 0.82, b = 0.82},
}
local GRAPH_WINDOW_SECONDS = constants.metrics.graph_window_seconds
local GRAPH_BUCKET_COUNT = constants.metrics.graph_bucket_count
local GRAPH_BUCKET_SECONDS = math.max(1, math.floor(GRAPH_WINDOW_SECONDS / GRAPH_BUCKET_COUNT))
local GRAPH_WINDOW_MINUTES = math.max(1, math.floor(GRAPH_WINDOW_SECONDS / constants.ticks.second))
local ECONOMY_LAYOUT = {
  headline_graph_stack_direction = "vertical",
  headline_graph_width = 720,
  headline_graph_height = 170,
  player_graph_width = 720,
  player_graph_height = 170,
}
local INSERTER_PANEL_LAYOUT = {
  minimal_width = 340,
  anchor = {
    gui = defines.relative_gui_type.inserter_gui,
    position = defines.relative_gui_position.right,
    type = "inserter",
  },
}

local function root()
  return runtime_state.root()
end

local function localised(key, ...)
  local message = {"trade-mode." .. key}
  local args = {...}
  for index = 1, #args do
    message[#message + 1] = args[index]
  end
  return message
end

local function player_force_name(player)
  return player and player.valid and player.force.name or nil
end

local function localised_status(status)
  return localised("status-" .. (status or "unknown"))
end

local function localised_error(error_code)
  return localised("error-" .. (error_code or "unknown"))
end

local function ui_state(player_index)
  local runtime = runtime_state.runtime()
  runtime.player_ui[player_index] = runtime.player_ui[player_index] or {
    market_filter = "",
    selected_contract_id = nil,
    contract_list_ids = {},
    contract_title = "",
    contract_description = "",
    contract_amount = "",
    trade_box_feedback = nil,
    contract_feedback = nil,
    selected_main_tab = 1,
    inserter_debug_visible = false,
    inserter_feedback = nil,
  }
  return runtime.player_ui[player_index]
end

local function destroy_if_present(container, name)
  if container[name] then
    container[name].destroy()
  end
end

local function destroy_named_panel(player, name)
  destroy_if_present(player.gui.left, name)
  destroy_if_present(player.gui.relative, name)
  destroy_if_present(player.gui.screen, name)
end

local function destroy_if_present_anywhere(player, name)
  destroy_if_present(player.gui.top, name)
  destroy_if_present(player.gui.left, name)
  destroy_if_present(player.gui.center, name)
  destroy_if_present(player.gui.goal, name)
  destroy_if_present(player.gui.relative, name)
  destroy_if_present(player.gui.screen, name)
end

local function find_descendant(root_element, target_name)
  if not root_element or not root_element.valid then
    return nil
  end
  if root_element.name == target_name then
    return root_element
  end
  for _, child in pairs(root_element.children) do
    local found = find_descendant(child, target_name)
    if found then
      return found
    end
  end
  return nil
end

local function clear_children(element)
  for _, child in pairs(element.children) do
    child.destroy()
  end
end

local function split_lines(text)
  local lines = {}
  if not text or text == "" then
    return lines
  end

  for line in string.gmatch(text .. "\n", "(.-)\n") do
    lines[#lines + 1] = line
  end

  return lines
end

local function parse_numeric_text(text)
  local number = tonumber(text)
  if not number or number >= math.huge or number <= 0 or number ~= math.floor(number) then
    return nil
  end
  return number
end

local function humanize_status(status)
  if not status or status == "" then
    return "Unknown"
  end
  local words = {}
  for chunk in string.gmatch(status, "[^_]+") do
    words[#words + 1] = chunk:gsub("^%l", string.upper)
  end
  return table.concat(words, " ")
end

local function item_caption(item_name)
  local prototype = prototypes and prototypes.item and prototypes.item[item_name]
  local name = prototype and prototype.localised_name or item_name
  local sprite_path = "item/" .. item_name
  local icon = helpers.is_valid_sprite_path(sprite_path) and ("[img=" .. sprite_path .. "] ") or ""
  return {"", icon, name}
end

local function describe_entity_target(entity)
  if not entity or not entity.valid then
    return localised("none")
  end
  if entity.name == constants.entity_name and entity.unit_number then
    return entities.describe_box(util.id_key(entity.unit_number))
  end
  return format.position(entity)
end

local function bool_text(value)
  return value and "true" or "false"
end

local function held_stack_caption(inserter_entity)
  local held_stack = inserter_entity and inserter_entity.valid and inserter_entity.held_stack or nil
  if held_stack and held_stack.valid_for_read then
    return {"", item_caption(held_stack.name), " x", tostring(held_stack.count)}
  end
  return localised("none")
end

local function current_box_record(player)
  local record = runtime_state.runtime().players[player.index]
  if not record or not record.opened_trade_box_id then
    return nil
  end
  return runtime_state.runtime().trade_boxes[record.opened_trade_box_id]
end

local function buy_order_panel(player)
  return player.gui.relative[constants.gui.trade_box_root] or player.gui.left[constants.gui.trade_box_root]
end

local function inserter_panel(player)
  return player.gui.relative[constants.gui.inserter_panel] or player.gui.left[constants.gui.inserter_panel]
end

local function current_inserter_entity(player)
  local opened = player.opened
  if (type(opened) == "table" or type(opened) == "userdata")
    and opened.valid and opened.object_name == "LuaEntity" and opened.type == "inserter" then
    return opened
  end
  return nil
end

local function add_entity_panel(player, spec)
  if player.controller_type == defines.controllers.remote then
    spec.anchor = nil
    return player.gui.left.add(spec)
  end
  return player.gui.relative.add(spec)
end

local function main_frame(player)
  return player.gui.screen[constants.gui.screen_root]
end

local function main_element(player, name)
  return find_descendant(main_frame(player), name)
end

local function destroy_legacy_mod_button(player)
  local flow = mod_gui.get_button_flow(player)
  if flow and flow.valid then
    destroy_if_present(flow, constants.gui.mod_button)
    destroy_if_present(flow, LEGACY_CONTROLLER_ROOT)
  end
  destroy_if_present_anywhere(player, LEGACY_CONTROLLER_ROOT)
end

local function main_tab_count(player)
  return 5
end

local function set_main_shortcut_toggled(player, toggled)
  if player and player.valid then
    player.set_shortcut_toggled(constants.shortcut_name, toggled)
  end
end

local function set_feedback(player, key, level, text)
  local ui = ui_state(player.index)
  if text == nil then
    ui[key] = nil
    return
  end

  ui[key] = {
    level = level or "info",
    text = text,
  }
end

local function apply_feedback(element, feedback)
  if not element or not element.valid then
    return
  end

  if feedback and feedback.text ~= "" then
    element.caption = feedback.text
    element.visible = true
    element.style.font_color = FEEDBACK_COLORS[feedback.level] or FEEDBACK_COLORS.info
  else
    element.caption = ""
    element.visible = false
  end
end

local function set_text_if_changed(element, text)
  if element and element.valid and element.text ~= text then
    element.text = text
  end
end

local function add_horizontal_pusher(parent, style_name)
  local widget = parent.add({type = "empty-widget"})
  if style_name then
    widget.style = style_name
  end
  widget.style.horizontally_stretchable = true
  return widget
end

local function player_balance(player)
  return runtime_state.player_balance(player.index)
end

local function balance_caption(player)
  return format.localised_money(player_balance(player))
end

local function hud_panel(player)
  local flow = mod_gui.get_button_flow(player)
  if flow and flow.valid and flow[constants.gui.hud_root] then
    return flow[constants.gui.hud_root]
  end
  return player.gui.relative[constants.gui.hud_root] or player.gui.left[constants.gui.hud_root]
end

local function hud_panel_is_complete(panel)
  return
    panel and
    panel.valid and
    find_descendant(panel, constants.gui.mod_button) ~= nil and
    find_descendant(panel, constants.gui.hud_balance) ~= nil
end

function gui.has_hud(player)
  return hud_panel_is_complete(hud_panel(player))
end

local function ensure_hud_panel(player)
  local panel = hud_panel(player)
  if hud_panel_is_complete(panel) then
    return panel
  end
  if panel and panel.valid then
    -- Older builds could leave behind a partially-created HUD root after a GUI
    -- error during player creation. Rebuild the container so the button and
    -- balance label come back without requiring the player to recreate the save.
    panel.destroy()
  end

  local flow = mod_gui.get_button_flow(player)
  panel = flow.add({
    type = "flow",
    name = constants.gui.hud_root,
    direction = "horizontal",
  })
  panel.style.vertical_align = "center"
  panel.style.horizontal_spacing = 8

  local button = panel.add({
    type = "button",
    name = constants.gui.mod_button,
    caption = localised("economy"),
    tooltip = localised("trade-market"),
  })
  button.style.minimal_width = 110

  local money = panel.add({
    type = "label",
    name = constants.gui.hud_balance,
    style = "caption_label",
    caption = "",
  })
  money.style.single_line = true
  money.style.vertical_align = "center"
  money.style.left_margin = 2

  return panel
end

local function add_window_titlebar(frame, title)
  local titlebar = frame.add({type = "flow", direction = "horizontal"})
  titlebar.drag_target = frame
  titlebar.style.horizontal_spacing = 8
  local title_label = titlebar.add({type = "label", style = "frame_title", caption = title})
  title_label.ignored_by_interaction = true
  local drag_handle = add_horizontal_pusher(titlebar, "draggable_space_header")
  drag_handle.style.height = 24
  drag_handle.style.right_margin = 4
  drag_handle.ignored_by_interaction = true
  titlebar.add({
    type = "sprite-button",
    name = "trade_mode_close_main",
    style = "frame_action_button",
    sprite = "utility/close",
    hovered_sprite = "utility/close_black",
    clicked_sprite = "utility/close_black",
    tooltip = {"gui.close-instruction"},
  })
end

local function add_panel_titlebar(frame, title, close_name)
  local titlebar = frame.add({type = "flow", direction = "horizontal"})
  titlebar.style.horizontal_spacing = 8
  local title_label = titlebar.add({type = "label", style = "frame_title", caption = title})
  title_label.ignored_by_interaction = true
  local drag_handle = add_horizontal_pusher(titlebar, "draggable_space_header")
  drag_handle.style.height = 24
  drag_handle.ignored_by_interaction = true
  titlebar.add({
    type = "sprite-button",
    name = close_name,
    style = "frame_action_button",
    sprite = "utility/close",
    hovered_sprite = "utility/close_black",
    clicked_sprite = "utility/close_black",
    tooltip = {"gui.close-instruction"},
  })
end

local function add_section(parent, title, content_name)
  local wrapper = parent.add({type = "flow", direction = "vertical"})
  wrapper.style.horizontally_stretchable = true
  local header = wrapper.add({type = "frame", style = "subheader_frame"})
  header.style.horizontally_stretchable = true
  header.add({type = "label", style = "subheader_caption_label", caption = title})
  local body = wrapper.add({type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical"})
  body.style.horizontally_stretchable = true
  local content = body.add({type = "flow", direction = "vertical", name = content_name})
  content.style.horizontally_stretchable = true
  content.style.vertical_spacing = 8
  return wrapper, content, header
end

local function add_detail_row(parent, label, value)
  local row = parent.add({type = "flow", direction = "horizontal"})
  row.style.horizontal_spacing = 8
  row.style.vertical_align = "center"
  row.add({type = "label", style = "caption_label", caption = label})
  row.add({type = "label", caption = value})
end

local function add_wrapped_detail_row(parent, label, value)
  local row = parent.add({type = "flow", direction = "horizontal"})
  row.style.horizontal_spacing = 8
  row.style.vertical_align = "top"

  local label_element = row.add({type = "label", style = "caption_label", caption = label})
  label_element.style.minimal_width = 116

  local value_element = row.add({type = "label", caption = value})
  value_element.style.single_line = false
  value_element.style.horizontally_stretchable = true
end

local function add_wrapped_label(parent, style_name, caption)
  local spec = {type = "label", caption = caption}
  if style_name then
    spec.style = style_name
  end
  local label = parent.add(spec)
  label.style.single_line = false
  label.style.horizontally_stretchable = true
  return label
end

local function add_report_lines(parent, text, min_height)
  local scroll = parent.add({
    type = "scroll-pane",
    direction = "vertical",
    vertical_scroll_policy = "auto-and-reserve-space",
  })
  scroll.style.horizontally_stretchable = true
  scroll.style.vertically_stretchable = true
  scroll.style.minimal_height = min_height or 150

  local content = scroll.add({type = "flow", direction = "vertical"})
  content.style.horizontally_stretchable = true
  content.style.vertical_spacing = 4

  local lines = split_lines(text)
  for index, line in ipairs(lines) do
    add_wrapped_label(content, index == 1 and "bold_label" or "caption_label", line ~= "" and line or " ")
  end

  if #lines == 0 then
    content.add({type = "label", style = "caption_label", caption = localised("none")})
  end

  return scroll
end

local function add_metric_card(parent, title, value, note)
  local card = parent.add({type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical"})
  card.style.minimal_width = 170
  card.style.horizontally_stretchable = true
  local body = card.add({type = "flow", direction = "vertical"})
  body.style.horizontally_stretchable = true
  body.style.vertical_spacing = 4
  body.add({type = "label", style = "caption_label", caption = title})
  body.add({type = "label", style = "bold_label", caption = value})
  if note then
    body.add({type = "label", style = "caption_label", caption = note})
  end
end

local function refresh_mod_button(player)
  destroy_legacy_mod_button(player)
  if player and player.valid then
    player.set_shortcut_available(constants.shortcut_name, true)
  end
  local panel = ensure_hud_panel(player)
  local label = find_descendant(panel, constants.gui.hud_balance)
  if label then
    label.caption = balance_caption(player)
  end
end

local function round_money_value(amount)
  local value = tonumber(amount) or 0
  if value >= 0 then
    return math.floor(value + 0.5)
  end
  return math.ceil(value - 0.5)
end

local function rounded_localised_money(amount)
  return format.localised_money(round_money_value(amount))
end

local function refresh_window_balance(player)
  local label = main_element(player, constants.gui.window_balance)
  if label then
    label.caption = balance_caption(player)
  end
end

local function add_two_column_header(table_element, left, right)
  table_element.add({type = "label", style = "bold_label", caption = left})
  table_element.add({type = "label", style = "bold_label", caption = right})
end

local TEAM_FILTERS = "trade_mode_graph_teams"
local TEAM_GRAPHS = {"income", "sales", "purchases", "ubi", "sink", "ore"}

local function selected_graph_teams(player, container)
  local ui = ui_state(player.index)
  ui.hidden_teams = ui.hidden_teams or {}
  local names = {}
  for name in pairs(game.forces) do
    if runtime_state.wallet_id_for_force(name) then names[#names + 1] = name end
  end
  table.sort(names)
  local controls = container[TEAM_FILTERS]
  if not controls then
    controls = container.add({type = "flow", direction = "vertical", name = TEAM_FILTERS})
    controls.add({type = "label", style = "bold_label", caption = localised("compare-teams")})
    controls.add({type = "table", name = "choices", column_count = 4})
    controls.add({type = "label", caption = localised("graph-window-note", GRAPH_BUCKET_SECONDS, GRAPH_WINDOW_MINUTES)})
  end
  local choices = controls.choices
  local key = helpers.table_to_json(names)
  if choices.tags.key ~= key then
    choices.clear()
    choices.tags = {key = key}
    choices.add({type = "button", caption = localised("show-all-teams"), tags = {show_all_teams = true}})
    for index, name in ipairs(names) do
      local button = choices.add({type = "button", name = "team" .. index, caption = name, tags = {graph_team = name}})
      button.style.maximal_width = 155
      button.tooltip = localised("toggle-team", name)
    end
  end
  local selected = {}
  for index, name in ipairs(names) do
    local visible = not ui.hidden_teams[name]
    choices["team" .. index].toggled = visible
    if visible then selected[#selected + 1] = name end
  end
  return selected
end

local function add_team_graphs(player, parent, names, history)
  local limit = charts_runtime.series_limit()
  for first = 1, #names, limit do
    local last = math.min(#names, first + limit - 1)
    for _, metric in ipairs(TEAM_GRAPHS) do
      local key = "teams_" .. metric .. "_" .. first
      local frame = parent.add({type = "frame", name = key, style = "inside_shallow_frame_with_padding", direction = "vertical"})
      frame.style.horizontally_stretchable = true
      local title = localised("team-graph-" .. metric)
      frame.add({type = "label", style = "bold_label", caption = title})
      local values = {}
      for index = first, last do
        local name = names[index]
        values[name] = history[name][metric]
      end
      local items = metric == "ore"
      local drawn = charts_runtime.render_multi_series_camera(player, frame, key, values, title,
        ECONOMY_LAYOUT.headline_graph_width, ECONOMY_LAYOUT.headline_graph_height,
        {alphabetical = true, items = items, bucket_seconds = GRAPH_BUCKET_SECONDS})
      if not drawn then frame.add({type = "label", caption = localised("graph-empty")}) end
      local legend = frame.add({type = "table", name = "legend", column_count = 5})
      legend.style.horizontally_stretchable = true
      legend.draw_horizontal_line_after_headers = true
      for _, heading in ipairs({"team", "graph-latest", "graph-average", "graph-peak", "graph-total"}) do
        local header = legend.add({type = "label", style = "bold_label", caption = localised(heading, GRAPH_WINDOW_MINUTES)})
        header.style.minimal_width = heading == "team" and 170 or 118
      end
      for index = first, last do
        local name = names[index]
        local summary = graph_series.summary(values[name])
        local label = legend.add({type = "label", style = "bold_label", caption = name})
        label.style.maximal_width = 200
        label.tooltip = name
        label.style.font_color = charts_runtime.series_color(index - first + 1)
        for _, field in ipairs({"latest", "average", "peak", "total"}) do
          local amount = summary[field]
          local number = field == "average" and string.format("%.1f", amount) or tostring(amount)
          legend.add({type = "label", name = field .. index, caption = items and number or format.localised_money(number)})
        end
      end
    end
  end
end

local function add_player_trade_graph(player, parent, teams, metrics_state, second)
  local frame = parent.add({type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical"})
  frame.style.horizontally_stretchable = true

  local rows = graph_series.per_player_trade(metrics_state, second, GRAPH_WINDOW_SECONDS, GRAPH_BUCKET_COUNT, nil, function(player_id)
    return teams[runtime_state.player_force_name(player_id)] ~= nil
  end)
  local max_players = 4
  if #rows > max_players then
    while #rows > max_players do
      table.remove(rows)
    end
  end

  frame.add({type = "label", style = "bold_label", caption = localised("income-graph-player")})
  if #rows == 0 then
    frame.add({type = "label", style = "caption_label", caption = localised("graph-empty")})
    return
  end

  local series_map = {}
  local combined = {}
  local legend_entries = {}
  for index = 1, GRAPH_BUCKET_COUNT do
    combined[index] = 0
  end

  for _, row in ipairs(rows) do
    local base_name = runtime_state.player_name(row.player_id) .. " (" .. runtime_state.player_force_name(row.player_id) .. ")"
    local display_name = base_name
    if series_map[display_name] ~= nil then
      display_name = base_name .. " #" .. tostring(row.player_id)
    end

    legend_entries[#legend_entries + 1] = {
      name = display_name,
      total = row.total or 0,
    }
    series_map[display_name] = row.series
    for index = 1, #row.series do
      combined[index] = combined[index] + (row.series[index] or 0)
    end
  end

  table.sort(legend_entries, function(left, right)
    if left.total == right.total then
      return left.name < right.name
    end
    return left.total > right.total
  end)

  local summary = graph_series.summary(combined)
  local summary_label = frame.add({
    type = "label",
    style = "caption_label",
    caption = localised(
      "player-income-combined-summary",
      rounded_localised_money(summary.latest),
      rounded_localised_money(summary.average),
      rounded_localised_money(summary.peak)
    ),
  })
  summary_label.style.single_line = false
  summary_label.style.horizontally_stretchable = true

  local graph_drawn = charts_runtime.render_multi_series_camera(
    player,
    frame,
    "player-income",
    series_map,
    localised("income-graph-player-note", tostring(#legend_entries), tostring(GRAPH_WINDOW_MINUTES)),
    ECONOMY_LAYOUT.player_graph_width,
    ECONOMY_LAYOUT.player_graph_height,
    {bucket_seconds = GRAPH_BUCKET_SECONDS}
  )

  if not graph_drawn then
    frame.add({type = "label", style = "caption_label", caption = localised("graph-empty")})
    return
  end

  local legend = frame.add({type = "flow", direction = "horizontal"})
  legend.style.horizontally_stretchable = true
  legend.style.horizontal_spacing = 12
  for index, entry in ipairs(legend_entries) do
    local label = legend.add({type = "label", style = "caption_label", caption = entry.name})
    label.style.font_color = charts_runtime.series_color(index)
  end

  frame.add({type = "label", style = "caption_label", caption = localised("income-graph-player-note", tostring(#legend_entries), tostring(GRAPH_WINDOW_MINUTES))})
end

local function sync_contract_form(player)
  local ui = ui_state(player.index)
  set_text_if_changed(main_element(player, constants.gui.contract_title), ui.contract_title or "")
  set_text_if_changed(main_element(player, constants.gui.contract_description), ui.contract_description or "")
  set_text_if_changed(main_element(player, constants.gui.contract_amount), ui.contract_amount or "")
  set_text_if_changed(main_element(player, constants.gui.market_filter), ui.market_filter or "")
end

local function nearby_locked_inserter_rows(box_record)
  local rows = {}
  for _, inserter_record in ipairs(entities.find_nearby_inserter_records(box_record)) do
    if inserter_record.pending_box_id == box_record.box_id and inserter_record.pending_item_name ~= nil then
      rows[#rows + 1] = {
        inserter_id = inserter_record.inserter_id,
        owner_name = inserter_record.owner_player_index and runtime_state.player_name(inserter_record.owner_player_index) or nil,
        item_name = inserter_record.pending_item_name,
        unit_price = util.is_positive_integer(inserter_record.pending_unit_price) and inserter_record.pending_unit_price or nil,
        last_seen_tick = inserter_record.last_seen_tick or 0,
      }
    end
  end

  table.sort(rows, function(left, right)
    if left.last_seen_tick == right.last_seen_tick then
      return left.inserter_id < right.inserter_id
    end
    return left.last_seen_tick > right.last_seen_tick
  end)
  return rows
end

local function refresh_trade_box_lock_section(frame, box_record)
  local summary = find_descendant(frame, TRADE_BOX_LOCK_SUMMARY)
  local rows_content = find_descendant(frame, TRADE_BOX_LOCK_ROWS)
  local reset_button = find_descendant(frame, constants.gui.buy_order_reset_locks)
  if not summary or not rows_content or not reset_button then
    return
  end

  clear_children(rows_content)
  local rows = nearby_locked_inserter_rows(box_record)
  summary.parent.visible = #rows > 0
  if #rows == 0 then
    summary.caption = localised("trade-box-lock-summary-none")
    summary.style.font_color = {r = 0.78, g = 0.78, b = 0.78}
    rows_content.add({type = "label", style = "caption_label", caption = localised("trade-box-lock-none-detail")})
    reset_button.enabled = false
    return
  end

  summary.caption = localised("trade-box-lock-summary-active", tostring(#rows))
  summary.style.font_color = {r = 1, g = 0.84, b = 0.35}
  local visible_rows = math.min(5, #rows)
  for index = 1, visible_rows do
    local row = rows[index]
    local row_label = rows_content.add({
      type = "label",
      style = "caption_label",
      caption = localised(
        "trade-box-lock-row",
        "#" .. tostring(row.inserter_id),
        item_caption(row.item_name),
        row.unit_price and format.localised_money(row.unit_price) or localised("unknown"),
        row.owner_name or localised("unknown")
      ),
    })
    row_label.style.single_line = false
    row_label.style.horizontally_stretchable = true
  end
  if #rows > visible_rows then
    rows_content.add({type = "label", style = "caption_label", caption = localised("trade-box-lock-more", tostring(#rows - visible_rows))})
  end
  reset_button.enabled = true
end

local function refresh_trade_box_panel(player)
  local frame = buy_order_panel(player)
  if not frame then
    return
  end
  local box_record = current_box_record(player)
  if not box_record or not box_record.entity.valid then
    frame.destroy()
    return
  end

  local item_picker = find_descendant(frame, constants.gui.buy_order_item)
  local selected_item = item_picker and item_picker.elem_value or nil
  local order = selected_item and orders.get_by_box_id(root().orders, box_record.box_id, selected_item)
  local rows = find_descendant(frame, "trade_mode_buy_listings")
  local owner = box_record.entity.force == player.force
  if rows then
    local seen = {}
    for _, listing in ipairs(orders.for_box(root().orders, box_record.box_id)) do
      local key = "order_" .. listing.id
      local row = rows[key] or rows.add({type = "button", name = key})
      seen[key] = true
      row.tags = {trade_select_buy = listing.item_name}
      row.caption = {"", item_caption(listing.item_name), " · ", format.localised_money(listing.unit_price),
        " · ", localised_status(listing.status)}
      row.toggled = listing == order
      row.style.horizontally_stretchable = true
      row.style.horizontal_align = "left"
    end
    for _, row in pairs(rows.children) do
      if not seen[row.name] then row.destroy() end
    end
    rows.parent.visible = next(seen) ~= nil
  end
  local suggested_label = find_descendant(frame, TRADE_BOX_SUGGESTED)
  local status_label = find_descendant(frame, TRADE_BOX_STATUS)
  local stored_label = find_descendant(frame, TRADE_BOX_STORED)
  local last_trade_label = find_descendant(frame, TRADE_BOX_LAST_TRADE)
  local total_label = find_descendant(frame, TRADE_BOX_TOTAL)
  local toggle_button = find_descendant(frame, constants.gui.buy_order_toggle)
  local delete_button = find_descendant(frame, constants.gui.buy_order_delete)
  local feedback_label = find_descendant(frame, constants.gui.buy_order_feedback)
  local save = find_descendant(frame, constants.gui.buy_order_save)
  local price = find_descendant(frame, constants.gui.buy_order_price)
  local add = find_descendant(frame, "trade_mode_add_item")
  if add then add.visible = owner end
  item_picker.enabled = owner
  price.enabled = owner
  save.visible = owner
  save.enabled = selected_item ~= nil and (tonumber(price.text) or 0) > 0
  save.caption = localised(order and "update-order" or "save-order")
  toggle_button.visible = owner and order ~= nil
  delete_button.visible = owner and order ~= nil
  local suggest = find_descendant(frame, constants.gui.buy_order_fill_suggested)
  suggest.visible = owner
  suggest.enabled = selected_item ~= nil and suggested_prices[selected_item] ~= nil

  apply_feedback(feedback_label, ui_state(player.index).trade_box_feedback)

  if selected_item then
    local suggested = pricing.get_suggested_price(suggested_prices, selected_item)
    if suggested then
      suggested_label.caption = localised("suggested-price", format.localised_money(suggested))
    else
      suggested_label.caption = localised("suggested-price-na")
    end
  else
    suggested_label.caption = localised("suggested-price-na")
  end

  if order then
    status_label.caption = localised("status-label", localised_status(order.status))
    stored_label.caption = localised("stored-count", entities.box_inventory(box_record.entity).get_item_count(order.item_name))
    last_trade_label.caption = localised("last-trade-label", format.localised_tick_age(game.tick, order.last_trade_tick))
    total_label.caption = localised("lifetime-traded", format.localised_money(order.total_traded or 0))
    toggle_button.caption = order.status == "active" and localised("pause-order") or localised("resume-order")
    toggle_button.enabled = true
    delete_button.enabled = true
  else
    status_label.caption = localised("status-label", localised("no-active-order"))
    stored_label.caption = localised("stored-count", selected_item and entities.box_inventory(box_record.entity).get_item_count(selected_item) or 0)
    last_trade_label.caption = localised("last-trade-label", localised("never"))
    total_label.caption = localised("lifetime-traded", format.localised_money(0))
    toggle_button.caption = localised("pause-order")
    toggle_button.enabled = false
    delete_button.enabled = false
  end

  refresh_trade_box_lock_section(frame, box_record)
end

local function inserter_settled_unit_price(record, order)
  local pending_price = util.is_positive_integer(record and record.pending_unit_price) and record.pending_unit_price or nil
  return pending_price or (order and order.unit_price or nil)
end

local function inserter_order_caption(order)
  if not order then
    return localised("no-active-order")
  end
  return localised(
    "inserter-order-summary",
    tostring(order.id),
    item_caption(order.item_name),
    format.localised_money(order.unit_price),
    localised_status(order.status)
  )
end

local function inserter_status_caption(selected, record, box_record, order)
  if selected.disabled_by_control_behavior then
    return localised("inserter-status-control-disabled")
  end

  local shop = shops.at_pickup(selected)
  if shop then
    return localised(shops.approval(selected, shop) and "shop-configured" or "shop-select")
  end
  if not box_record then
    return localised("inserter-status-no-context")
  end

  if not order then
    return localised("inserter-status-no-order")
  end

  if order.status ~= "active" then
    return localised("inserter-status-order-status", localised_status(order.status))
  end

  if not entities.inserter_accepts_order(record, order) then
    return localised("inserter-status-accept-price")
  end

  local buyer_wallet_id = runtime_state.order_wallet_id(order) or order.buyer_id
  local buyer_balance = ledger.get_balance(root().ledger, buyer_wallet_id)
  if buyer_balance < order.unit_price then
    return localised("inserter-status-no-funds")
  end

  return localised(selected.disabled_by_script and "inserter-status-script-blocked" or "inserter-status-ready")
end

local function inserter_diagnosis_lines(selected, record, box_record, order)
  local lines = {}
  lines[#lines + 1] = localised(
    "inserter-diagnosis-state",
    bool_text(selected.disabled_by_script),
    bool_text(selected.disabled_by_control_behavior),
    bool_text(selected.active)
  )
  lines[#lines + 1] = localised(
    "inserter-diagnosis-targets",
    describe_entity_target(selected.pickup_target),
    describe_entity_target(selected.drop_target)
  )
  lines[#lines + 1] = localised("inserter-diagnosis-held", held_stack_caption(selected))

  if selected.disabled_by_control_behavior then
    lines[#lines + 1] = localised("inserter-diagnosis-control")
  end

  if not selected.disabled_by_script then
    lines[#lines + 1] = localised("inserter-diagnosis-enabled")
    return lines
  end

  if not box_record then
    lines[#lines + 1] = localised("inserter-diagnosis-no-context")
    return lines
  end
  lines[#lines + 1] = localised("inserter-diagnosis-box-context", entities.describe_box(box_record.box_id))

  if not order then
    lines[#lines + 1] = localised("inserter-diagnosis-no-order", entities.describe_box(box_record.box_id))
    return lines
  end
  lines[#lines + 1] = localised("inserter-diagnosis-order-context", tostring(order.id), localised_status(order.status))

  if order.status ~= "active" then
    lines[#lines + 1] = localised("inserter-diagnosis-order-status", localised_status(order.status))
    return lines
  end
  if not entities.inserter_accepts_order(record, order) then
    lines[#lines + 1] = localised("inserter-status-accept-price")
    return lines
  end

  local buyer_wallet_id = runtime_state.order_wallet_id(order) or order.buyer_id
  local buyer_balance = ledger.get_balance(root().ledger, buyer_wallet_id)
  lines[#lines + 1] = localised(
    "inserter-diagnosis-wallet-context",
    runtime_state.actor_name(buyer_wallet_id),
    format.localised_money(buyer_balance),
    format.localised_money(order.unit_price)
  )
  local affordable_units = math.floor(buyer_balance / order.unit_price)
  if affordable_units <= 0 then
    lines[#lines + 1] = localised(
      "inserter-diagnosis-buyer-empty",
      format.localised_money(buyer_balance),
      format.localised_money(order.unit_price)
    )
    return lines
  end

  lines[#lines + 1] = localised("inserter-diagnosis-generic")
  return lines
end

local function refresh_inserter_panel(player)
  local frame = inserter_panel(player)
  if not frame then
    return
  end
  local selected = current_inserter_entity(player)
  if not selected or not selected.valid or selected.type ~= "inserter" then
    frame.destroy()
    return
  end

  local stats = inserter_stats.get(root().inserter_stats, selected.unit_number)
  local record = entities.register_inserter(selected)
  local accept = find_descendant(frame, constants.gui.inserter_accept_price)
  local offers = find_descendant(frame, "trade_arm_offers")
  if not accept or not offers then
    gui.show_inserter_panel(player, selected)
    return
  end
  local ui = ui_state(player.index)
  find_descendant(frame, constants.gui.inserter_reset_pending).visible = ui.inserter_debug_visible == true
  local content = find_descendant(frame, INSERTER_CONTENT)
  clear_children(content)
  local box_record, order = entities.inserter_trade_context(record)
  shop_gui.arm_rows(offers, player, record, box_record)
  local mixed = box_record and #orders.for_box(root().orders, box_record.box_id) > 1
  local settled_unit_price = inserter_settled_unit_price(record, order)
  local last_lock_seen_tick = record and record.last_seen_tick and record.last_seen_tick > 0 and record.last_seen_tick or nil
  local has_pending_state =
    record and
    record.pending_box_id ~= nil and
    record.pending_item_name ~= nil and
    util.is_positive_integer(record.pending_unit_price)

  add_wrapped_label(content, "bold_label", localised("trade-status"))
  add_wrapped_detail_row(content, localised("status"), mixed and localised("per-item-status")
    or inserter_status_caption(selected, record, box_record, order))
  add_wrapped_detail_row(
    content,
    localised("drop-target"),
    box_record and entities.describe_box(box_record.box_id) or describe_entity_target(selected.drop_target)
  )

  accept.visible = not mixed and order ~= nil and not entities.inserter_accepts_order(record, order)
  accept.enabled = selected.force == player.force
  if accept.visible then
    accept.tags = {
      inserter_id = record.inserter_id,
      order_id = order.id,
      item_name = order.item_name,
      unit_price = order.unit_price,
    }
  end
  add_wrapped_detail_row(content, localised("last-trade"), format.localised_tick_age(game.tick, stats and stats.last_trade_tick or nil))
  add_wrapped_detail_row(content, localised("lifetime-payout"), format.localised_money(stats and stats.lifetime_payout or 0))
  local feedback = content.add({
    type = "label",
    name = constants.gui.inserter_feedback,
    style = "caption_label",
    caption = "",
  })
  apply_feedback(feedback, ui.inserter_feedback)

  content.add({
    type = "button",
    name = constants.gui.inserter_debug_toggle,
    caption = ui.inserter_debug_visible and localised("hide-debug-details") or localised("show-debug-details"),
  })

  if ui.inserter_debug_visible then
    add_wrapped_label(content, "bold_label", localised("debug-details"))
    add_wrapped_detail_row(content, localised("held-stack"), held_stack_caption(selected))
    add_wrapped_detail_row(content, localised("pickup-target"), describe_entity_target(selected.pickup_target))
    add_wrapped_detail_row(content, localised("drop-target"), describe_entity_target(selected.drop_target))
    add_wrapped_detail_row(content, localised("owner"), record and record.owner_player_index and runtime_state.player_name(record.owner_player_index) or localised("unknown"))
    add_wrapped_detail_row(content, localised("pending-box"), record and record.pending_box_id and entities.describe_box(record.pending_box_id) or localised("idle"))
    add_wrapped_detail_row(content, localised("nearby-order"), order and inserter_order_caption(order) or localised("none"))
    add_wrapped_detail_row(content, localised("settled-price"), settled_unit_price and format.localised_money(settled_unit_price) or localised("none"))
    add_wrapped_detail_row(content, localised("last-lock-seen"), format.localised_tick_age(game.tick, last_lock_seen_tick))
    add_wrapped_detail_row(content, localised("inserter-locked-item"), has_pending_state and item_caption(record.pending_item_name) or localised("none"))
    add_wrapped_detail_row(content, localised("inserter-locked-price"), has_pending_state and format.localised_money(record.pending_unit_price) or localised("none"))
    add_wrapped_detail_row(content, localised("last-recipient"), stats and stats.last_recipient_id and runtime_state.player_name(stats.last_recipient_id) or localised("none"))

    local diagnosis_lines = inserter_diagnosis_lines(selected, record, box_record, order)
    add_wrapped_label(content, "bold_label", localised("inserter-diagnosis-header"))
    for _, line in ipairs(diagnosis_lines) do
      add_wrapped_label(content, "caption_label", line)
    end
  end

  if not mixed and (box_record or not shops.at_pickup(selected)) then
    add_wrapped_detail_row(content, localised("buy-request"), inserter_order_caption(order))
  end
  if order and not mixed then
    local suggested = pricing.get_suggested_price(suggested_prices, order.item_name)
    add_wrapped_detail_row(
      content,
      localised("inserter-rrp-per-unit"),
      suggested and format.localised_money(suggested) or localised("inserter-rrp-unavailable")
    )
  end
end

local function filtered_orders(filter_text)
  local list = {}
  for _, order in ipairs(orders.list_current(root().orders)) do
    if filter_text == "" or string.find(string.lower(order.item_name), filter_text, 1, true) then
      list[#list + 1] = order
    end
  end
  table.sort(list, function(a, b)
    if a.item_name ~= b.item_name then return a.item_name < b.item_name end
    if a.status ~= b.status then return a.status == "active" end
    if a.unit_price ~= b.unit_price then return a.unit_price > b.unit_price end
    return a.id < b.id
  end)
  return list
end

local function refresh_market_summary(player, summary_content, wanted, offers)
  clear_children(summary_content)
  local buyers, count = {}, 0
  for _, row in ipairs(wanted) do
    if not buyers[row.team] then count = count + 1 buyers[row.team] = true end
  end
  add_detail_row(summary_content, "For sale", tostring(#offers))
  add_detail_row(summary_content, "Wanted", tostring(#wanted))
  add_detail_row(summary_content, localised("buyers"), tostring(count))

  local force_name = player_force_name(player)
  local snapshot = economy.snapshot()
  local second = runtime_state.current_second(game.tick)
  local state = root()
  local last_minute_trade = metrics.trade_last_minute(state.metrics, second, force_name)
  local last_minute_ubi = metrics.ubi_last_minute(state.metrics, second, force_name)

  local ubi_config = runtime_state.ubi_config()
  summary_content.add({type = "line", direction = "horizontal"})
  add_wrapped_label(summary_content, "bold_label", localised("market-economy"))
  add_detail_row(summary_content, localised("last-minute-trade"), format.localised_money(last_minute_trade))
  add_detail_row(summary_content, localised("team-last-minute-ubi"), format.localised_money(last_minute_ubi))
  add_detail_row(summary_content, localised("server-ore-throughput"), localised("units-per-minute-compact", string.format("%.1f", snapshot.recent_raw_ore_per_minute)))
  add_wrapped_label(summary_content, "caption_label", localised("ubi-formula"))
  add_wrapped_label(
    summary_content,
    "caption_label",
    localised(
      "ubi-variables",
      tostring(ubi_config.base_income),
      tostring(ubi_config.income_scale),
      tostring(ubi_config.income_exponent),
      tostring(snapshot.active_team_count or 0)
    )
  )
  add_wrapped_label(
    summary_content,
    "caption_label",
    localised(
      "ubi-sample",
      string.format("%.2f", snapshot.ore_per_team_per_minute or 0),
      string.format("%.2f", snapshot.per_team_gold_per_second or 0)
    )
  )
end

local function refresh_market_tab(player)
  local scroll = main_element(player, MARKET_SCROLL)
  local summary = main_element(player, MARKET_SUMMARY)
  if not scroll or not summary then return end
  local ui = ui_state(player.index)
  local filter = string.lower(ui.market_filter or ""):match("^%s*(.-)%s*$"):gsub("%s+", "-")
  local offers = shop_gui.offers(filter, player)
  local buy = main_element(player, "trade_market_buy")
  local supply = main_element(player, "trade_market_supply")
  if not ui.market_side then ui.market_side = #offers > 0 and "buy" or "supply" end
  local buying = ui.market_side == "buy"
  buy.caption = localised("browse-goods", #offers)
  local wanted = {}
  for _, force in pairs(game.forces) do
    for item, limit in pairs(shops.book(force).buy) do
      if prototypes.item[item] and item:find(filter, 1, true) then
        wanted[#wanted+1] = {team=force.name, item=item, limit=limit}
      end
    end
  end
  table.sort(wanted, function(a,b)
    if a.item == b.item then return a.limit > b.limit end
    return a.item < b.item
  end)
  supply.caption = "Wanted (" .. #wanted .. ")"
  buy.toggled, supply.toggled = buying, not buying
  local overview = main_element(player, "trade_market_overview")
  overview.toggled = ui.show_market_summary == true
  summary.parent.parent.visible = overview.toggled
  if overview.toggled then refresh_market_summary(player, summary, wanted, offers) end
  if buying then
    local keys = {tostring(player.force.index)}
    for _, offer in ipairs(offers) do
      keys[#keys + 1] = table.concat({offer.id, offer.item or "", offer.price or 0,
        offer.chest.force.name, format.position(offer.chest)}, "|")
    end
    local key = table.concat(keys, "\n")
    if scroll.tags.offers ~= key then
      scroll.clear()
      scroll.tags = {offers = key}
    end
    if #offers > 0 or #scroll.children == 0 then shop_gui.market(scroll, offers, player) end
    return
  end
  local key = helpers.table_to_json(wanted)
  if scroll.tags.wanted == key then return end
  scroll.clear()
  scroll.tags = {wanted=key}
  local grid = scroll.add{type="table",column_count=3}
  grid.style.horizontal_spacing = 24
  for _, title in ipairs({"Item","Buyer","Maximum per item"}) do grid.add{type="label",style="bold_label",caption=title} end
  for _, row in ipairs(wanted) do
    grid.add{type="label",caption={"","[item="..row.item.."] ",prototypes.item[row.item].localised_name}}
    grid.add{type="label",caption=row.team}
    grid.add{type="label",caption=row.limit.." gold"}
  end
end

local function refresh_contract_detail(player)
  local container = main_element(player, constants.gui.selected_contract)
  if not container then
    return
  end
  clear_children(container)

  local state = root()
  local ui = ui_state(player.index)
  local selected = ui.selected_contract_id and contracts.get_by_id(state.contracts, ui.selected_contract_id) or nil
  if not selected then
    container.add({type = "label", style = "caption_label", caption = localised("select-contract")})
    return
  end

  add_detail_row(container, localised("title"), selected.title)
  add_detail_row(container, localised("creator"), runtime_state.player_name(selected.creator_id))
  add_detail_row(container, localised("reward"), format.localised_money(selected.amount))
  add_detail_row(container, localised("assignee"), selected.assignee_id and runtime_state.player_name(selected.assignee_id) or localised("unassigned"))
  add_detail_row(container, localised("status"), localised_status(selected.status))
  add_detail_row(container, localised("created"), format.localised_tick_age(game.tick, selected.created_tick))
  if selected.paid_tick then
    add_detail_row(container, localised("paid"), format.localised_tick_age(game.tick, selected.paid_tick))
  end

  container.add({type = "label", style = "caption_label", caption = localised("briefing")})
  local description_frame = container.add({type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical"})
  description_frame.style.horizontally_stretchable = true
  add_wrapped_label(description_frame, nil, selected.description ~= "" and selected.description or localised("none"))

  local current_player_id = player.index
  if selected.creator_id ~= current_player_id and selected.status ~= "completed" then
    local button_flow = container.add({type = "flow", direction = "horizontal"})
    button_flow.style.horizontally_stretchable = true
    if selected.assignee_id == current_player_id then
      local button = button_flow.add({type = "button", name = constants.gui.contract_unassign, caption = localised("unassign")})
      button.style.horizontally_stretchable = true
    else
      local button = button_flow.add({type = "button", name = constants.gui.contract_assign, caption = localised("assign-to-me")})
      button.style.horizontally_stretchable = true
    end
  end

  if selected.creator_id == current_player_id and (selected.status == "open" or selected.status == "assigned") then
    local actions = container.add({type = "flow", direction = "horizontal"})
    actions.style.horizontally_stretchable = true
    actions.style.horizontal_spacing = 8
    if selected.assignee_id ~= nil and selected.status == "assigned" then
      local pay_button = actions.add({type = "button", name = constants.gui.contract_pay, caption = localised("pay-assignee")})
      pay_button.style.horizontally_stretchable = true
    end
    local delete_button = actions.add({type = "button", name = constants.gui.contract_delete, caption = localised("delete-contract")})
    delete_button.style.horizontally_stretchable = true
  end
end

local function refresh_contracts_tab(player)
  local ui = ui_state(player.index)
  local state = root()
  local count_label = main_element(player, constants.gui.contract_count)
  local list_box = main_element(player, constants.gui.contract_list)
  local feedback_label = main_element(player, constants.gui.contract_feedback)
  if not count_label or not list_box then
    return
  end

  apply_feedback(feedback_label, ui.contract_feedback)

  local contract_rows = contracts.list_all(state.contracts, player_force_name(player))
  ui.contract_list_ids = {}
  local items = {}
  for _, contract in ipairs(contract_rows) do
    ui.contract_list_ids[#ui.contract_list_ids + 1] = contract.id
    items[#items + 1] = {"", "#", tostring(contract.id), "  ", contract.title, "  [", localised_status(contract.status), "]"}
  end

  list_box.items = items
  local selected_index = 0
  for index, contract_id in ipairs(ui.contract_list_ids) do
    if contract_id == ui.selected_contract_id then
      selected_index = index
      break
    end
  end
  if selected_index == 0 then
    ui.selected_contract_id = nil
  end
  if list_box.selected_index ~= selected_index then
    list_box.selected_index = selected_index
  end

  count_label.caption = localised("contracts-open-count", contracts.count_openish(state.contracts, player_force_name(player)))
  refresh_contract_detail(player)
end

local function add_team_ubi_table(parent, metrics_state, second)
  local _, content = add_section(parent, localised("ubi-by-team"))
  local rows = {}
  for force_name, force in pairs(game.forces) do
    if runtime_state.wallet_id_for_force(force_name) then
      local amount = metrics.ubi_last_minute(metrics_state, second, force_name)
      if #force.players > 0 or amount > 0 then
        rows[#rows + 1] = {name = force_name, amount = amount}
      end
    end
  end
  table.sort(rows, function(left, right)
    return left.name < right.name
  end)

  if #rows == 0 then
    content.add({type = "label", style = "caption_label", caption = localised("no-ubi-teams")})
    return
  end

  local team_table = content.add({type = "table", column_count = 4})
  team_table.style.horizontally_stretchable = true
  team_table.draw_horizontal_line_after_headers = true
  for _, heading in ipairs({"team", "online-players", "team-ubi-rate", "last-minute-ubi"}) do
    team_table.add({type = "label", style = "bold_label", caption = localised(heading)})
  end
  for _, row in ipairs(rows) do
    local snapshot = economy.snapshot(row.name)
    team_table.add({type = "label", caption = row.name})
    team_table.add({type = "label", caption = tostring(snapshot.online_player_count or 0)})
    team_table.add({type = "label", caption = localised("gold-per-second", string.format("%.2f", snapshot.gold_per_second))})
    team_table.add({type = "label", caption = format.localised_money(row.amount)})
  end
end

local function refresh_ubi_settings(container, player)
  local form = container[UBI_SETTINGS]
  if not player.admin then
    if form then form.destroy() end
    return
  end
  if form then return end

  local settings_section, content = add_section(container, localised("ubi-settings"))
  settings_section.name = UBI_SETTINGS
  local fields = content.add({type = "flow", direction = "horizontal"})
  fields.style.vertical_align = "center"
  fields.style.horizontal_spacing = 8
  local config = runtime_state.ubi_config()
  fields.add({type = "label", caption = localised("ubi-base-income")})
  fields.add({type = "textfield", name = UBI_BASE, text = tostring(config.base_income), numeric = true, allow_decimal = true}).style.width = 100
  fields.add({type = "label", caption = localised("ubi-income-scale")})
  fields.add({type = "textfield", name = UBI_SCALE, text = tostring(config.income_scale), numeric = true, allow_decimal = true}).style.width = 100
  fields.add({type = "button", name = UBI_SAVE, caption = localised("save")})
  local feedback = content.add({type = "label", name = UBI_FEEDBACK, style = "caption_label"})
  feedback.visible = false
end

local function refresh_economy_tab(player)
  local container = main_element(player, constants.gui.economy_tab)
  if not container then
    return
  end
  for _, child in ipairs(container.children) do
    if child.name ~= UBI_SETTINGS and child.name ~= TEAM_FILTERS and child.name ~= "overview" then child.destroy() end
  end
  refresh_ubi_settings(container, player)
  local overview = container.overview or container.add({type = "flow", name = "overview", direction = "vertical"})
  overview.style.horizontally_stretchable = true
  overview.clear()
  local force_name = player_force_name(player)
  local snapshot = economy.snapshot(force_name)
  local server_snapshot = economy.snapshot()
  local second = runtime_state.current_second(game.tick)
  local state = root()

  local cards = overview.add({type = "flow", direction = "horizontal"})
  cards.style.horizontally_stretchable = true
  cards.style.horizontal_spacing = 12
  add_metric_card(cards, localised("ubi-rate-per-team"), localised("gold-per-second", string.format("%.2f", server_snapshot.per_team_gold_per_second or 0)), localised("active-team-rate"))
  add_metric_card(cards, localised("ore-throughput"), localised("units-per-minute-compact", string.format("%.1f", snapshot.recent_raw_ore_per_minute)), localised("tracked-raw-ore-force"))
  add_metric_card(cards, localised("last-minute-ubi"), format.localised_money(metrics.ubi_last_minute(state.metrics, second)), localised("all-teams"))
  add_metric_card(cards, localised("last-minute-trade"), format.localised_money(metrics.sum_window(state.metrics, "purchases", second, 60, force_name)), localised("rolling-window"))

  local overview_row = overview.add({type = "flow", direction = "horizontal"})
  overview_row.style.horizontally_stretchable = true
  overview_row.style.horizontal_spacing = 12
  add_team_ubi_table(overview_row, state.metrics, second)

  local _, balance_content = add_section(overview_row, localised("top-balances"))
  local balance_rows = runtime_state.force_wallet_rows(nil, 5)
  if #balance_rows == 0 then
    balance_content.add({type = "label", style = "caption_label", caption = localised("no-balances")})
  else
    local balance_table = balance_content.add({type = "table", column_count = 2})
    balance_table.style.horizontally_stretchable = true
    add_two_column_header(balance_table, localised("wallet"), localised("balance"))
    for _, row in ipairs(balance_rows) do
      balance_table.add({type = "label", caption = runtime_state.actor_name(row.account_id)})
      balance_table.add({type = "label", caption = format.localised_money(row.balance)})
    end
  end

  local names = selected_graph_teams(player, container)
  local graph_stack = container.add({type = "flow", name = ECONOMY_GRAPHS, direction = ECONOMY_LAYOUT.headline_graph_stack_direction})
  graph_stack.style.horizontally_stretchable = true
  graph_stack.style.vertical_spacing = 12

  local history = graph_series.team_history(state.metrics, second, GRAPH_WINDOW_SECONDS, GRAPH_BUCKET_COUNT, names)
  if #names == 0 then
    graph_stack.add({type = "label", caption = localised("choose-graph-team")})
  else
    add_team_graphs(player, graph_stack, names, history)
    add_player_trade_graph(player, graph_stack, history, state.metrics, second)
  end
  local _, ore_content = add_section(container, localised("team-ore-breakdown"))
  local ore_table = ore_content.add({type = "table", column_count = 2})
  ore_table.style.horizontally_stretchable = true
  add_two_column_header(ore_table, localised("resource"), localised("units-per-minute"))
  for _, ore_name in ipairs(constants.ore_names) do
    ore_table.add({type = "label", caption = item_caption(ore_name)})
    ore_table.add({type = "label", caption = string.format("%.1f", snapshot.breakdown_per_minute[ore_name] or 0)})
  end

  local lower_row = container.add({type = "flow", direction = "horizontal"})
  lower_row.style.horizontally_stretchable = true
  lower_row.style.horizontal_spacing = 12

  local _, earners_content = add_section(lower_row, localised("top-earners"))
  local earners = metrics.top_recipients(state.metrics, second, 5, function(row)
    return runtime_state.player_in_force(row.player_id, force_name)
  end)
  if #earners == 0 then
    earners_content.add({type = "label", style = "caption_label", caption = localised("no-trade-payouts")})
  else
    local earners_table = earners_content.add({type = "table", column_count = 2})
    earners_table.style.horizontally_stretchable = true
    add_two_column_header(earners_table, localised("player"), localised("income"))
    for _, row in ipairs(earners) do
      earners_table.add({type = "label", caption = runtime_state.player_name(row.player_id)})
      earners_table.add({type = "label", caption = format.localised_money(row.amount)})
    end
  end

  local _, payers_content = add_section(lower_row, localised("top-spenders"))
  local payers = metrics.top_payers(state.metrics, second, 5, function(row)
    return runtime_state.player_in_force(row.player_id, force_name)
  end)
  if #payers == 0 then
    payers_content.add({type = "label", style = "caption_label", caption = localised("no-buy-side-spend")})
  else
    local payers_table = payers_content.add({type = "table", column_count = 2})
    payers_table.style.horizontally_stretchable = true
    add_two_column_header(payers_table, localised("player"), localised("spent"))
    for _, row in ipairs(payers) do
      payers_table.add({type = "label", caption = runtime_state.player_name(row.player_id)})
      payers_table.add({type = "label", caption = format.localised_money(row.amount)})
    end
  end
end

local function build_market_tab(player, container)
  local columns = container.add({type = "flow", direction = "vertical"})
  columns.style.horizontally_stretchable = true
  columns.style.vertical_spacing = 12

  local left = columns.add({type = "flow", direction = "vertical"})
  left.style.horizontally_stretchable = true
  left.style.vertical_spacing = 12

  local toolbar = left.add({type = "frame", style = "subheader_frame"})
  toolbar.style.horizontally_stretchable = true
  toolbar.add({type = "button", name = "trade_market_buy"})
  toolbar.add({type = "button", name = "trade_market_supply"})
  add_horizontal_pusher(toolbar)
  toolbar.add({type = "label", style = "caption_label", caption = localised("filter")})
  local filter_field = toolbar.add({type = "textfield", name = constants.gui.market_filter, text = ui_state(player.index).market_filter or ""})
  filter_field.style.width = 180
  toolbar.add({type = "button", name = "trade_clear_search", caption = localised("clear-search")})

  local list_frame = left.add({type = "frame", style = "inside_shallow_frame", direction = "vertical"})
  list_frame.style.horizontally_stretchable = true
  list_frame.style.vertically_stretchable = true
  local scroll = list_frame.add({
    type = "scroll-pane",
    name = MARKET_SCROLL,
    style = "scroll_pane_in_shallow_frame",
    direction = "vertical",
    vertical_scroll_policy = "auto-and-reserve-space",
  })
  scroll.style.horizontally_stretchable = true
  scroll.style.vertically_stretchable = true
  scroll.style.minimal_height = 320

  local sidebar = columns.add({type = "flow", direction = "vertical"})
  sidebar.style.horizontally_stretchable = true
  sidebar.style.vertical_spacing = 12
  sidebar.add({type = "button", name = "trade_market_overview", caption = localised("market-overview")})
  add_section(sidebar, localised("market-overview"), MARKET_SUMMARY)
end

local function build_contracts_tab(player, container)
  local contract_feedback = container.add({type = "label", name = constants.gui.contract_feedback, style = "caption_label", caption = ""})
  contract_feedback.visible = false

  local _, create_content = add_section(container, localised("create-contract"))
  add_wrapped_label(create_content, "caption_label", localised("contract-create-note"))

  local form = create_content.add({type = "flow", direction = "horizontal"})
  form.style.horizontally_stretchable = true
  form.style.horizontal_spacing = 16

  local left_form = form.add({type = "flow", direction = "vertical"})
  left_form.style.minimal_width = 320
  left_form.style.maximal_width = 340
  left_form.style.vertical_spacing = 8

  local title_row = left_form.add({type = "flow", direction = "horizontal", style = "player_input_horizontal_flow"})
  title_row.style.horizontally_stretchable = true
  title_row.add({type = "label", style = "caption_label", caption = localised("title")})
  local title_field = title_row.add({type = "textfield", name = constants.gui.contract_title, text = ui_state(player.index).contract_title or ""})
  title_field.style.horizontally_stretchable = true

  local amount_row = left_form.add({type = "flow", direction = "horizontal", style = "player_input_horizontal_flow"})
  amount_row.style.horizontally_stretchable = true
  amount_row.add({type = "label", style = "caption_label", caption = localised("reward")})
  amount_row.add({
    type = "textfield",
    name = constants.gui.contract_amount,
    text = ui_state(player.index).contract_amount or "",
    style = "long_number_textfield",
    numeric = true,
    allow_decimal = false,
    allow_negative = false,
  })

  local right_form = form.add({type = "flow", direction = "vertical"})
  right_form.style.horizontally_stretchable = true
  right_form.style.vertical_spacing = 8
  right_form.add({type = "label", style = "caption_label", caption = localised("briefing")})
  local description = right_form.add({type = "text-box", name = constants.gui.contract_description, text = ui_state(player.index).contract_description or ""})
  description.style.minimal_height = 90
  description.style.horizontally_stretchable = true

  local create_buttons = right_form.add({type = "flow", direction = "horizontal"})
  create_buttons.style.horizontally_stretchable = true
  local create_button = create_buttons.add({type = "button", name = constants.gui.contract_create, caption = localised("create-contract")})
  create_button.style.horizontally_stretchable = true

  local columns = container.add({type = "flow", direction = "horizontal"})
  columns.style.horizontally_stretchable = true
  columns.style.horizontal_spacing = 12

  local list_frame = columns.add({type = "frame", style = "inside_shallow_frame", direction = "vertical"})
  list_frame.style.minimal_width = 280
  list_frame.style.maximal_width = 300
  list_frame.style.vertically_stretchable = true
  local list_header = list_frame.add({type = "frame", style = "subheader_frame"})
  list_header.style.horizontally_stretchable = true
  list_header.add({type = "label", style = "subheader_caption_label", caption = localised("contracts")})
  add_horizontal_pusher(list_header)
  list_header.add({type = "label", name = constants.gui.contract_count, style = "caption_label", caption = localised("contracts-open-count", 0)})

  local contract_list = list_frame.add({type = "list-box", name = constants.gui.contract_list, style = "wide_list_box_under_subheader"})
  contract_list.style.minimal_height = 320
  contract_list.style.horizontally_stretchable = true
  contract_list.style.vertically_stretchable = true

  local right = columns.add({type = "flow", direction = "vertical"})
  right.style.horizontally_stretchable = true
  right.style.vertical_spacing = 12
  add_section(right, localised("selected-contract"), constants.gui.selected_contract)
end

function gui.refresh_main(player)
  local frame = main_frame(player)
  if frame then
    local tabs = find_descendant(frame, constants.gui.main_tabs)
    local selected_tab_index = ui_state(player.index).selected_main_tab or 1
    if tabs and tabs.selected_tab_index then
      selected_tab_index = tabs.selected_tab_index
      ui_state(player.index).selected_main_tab = selected_tab_index
    end
    if selected_tab_index == 1 then
      if not main_element(player, "trade_market_overview") then
        local market = main_element(player, constants.gui.market_tab)
        market.clear()
        build_market_tab(player, market)
      end
      refresh_market_tab(player)
    elseif selected_tab_index == 2 then
      sync_contract_form(player)
      refresh_contracts_tab(player)
    elseif selected_tab_index == 3 then
      refresh_economy_tab(player)
    end
    refresh_window_balance(player)
  end
  refresh_mod_button(player)
end

local function add_main_tab_scroller(tabs, caption, content_name)
  local tab = tabs.add({type = "tab", caption = caption})
  local scroller = tabs.add({
    type = "scroll-pane",
    direction = "vertical",
    horizontal_scroll_policy = "never",
    vertical_scroll_policy = "auto-and-reserve-space",
  })
  scroller.style.horizontally_stretchable = true
  scroller.style.vertically_stretchable = true
  scroller.style.horizontally_squashable = true
  scroller.style.vertically_squashable = true

  local content = scroller.add({type = "flow", name = content_name, direction = "vertical"})
  content.style.horizontally_stretchable = true
  content.style.vertical_spacing = 12
  content.style.top_padding = 12
  content.style.right_padding = 12
  content.style.bottom_padding = 12
  content.style.left_padding = 12

  tabs.add_tab(tab, scroller)
  return content
end

function gui.open_main(player)
  if main_frame(player) then
    gui.refresh_main(player)
    local frame = main_frame(player)
    frame.bring_to_front()
    if player and player.valid then
      player.opened = frame
    end
    set_main_shortcut_toggled(player, true)
    return
  end

  local frame = player.gui.screen.add({type = "frame", name = constants.gui.screen_root, direction = "vertical"})
  frame.auto_center = true
  local screen_width = player.display_resolution.width / player.display_scale
  local screen_height = player.display_resolution.height / player.display_scale
  local target_width = math.floor(math.max(760, math.min(1120, screen_width - 64)))
  local target_height = math.floor(math.max(520, math.min(760, screen_height - 84)))
  frame.style.width = target_width
  frame.style.height = target_height
  add_window_titlebar(frame, localised("trade-market"))

  local body = frame.add({type = "frame", style = "inside_deep_frame", direction = "vertical"})
  body.style.horizontally_stretchable = true
  body.style.vertically_stretchable = true
  local tabs = body.add({type = "tabbed-pane", name = constants.gui.main_tabs, style = "tabbed_pane_with_no_side_padding"})
  tabs.style.horizontally_stretchable = true
  tabs.style.vertically_stretchable = true

  local market_content = add_main_tab_scroller(tabs, localised("market"), constants.gui.market_tab)
  build_market_tab(player, market_content)

  local contracts_content = add_main_tab_scroller(tabs, localised("contracts"), constants.gui.contracts_tab)
  build_contracts_tab(player, contracts_content)

  add_main_tab_scroller(tabs, localised("economy"), constants.gui.economy_tab)
  for _, side in ipairs({"buy", "sell"}) do
    local pane = add_main_tab_scroller(tabs, side == "buy" and "Buy For" or "Sell For", "prices_" .. side)
    pane.add{type="label", caption=side == "buy" and "Maximum automatic purchase price for your team" or "Asking price across all team shops"}
    local form = pane.add{type="flow"}
    form.add{type="choose-elem-button", name="resource", elem_type="item"}
    form.add{type="textfield", name="amount", numeric=true, allow_negative=false, allow_decimal=false}
    for _, action in ipairs({"Use RRP", "Save"}) do
      form.add{type="button", caption=action, tags={price_side=side, price_action=action}}
    end
    local grid = pane.add{type="table", column_count=4}
    local list = shops.book(player.force)[side]
    local names = {}
    for item in pairs(list) do if prototypes.item[item] then names[#names+1] = item end end
    table.sort(names)
    for _, item in ipairs(names) do
      grid.add{type="label", caption={"", "[item=" .. item .. "] ", prototypes.item[item].localised_name}}
      grid.add{type="label", caption=list[item] .. " gold"}
      for _, action in ipairs({"Edit", "Remove"}) do
        grid.add{type="button", caption=action, tags={price_side=side, price_action=action, resource=item}}
      end
    end
  end

  local footer = frame.add({type = "frame", style = "subheader_frame"})
  footer.style.horizontally_stretchable = true
  footer.add({type = "label", name = constants.gui.window_balance, style = "subheader_caption_label", caption = ""})

  tabs.selected_tab_index = math.max(1, math.min(ui_state(player.index).selected_main_tab or 1, main_tab_count(player)))
  player.opened = frame
  set_main_shortcut_toggled(player, true)
  gui.refresh_main(player)
end

function gui.close_main(player)
  local frame = main_frame(player)
  if frame then
    if player and player.valid and player.opened == frame then
      player.opened = nil
    end
    frame.destroy()
  end
  set_main_shortcut_toggled(player, false)
end

function gui.toggle_main(player)
  if main_frame(player) then
    gui.close_main(player)
  else
    gui.open_main(player)
  end
end

function gui.show_trade_box_panel(player, entity)
  destroy_named_panel(player, constants.gui.trade_box_root)
  if not entity or not entity.valid or entity.name ~= constants.entity_name then
    return
  end

  set_feedback(player, "trade_box_feedback", nil, nil)
  local order = orders.get_by_box_id(root().orders, util.id_key(entity.unit_number))
  local frame = add_entity_panel(player, {
    type = "frame",
    name = constants.gui.trade_box_root,
    direction = "vertical",
    anchor = {
      gui = defines.relative_gui_type.container_gui,
      position = defines.relative_gui_position.right,
      name = constants.entity_name,
    },
  })
  frame.style.minimal_width = 320
  add_panel_titlebar(frame, localised("trade-order"), constants.gui.buy_order_close)

  local body = frame.add({type = "frame", style = "inside_deep_frame", direction = "vertical"})
  body.style.horizontally_stretchable = true
  local header = body.add({type = "frame", style = "subheader_frame"})
  header.style.horizontally_stretchable = true
  header.add({type = "label", style = "subheader_caption_label", caption = localised("buy-request")})
  add_horizontal_pusher(header)
  header.add({type = "label", style = "caption_label", caption = format.position(entity)})

  local content_frame = body.add({type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical"})
  content_frame.style.horizontally_stretchable = true
  local content = content_frame.add({type = "flow", direction = "vertical"})
  content.style.horizontally_stretchable = true
  content.style.vertical_spacing = 8
  local feedback = content.add({type = "label", name = constants.gui.buy_order_feedback, style = "caption_label", caption = ""})
  feedback.visible = false

  local listings_scroll = content.add({type = "scroll-pane", direction = "vertical"})
  listings_scroll.style.maximal_height = 125
  listings_scroll.add({type = "flow", direction = "vertical", name = "trade_mode_buy_listings"})
  content.add({type = "button", name = "trade_mode_add_item", caption = localised("add-buy-item")})
  local selector_row = content.add({type = "flow", direction = "horizontal"})
  selector_row.style.horizontal_spacing = 12
  selector_row.style.vertical_align = "center"
  local item_picker = selector_row.add({type = "choose-elem-button", name = constants.gui.buy_order_item, elem_type = "item"})
  item_picker.elem_value = order and order.item_name or nil

  local price_row = selector_row.add({type = "flow", direction = "horizontal", style = "player_input_horizontal_flow"})
  price_row.add({type = "label", style = "caption_label", caption = localised("price")})
  price_row.add({
    type = "textfield",
    name = constants.gui.buy_order_price,
    text = order and tostring(order.unit_price) or "",
    style = "short_number_textfield",
    numeric = true,
    allow_decimal = false,
    allow_negative = false,
  })

  selector_row.add({type = "button", name = constants.gui.buy_order_fill_suggested, caption = localised("use-suggested")})
  content.add({type = "label", name = TRADE_BOX_SUGGESTED, style = "caption_label", caption = localised("suggested-price-na")})
  content.add({type = "label", name = TRADE_BOX_STATUS, caption = localised("status-label", localised("no-active-order"))})
  content.add({type = "label", name = TRADE_BOX_STORED, style = "caption_label", caption = localised("stored-count", 0)})
  content.add({type = "label", name = TRADE_BOX_LAST_TRADE, style = "caption_label", caption = localised("last-trade-label", localised("never"))})
  content.add({type = "label", name = TRADE_BOX_TOTAL, style = "caption_label", caption = localised("lifetime-traded", format.localised_money(0))})

  local lock_card = content.add({type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical"})
  lock_card.style.horizontally_stretchable = true
  lock_card.style.top_padding = 8
  lock_card.style.bottom_padding = 8
  local lock_header = lock_card.add({type = "flow", direction = "horizontal"})
  lock_header.style.horizontally_stretchable = true
  lock_header.add({type = "label", style = "bold_label", caption = localised("trade-box-lock-header")})
  add_horizontal_pusher(lock_header)
  lock_header.add({type = "label", style = "caption_label", caption = localised("trade-box-lock-live")})
  local lock_summary = lock_card.add({type = "label", name = TRADE_BOX_LOCK_SUMMARY, style = "caption_label", caption = localised("trade-box-lock-summary-none")})
  lock_summary.style.single_line = false
  lock_summary.style.horizontally_stretchable = true
  local lock_rows = lock_card.add({type = "flow", name = TRADE_BOX_LOCK_ROWS, direction = "vertical"})
  lock_rows.style.horizontally_stretchable = true
  lock_rows.style.vertical_spacing = 2
  local lock_actions = lock_card.add({type = "flow", direction = "horizontal", style = "dialog_buttons_horizontal_flow"})
  lock_actions.style.horizontally_stretchable = true
  local reset_locks_button = lock_actions.add({
    type = "button",
    name = constants.gui.buy_order_reset_locks,
    caption = localised("trade-box-lock-reset"),
  })
  reset_locks_button.style.horizontally_stretchable = true

  local primary_buttons = content.add({type = "flow", direction = "horizontal", style = "dialog_buttons_horizontal_flow"})
  primary_buttons.style.horizontally_stretchable = true
  local save_button = primary_buttons.add({type = "button", style = "confirm_button", name = constants.gui.buy_order_save, caption = localised("save-order")})
  save_button.style.horizontally_stretchable = true

  local secondary_buttons = content.add({type = "flow", direction = "horizontal", style = "dialog_buttons_horizontal_flow"})
  secondary_buttons.style.horizontally_stretchable = true
  secondary_buttons.style.horizontal_spacing = 12
  local delete_button = secondary_buttons.add({type = "button", name = constants.gui.buy_order_delete, caption = localised("delete-order")})
  delete_button.style.horizontally_stretchable = true
  local toggle_button = secondary_buttons.add({type = "button", name = constants.gui.buy_order_toggle, caption = localised("pause-order")})
  toggle_button.style.horizontally_stretchable = true

  trade.note_trade_box_context(player.index, entity)
  refresh_trade_box_panel(player)
end

function gui.hide_trade_box_panel(player)
  destroy_named_panel(player, constants.gui.trade_box_root)
  set_feedback(player, "trade_box_feedback", nil, nil)
end

function gui.hide_inserter_panel(player)
  destroy_named_panel(player, constants.gui.inserter_panel)
  set_feedback(player, "inserter_feedback", nil, nil)
end

function gui.show_inserter_panel(player, selected)
  destroy_named_panel(player, constants.gui.inserter_panel)
  if not selected or not selected.valid or selected.type ~= "inserter" then
    return
  end

  local frame = add_entity_panel(player, {
    type = "frame",
    name = constants.gui.inserter_panel,
    direction = "vertical",
    caption = localised("trade-stats"),
    anchor = INSERTER_PANEL_LAYOUT.anchor,
  })
  frame.style.minimal_width = INSERTER_PANEL_LAYOUT.minimal_width

  local body = frame.add({type = "frame", style = "inside_deep_frame", direction = "vertical"})
  body.style.horizontally_stretchable = true
  local header = body.add({type = "frame", style = "subheader_frame"})
  header.style.horizontally_stretchable = true
  header.add({type = "label", style = "subheader_caption_label", caption = localised("inserter")})
  add_horizontal_pusher(header)
  header.add({type = "label", style = "caption_label", caption = format.position(selected)})

  local content_frame = body.add({type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical"})
  content_frame.style.horizontally_stretchable = true
  local offers = content_frame.add({type = "scroll-pane", name = "trade_arm_offers", direction = "vertical"})
  offers.style.maximal_height = 250
  offers.style.horizontally_stretchable = true
  local content = content_frame.add({type = "flow", name = INSERTER_CONTENT, direction = "vertical"})
  content.style.horizontally_stretchable = true
  content.style.vertical_spacing = 8
  local actions = content_frame.add({type = "flow", direction = "horizontal"})
  actions.add({
    type = "button",
    name = constants.gui.inserter_accept_price,
    caption = localised("inserter-accept-price"),
  })
  actions.add({
    type = "button",
    name = constants.gui.inserter_reset_pending,
    caption = localised("inserter-reset-trading"),
    enabled = selected.force == player.force,
  })
  local ui = ui_state(player.index)
  ui.inserter_debug_visible = false
  ui.inserter_feedback = nil
  refresh_inserter_panel(player)
end

function gui.handle_click(event)
  local player = game.players[event.player_index]
  local name = event.element.name
  if name == "trade_market_overview" then
    local ui = ui_state(player.index)
    ui.show_market_summary = not ui.show_market_summary
    refresh_market_tab(player)
    return
  end
  if name == "trade_market_buy" or name == "trade_market_supply" or name == "trade_clear_search" then
    local ui = ui_state(player.index)
    if name == "trade_clear_search" then
      ui.market_filter = ""
      main_element(player, constants.gui.market_filter).text = ""
    else
      ui.market_side = name == "trade_market_buy" and "buy" or "supply"
    end
    refresh_market_tab(player)
    return
  end
  local tags = event.element.tags or {}
  if tags.show_all_teams or tags.graph_team then
    local ui = ui_state(player.index)
    ui.hidden_teams = ui.hidden_teams or {}
    if tags.show_all_teams then
      ui.hidden_teams = {}
    else
      ui.hidden_teams[tags.graph_team] = not ui.hidden_teams[tags.graph_team] or nil
    end
    refresh_economy_tab(player)
    return
  end
  if tags.price_side then
    local side, action = tags.price_side, tags.price_action
    local book = shops.book(player.force)
    local form = event.element.parent
    if tags.resource then form = form.parent.children[2] end
    local item = tags.resource or form.resource.elem_value
    if not item then return end
    if action == "Edit" then
      form.resource.elem_value = item
      form.amount.text = tostring(book[side][item] or "")
    elseif action == "Use RRP" then
      form.amount.text = tostring(suggested_prices[item] or "")
    else
      local amount = tonumber(form.amount.text)
      if action == "Remove" then amount = nil
      elseif not amount or amount < 1 or amount > 2147483647 or amount % 1 ~= 0 then
        player.print("Enter a positive whole gold price.")
        return
      end
      book[side][item] = amount
      if side == "sell" then book.sellers[item] = amount and player.index or nil end
      gui.close_main(player)
      ui_state(player.index).selected_main_tab = side == "buy" and 4 or 5
      gui.open_main(player)
    end
    return
  end
  if tags.market_action == "back" then
    shop_gui.close(player)
    gui.open_main(player)
    return
  end
  if tags.market_action then
    if tags.arm then
      local ok = shop_gui.arm_click(player, current_inserter_entity(player), tags)
      set_feedback(player, "inserter_feedback", ok and "success" or "error",
        localised(ok and "filter-saved" or "filter-failed"))
      refresh_inserter_panel(player)
    else
      shop_gui.click(player, tags)
    end
    return
  end
  local selection = tags.trade_select_buy
  if name == "trade_mode_add_item" then
    local frame = buy_order_panel(player)
    if not frame then return end
    find_descendant(frame, constants.gui.buy_order_item).elem_value = nil
    find_descendant(frame, constants.gui.buy_order_price).text = ""
    refresh_trade_box_panel(player)
    return
  end
  if selection then
    local frame, box = buy_order_panel(player), current_box_record(player)
    local listing = box and orders.get_by_box_id(root().orders, box.box_id, selection)
    if frame and listing then
      find_descendant(frame, constants.gui.buy_order_item).elem_value = selection
      find_descendant(frame, constants.gui.buy_order_price).text = tostring(listing.unit_price)
      refresh_trade_box_panel(player)
    end
    return
  end
  if name == UBI_SAVE then
    local form = find_descendant(main_frame(player), UBI_SETTINGS)
    if not player.admin or not form then return end
    local base = find_descendant(form, UBI_BASE)
    local scale = find_descendant(form, UBI_SCALE)
    local saved = economy.set_ubi_rates(player, tonumber(base.text), tonumber(scale.text))
    local feedback = find_descendant(form, UBI_FEEDBACK)
    feedback.visible = true
    feedback.caption = localised(saved and "ubi-settings-saved" or "ubi-settings-invalid")
    return
  end

  if name == constants.gui.buy_order_save or name == constants.gui.buy_order_toggle
    or name == constants.gui.buy_order_delete or name == constants.gui.buy_order_reset_locks then
    local box = current_box_record(player)
    local order = box and orders.get_by_box_id(root().orders, box.box_id)
    if not box or box.entity.force ~= player.force then return end
    if order and order.buyer_id ~= player.index
      and runtime_state.order_wallet_id(order) ~= runtime_state.wallet_id_for_player(player.index) then return end
  end

  if name == constants.gui.mod_button then
    gui.toggle_main(player)
    return
  end

  if name == "trade_mode_close_main" then
    gui.close_main(player)
    return
  end

  if name == constants.gui.buy_order_cancel or name == constants.gui.buy_order_close then
    gui.hide_trade_box_panel(player)
    trade.note_trade_box_context(player.index, nil)
    return
  end

  if name == constants.gui.buy_order_fill_suggested then
    local frame = buy_order_panel(player)
    local item_name = find_descendant(frame, constants.gui.buy_order_item).elem_value
    if item_name then
      local suggested = pricing.get_suggested_price(suggested_prices, item_name)
      if suggested then
        find_descendant(frame, constants.gui.buy_order_price).text = tostring(suggested)
      end
    end
    refresh_trade_box_panel(player)
    return
  end

  if name == constants.gui.buy_order_save then
    local box_record = current_box_record(player)
    if not box_record then
      set_feedback(player, "trade_box_feedback", "error", localised("trade-box-feedback-no-selection"))
      return
    end

    local frame = buy_order_panel(player)
    local item_name = find_descendant(frame, constants.gui.buy_order_item).elem_value
    local unit_price = parse_numeric_text(find_descendant(frame, constants.gui.buy_order_price).text)
    if not item_name or not unit_price then
      set_feedback(player, "trade_box_feedback", "error", localised("trade-box-feedback-invalid"))
      refresh_trade_box_panel(player)
      return
    end

    local state = root()
    local existing = orders.get_by_box_id(state.orders, box_record.box_id, item_name)
    if existing then
      orders.update_order(state.orders, existing.id, {
        item_name = item_name,
        unit_price = unit_price,
        status = existing.status,
        tick = game.tick,
      })
    else
      if #orders.for_box(state.orders, box_record.box_id) >= #entities.box_inventory(box_record.entity) then
        set_feedback(player, "trade_box_feedback", "error", localised("buy-chest-full"))
        refresh_trade_box_panel(player)
        return
      end
      local created = orders.create_order(state.orders, {
        box_id = box_record.box_id,
        buyer_id = player.index,
        buyer_wallet_id = runtime_state.wallet_id_for_player(player.index),
        force_name = player_force_name(player),
        item_name = item_name,
        unit_price = unit_price,
        tick = game.tick,
      })
      if not created.ok then
        set_feedback(player, "trade_box_feedback", "error", localised("trade-box-feedback-existing"))
        refresh_trade_box_panel(player)
        return
      end
    end

    entities.sync_box_filters(box_record.box_id)
    entities.listing_counts(box_record, orders.get_by_box_id(state.orders, box_record.box_id, item_name))
    trade.note_trade_box_context(player.index, box_record.entity)
    if not existing then entities.initialize_box_inserter_prices(box_record) end
    entities.refresh_tags_for_box(box_record.box_id)
    trade.mark_box_dirty(box_record.box_id)
    set_feedback(player, "trade_box_feedback", "success", localised("trade-box-feedback-saved"))
    refresh_trade_box_panel(player)
    gui.refresh_main(player)
    return
  end

  if name == constants.gui.buy_order_toggle then
    local box_record = current_box_record(player)
    if not box_record then
      return
    end
    local item = find_descendant(buy_order_panel(player), constants.gui.buy_order_item).elem_value
    local order = item and orders.get_by_box_id(root().orders, box_record.box_id, item)
    if order then
      local new_status = order.status == "active" and "paused" or "active"
      orders.set_status(root().orders, order.id, new_status, game.tick)
      entities.refresh_tags_for_box(box_record.box_id)
      trade.mark_box_dirty(box_record.box_id)
      set_feedback(player, "trade_box_feedback", "success", localised("trade-box-feedback-status", localised_status(new_status)))
      refresh_trade_box_panel(player)
      gui.refresh_main(player)
    end
    return
  end

  if name == constants.gui.buy_order_delete then
    local box_record = current_box_record(player)
    if not box_record then
      return
    end
    local item = find_descendant(buy_order_panel(player), constants.gui.buy_order_item).elem_value
    local order = item and orders.get_by_box_id(root().orders, box_record.box_id, item)
    if order then
      orders.cancel_order(root().orders, order.id, game.tick)
      entities.sync_box_filters(box_record.box_id)
      entities.refresh_tags_for_box(box_record.box_id)
      trade.mark_box_dirty(box_record.box_id)
      if box_record.listing_counts then box_record.listing_counts[order.id] = nil end
      set_feedback(player, "trade_box_feedback", "success", localised("trade-box-feedback-deleted"))
      refresh_trade_box_panel(player)
      gui.refresh_main(player)
    end
    return
  end

  if name == constants.gui.buy_order_reset_locks then
    local box_record = current_box_record(player)
    if not box_record then
      set_feedback(player, "trade_box_feedback", "error", localised("trade-box-feedback-no-selection"))
      refresh_trade_box_panel(player)
      return
    end

    local cleared = 0
    for _, inserter_record in ipairs(entities.find_nearby_inserter_records(box_record)) do
      if inserter_record.pending_box_id == box_record.box_id and inserter_record.pending_item_name ~= nil
        and not inserter_record.entity.held_stack.valid_for_read then
        entities.clear_inserter_pending(inserter_record)
        cleared = cleared + 1
      end
    end

    set_feedback(player, "trade_box_feedback", "success", localised("trade-box-lock-reset-feedback", tostring(cleared)))
    refresh_trade_box_panel(player)
    return
  end

  if name == constants.gui.inserter_accept_price or name == constants.gui.inserter_reset_pending then
    local selected = current_inserter_entity(player)
    if not selected or selected.force ~= player.force then return end
    if name == constants.gui.inserter_accept_price then
      local record = entities.register_inserter(selected)
      local expected = event.element.tags
      if record.inserter_id ~= expected.inserter_id then return end
      local box_id = entities.accept_inserter_price(record, expected)
      if box_id then
        trade.mark_box_dirty(box_id)
        set_feedback(player, "inserter_feedback", "success", localised("inserter-feedback-accepted"))
      else
        set_feedback(player, "inserter_feedback", "error", localised("inserter-feedback-price-changed"))
      end
    else
      if not selected.held_stack.valid_for_read then entities.clear_inserter_pending(selected) end
      set_feedback(player, "inserter_feedback", "success", localised("inserter-feedback-reset"))
    end
    refresh_inserter_panel(player)
    return
  end

  if name == constants.gui.inserter_debug_toggle then
    local ui = ui_state(player.index)
    ui.inserter_debug_visible = not ui.inserter_debug_visible
    refresh_inserter_panel(player)
    return
  end

  if name == constants.gui.contract_create then
    local ui = ui_state(player.index)
    local amount = parse_numeric_text(ui.contract_amount)
    if ui.contract_title == "" or ui.contract_description == "" or not amount then
      set_feedback(player, "contract_feedback", "error", localised("contract-feedback-invalid"))
      gui.refresh_main(player)
      return
    end

    contracts.create_contract(root().contracts, {
      creator_id = player.index,
      creator_wallet_id = runtime_state.wallet_id_for_player(player.index),
      force_name = player_force_name(player),
      title = ui.contract_title,
      description = ui.contract_description,
      amount = amount,
      tick = game.tick,
    })

    ui.contract_title = ""
    ui.contract_description = ""
    ui.contract_amount = ""
    ui.selected_contract_id = nil
    set_feedback(player, "contract_feedback", "success", localised("contract-feedback-created"))
    gui.refresh_main(player)
    return
  end

  local selected_contract_id = ui_state(player.index).selected_contract_id
  if not selected_contract_id then
    return
  end

  if name == constants.gui.contract_assign then
    local result = contracts.assign_self(
      root().contracts,
      selected_contract_id,
      player.index,
      game.tick,
      player_force_name(player),
      runtime_state.wallet_id_for_player(player.index)
    )
    if not result.ok then
      set_feedback(player, "contract_feedback", "error", localised("contract-feedback-assign-failed", localised_error(result.error)))
    else
      set_feedback(player, "contract_feedback", "success", localised("contract-feedback-assigned"))
      notifications.notify_contract_assigned(result.contract, player.index)
    end
    gui.refresh_main(player)
    return
  end

  if name == constants.gui.contract_unassign then
    local result = contracts.unassign_self(root().contracts, selected_contract_id, player.index, game.tick, player_force_name(player))
    if not result.ok then
      set_feedback(player, "contract_feedback", "error", localised("contract-feedback-unassign-failed", localised_error(result.error)))
    else
      set_feedback(player, "contract_feedback", "success", localised("contract-feedback-unassigned"))
    end
    gui.refresh_main(player)
    return
  end

  if name == constants.gui.contract_delete then
    local result = contracts.delete_contract(root().contracts, selected_contract_id, player.index)
    if not result.ok then
      set_feedback(player, "contract_feedback", "error", localised("contract-feedback-delete-failed", localised_error(result.error)))
    else
      ui_state(player.index).selected_contract_id = nil
      set_feedback(player, "contract_feedback", "success", localised("contract-feedback-deleted"))
      if result.contract.assignee_id then
        notifications.notify_player(result.contract.assignee_id, localised("notification-contract-deleted", result.contract.title))
      end
    end
    gui.refresh_main(player)
    return
  end

  if name == constants.gui.contract_pay then
    local result = contracts.payout(root().contracts, root().ledger, selected_contract_id, player.index, game.tick, player_force_name(player))
    if not result.ok then
      set_feedback(player, "contract_feedback", "error", localised("contract-feedback-payout-failed", localised_error(result.error)))
    else
      set_feedback(player, "contract_feedback", "success", localised("contract-feedback-paid"))
    end
    gui.refresh_main(player)
  end
end

function gui.handle_text_changed(event)
  if event.element.name == "sink_quantity" then gui.refresh_context_panels(game.players[event.player_index]) return end
  local player = game.players[event.player_index]
  local shop = player.gui.screen.trade_shop
  if shop and (event.element == shop.quantity.amount or (shop.form and event.element == shop.form.price)) then
    shop.feedback.caption = ""
    shop_gui.refresh(player)
    return
  end
  local ui = ui_state(player.index)

  if event.element.name == constants.gui.market_filter then
    ui.market_filter = event.element.text
    refresh_market_tab(player)
    return
  end
  if event.element.name == constants.gui.contract_title then
    ui.contract_title = event.element.text
    return
  end
  if event.element.name == constants.gui.contract_description then
    ui.contract_description = event.element.text
    return
  end
  if event.element.name == constants.gui.contract_amount then
    ui.contract_amount = event.element.text
    return
  end
  if event.element.name == constants.gui.buy_order_price then
    refresh_trade_box_panel(player)
    return
  end
end

function gui.handle_elem_changed(event)
  local player = game.players[event.player_index]
  if event.element.name == "trade_sink_item" then
    gui.refresh_context_panels(player)
    return
  end
  local shop_frame = player.gui.screen.trade_shop
  if shop_frame and shop_frame.form and event.element == shop_frame.form.item then
    local shop = runtime_state.runtime().market_chests[shop_frame.tags.chest]
    local item = event.element.elem_value
    shop_frame.form.price.text = tostring((shop and shop.prices[item]) or suggested_prices[item] or "")
    shop_frame.feedback.caption = ""
    shop_gui.refresh(player)
    return
  end
  if event.element.name == constants.gui.buy_order_item then
    local box, item = current_box_record(player), event.element.elem_value
    local listing = box and item and orders.get_by_box_id(root().orders, box.box_id, item)
    find_descendant(buy_order_panel(player), constants.gui.buy_order_price).text = tostring(listing and listing.unit_price or suggested_prices[item] or "")
    set_feedback(player, "trade_box_feedback", nil, nil)
    refresh_trade_box_panel(player)
  end
end

function gui.handle_selection_state_changed(event)
  local player = game.players[event.player_index]
  if event.element.name ~= constants.gui.contract_list then
    return
  end

  local ui = ui_state(player.index)
  local index = event.element.selected_index or 0
  ui.selected_contract_id = ui.contract_list_ids[index]
  ui.contract_feedback = nil
  refresh_contract_detail(player)
end

function gui.handle_selected_tab_changed(event)
  if event.element.name ~= constants.gui.main_tabs then
    return
  end
  ui_state(event.player_index).selected_main_tab = event.element.selected_tab_index or 1
  gui.refresh_main(game.players[event.player_index])
end

function gui.refresh_context_panels(player)
  shop_gui.refresh(player)
  local sink = player.gui.relative.trade_sink_info
  local opened = player.opened
  local options = player.gui.relative.trade_options
  local eligible = (type(opened) == "table" or type(opened) == "userdata") and opened.valid
    and opened.object_name == "LuaEntity" and shops.container(opened) and opened.force == player.force
  -- Cargo wagons open the container inventory. The train schedule has a
  -- separate GUI. Replace stale train anchors when loading an existing save.
  local inventory_gui = defines.relative_gui_type.container_gui
  if options and (not eligible or options.tags.unit ~= opened.unit_number or options.anchor.gui ~= inventory_gui) then
    options.destroy()
    options = nil
  end
  if eligible and not options then
    options = player.gui.relative.add{type="frame", name="trade_options", tags={unit=opened.unit_number},
      anchor={gui=inventory_gui,
        position=defines.relative_gui_position.right}}
    options.add{type="checkbox", name="trade_enabled", state=false, caption="Allow other teams to purchase", tags={unit=opened.unit_number}}
  end
  if (type(opened) == "table" or type(opened) == "userdata") and opened.valid
    and opened.object_name == "LuaEntity" and opened.name == shops.sink then
    local shop = shops.register(opened)
    sink = sink or player.gui.relative.add({type = "frame", name = "trade_sink_info", direction = "vertical",
      anchor = {gui = defines.relative_gui_type.container_gui, position = defines.relative_gui_position.right, name = shops.sink}})
    local info = sink.info or sink.add({type = "label", name = "info"})
    local rate = shops.rate()
    local wallet = runtime_state.wallet_id_for_force(opened.force.name)
    local balance = wallet and ledger.get_balance(runtime_state.root().ledger, wallet) or 0
    info.style.single_line = false
    info.caption = localised("sink-info", string.format("%.2f", rate * 100), opened.force.name, shop.paid, balance)
    if not sink.preview then
      sink.add({type = "line", direction = "horizontal"})
      sink.add({type = "label", style = "bold_label", caption = localised("sink-preview")})
      sink.add({type = "choose-elem-button", name = "trade_sink_item", elem_type = "item"})
      sink.add{type="label",caption="Quantity"}
      sink.add{type="textfield",name="sink_quantity",text="1",numeric=true,allow_negative=false,allow_decimal=false,tooltip="Quantity to value"}
      sink.add({type = "label", name = "preview"})
    end
    sink.preview.style.single_line = false
    if not sink.history then
      sink.add{type="line", direction="horizontal"}
      sink.add{type="label", style="bold_label", caption="Recent deposits · estimated value"}
      sink.add{type="label", name="history"}.style.single_line = false
    end
    sink.history.caption = shop.history and table.concat(shop.history, "\n") or "—"
    local unsupported = {}
    for _, stack in pairs(shops.inventory(opened).get_contents()) do
      if not suggested_prices[stack.name] then unsupported[#unsupported+1]="[item="..stack.name.."] × "..stack.count end
    end
    local retained = sink.retained or sink.add{type="label",name="retained"}
    retained.visible = #unsupported > 0
    retained.caption = "No RRP · kept in chest\n"..table.concat(unsupported,"  ")
    retained.style.single_line = false
    retained.style.maximal_width = 310
    local item = sink.trade_sink_item.elem_value
    local rrp = suggested_prices[item]
    if rate == 0 then
      sink.preview.caption = localised("sink-paused")
    elseif rrp then
      local stack = prototypes.item[item].stack_size
      local each = string.format("%.2f", rrp * rate)
      local full_stack = string.format("%.2f", rrp * stack * rate)
      local quantity = tonumber(sink.sink_quantity.text) or 0
      sink.preview.caption = {"",localised("sink-quote", rrp, each, stack, full_stack),string.format("\n%d items     %.2f gold", math.min(quantity,2147483647), math.min(quantity,2147483647)*rrp*rate)}
    else
      sink.preview.caption = localised(item and "sink-unknown" or "sink-choose")
    end
  elseif sink then
    sink.destroy()
  end
  refresh_mod_button(player)
  if buy_order_panel(player) then
    refresh_trade_box_panel(player)
  end
  if inserter_panel(player) then
    refresh_inserter_panel(player)
  end
  if main_frame(player) then
    gui.refresh_main(player)
  end
end

function gui.economy_layout_contract()
  return {
    headline_graph_stack_direction = ECONOMY_LAYOUT.headline_graph_stack_direction,
    headline_graph_width = ECONOMY_LAYOUT.headline_graph_width,
    headline_graph_height = ECONOMY_LAYOUT.headline_graph_height,
    player_graph_width = ECONOMY_LAYOUT.player_graph_width,
    player_graph_height = ECONOMY_LAYOUT.player_graph_height,
  }
end

function gui.inserter_panel_contract()
  return {
    minimal_width = INSERTER_PANEL_LAYOUT.minimal_width,
    anchor = {
      gui = INSERTER_PANEL_LAYOUT.anchor.gui,
      position = INSERTER_PANEL_LAYOUT.anchor.position,
      type = INSERTER_PANEL_LAYOUT.anchor.type,
    },
  }
end

return gui
