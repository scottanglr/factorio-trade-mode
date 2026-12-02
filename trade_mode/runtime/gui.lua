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
local ubi = require("trade_mode.core.ubi")
local util = require("trade_mode.core.util")
local trade = require("trade_mode.runtime.trade")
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
    selected_inserter_id = nil,
    inserter_min_price = "",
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
  if not player or not player.valid then
    return nil
  end

  local opened = player.opened
  if opened and opened.valid and opened.object_name == "LuaEntity" and opened.type == "inserter" then
    return opened
  end

  local selected = player.selected
  if selected and selected.valid and selected.type == "inserter" then
    return selected
  end

  return nil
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
  return 3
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

local function add_series_graph(player, parent, chart_key, title, series, widget_width, widget_height)
  local frame = parent.add({type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical"})
  frame.style.horizontally_stretchable = true

  if #series == 0 then
    frame.add({type = "label", style = "caption_label", caption = title})
    frame.add({type = "label", style = "caption_label", caption = localised("graph-empty")})
    return
  end

  local summary = graph_series.summary(series)
  local title_label = frame.add({
    type = "label",
    style = "bold_label",
    caption = title,
  })
  title_label.style.single_line = false
  title_label.style.horizontally_stretchable = true

  local summary_label = frame.add({
    type = "label",
    style = "caption_label",
    caption = {
      "",
      localised("latest-avg-peak", rounded_localised_money(summary.latest), rounded_localised_money(summary.average), rounded_localised_money(summary.peak)),
    },
  })
  summary_label.style.single_line = false
  summary_label.style.horizontally_stretchable = true

  local graph_drawn = charts_runtime.render_series_camera(
    player,
    frame,
    chart_key,
    series,
    localised("latest-avg-peak", rounded_localised_money(summary.latest), rounded_localised_money(summary.average), rounded_localised_money(summary.peak)),
    widget_width,
    widget_height
  )
  if not graph_drawn then
    frame.add({type = "label", style = "caption_label", caption = localised("graph-empty")})
  end

  frame.add({
    type = "label",
    style = "caption_label",
    caption = localised("graph-window-note", tostring(GRAPH_BUCKET_SECONDS), tostring(GRAPH_WINDOW_MINUTES)),
  })
end

local function add_player_income_graph(player, parent, force_name, metrics_state, second)
  local frame = parent.add({type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical"})
  frame.style.horizontally_stretchable = true

  local rows = graph_series.per_player_income(metrics_state, second, GRAPH_WINDOW_SECONDS, GRAPH_BUCKET_COUNT, force_name, function(player_id)
    return runtime_state.player_in_force(player_id, force_name)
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
    local base_name = runtime_state.player_name(row.player_id)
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
      "latest-avg-peak",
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
    ECONOMY_LAYOUT.player_graph_height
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

  local order = orders.get_by_box_id(root().orders, box_record.box_id)
  local item_picker = find_descendant(frame, constants.gui.buy_order_item)
  local selected_item = item_picker and item_picker.elem_value or nil
  local suggested_label = find_descendant(frame, TRADE_BOX_SUGGESTED)
  local status_label = find_descendant(frame, TRADE_BOX_STATUS)
  local stored_label = find_descendant(frame, TRADE_BOX_STORED)
  local last_trade_label = find_descendant(frame, TRADE_BOX_LAST_TRADE)
  local total_label = find_descendant(frame, TRADE_BOX_TOTAL)
  local toggle_button = find_descendant(frame, constants.gui.buy_order_toggle)
  local delete_button = find_descendant(frame, constants.gui.buy_order_delete)
  local feedback_label = find_descendant(frame, constants.gui.buy_order_feedback)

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
    stored_label.caption = localised("stored-count", box_record.tracked_item_count or 0)
    last_trade_label.caption = localised("last-trade-label", format.localised_tick_age(game.tick, order.last_trade_tick))
    total_label.caption = localised("lifetime-traded", format.localised_money(order.total_traded or 0))
    toggle_button.caption = order.status == "active" and localised("pause-order") or localised("resume-order")
    toggle_button.enabled = true
    delete_button.enabled = true
  else
    status_label.caption = localised("status-label", localised("no-active-order"))
    stored_label.caption = localised("stored-count", box_record.tracked_item_count or 0)
    last_trade_label.caption = localised("last-trade-label", localised("never"))
    total_label.caption = localised("lifetime-traded", format.localised_money(0))
    toggle_button.caption = localised("pause-order")
    toggle_button.enabled = false
    delete_button.enabled = false
  end

  refresh_trade_box_lock_section(frame, box_record)
end

local function trade_box_context_for_inserter(selected, record)
  local runtime = runtime_state.runtime()
  if record and record.pending_box_id then
    local pending = runtime.trade_boxes[record.pending_box_id]
    if pending and pending.entity and pending.entity.valid then
      return pending
    end
  end

  local drop_target = selected and selected.drop_target
  if drop_target and drop_target.valid and drop_target.name == constants.entity_name then
    local target_record = runtime.trade_boxes[util.id_key(drop_target.unit_number)]
    if target_record and target_record.entity and target_record.entity.valid then
      return target_record
    end
  end

  if not record or not record.inserter_id then
    return nil
  end

  for _, box_record in pairs(runtime.trade_boxes) do
    if box_record.entity and box_record.entity.valid and box_record.entity.surface.index == selected.surface.index then
      local nearby = entities.find_nearby_inserter_records(box_record)
      for _, nearby_record in ipairs(nearby) do
        if nearby_record.inserter_id == record.inserter_id then
          return box_record
        end
      end
    end
  end

  return nil
end

local function inserter_trade_context(selected, record)
  local box_record = trade_box_context_for_inserter(selected, record)
  local order = box_record and orders.get_by_box_id(root().orders, box_record.box_id) or nil
  return box_record, order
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

  if not selected.disabled_by_script then
    return localised("inserter-status-ready")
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

  local min_unit_price = record and record.min_unit_price or nil
  if min_unit_price == nil then
    return localised("inserter-status-min-not-set")
  end

  local settled_unit_price = inserter_settled_unit_price(record, order)
  if settled_unit_price ~= nil and settled_unit_price < min_unit_price then
    return localised(
      "inserter-status-price-too-low",
      format.localised_money(settled_unit_price),
      format.localised_money(min_unit_price)
    )
  end

  local buyer_wallet_id = runtime_state.order_wallet_id(order) or order.buyer_id
  local buyer_balance = ledger.get_balance(root().ledger, buyer_wallet_id)
  if buyer_balance < order.unit_price then
    return localised("inserter-status-no-funds")
  end

  return localised("inserter-status-script-blocked")
end

local function inserter_diagnosis_lines(player, selected, record)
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

  local box_record, order = inserter_trade_context(selected, record)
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

  local settled_unit_price = inserter_settled_unit_price(record, order)
  local min_unit_price = record and record.min_unit_price or nil
  lines[#lines + 1] = localised(
    "inserter-diagnosis-price-context",
    format.localised_money(settled_unit_price),
    min_unit_price and format.localised_money(min_unit_price) or localised("not-set")
  )

  if min_unit_price == nil then
    lines[#lines + 1] = localised("inserter-diagnosis-min-not-set")
    return lines
  end

  if settled_unit_price < min_unit_price then
    lines[#lines + 1] = localised(
      "inserter-diagnosis-price-too-low",
      format.localised_money(settled_unit_price),
      format.localised_money(min_unit_price)
    )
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
  local ui = ui_state(player.index)
  local selected_inserter_id = util.id_key(selected.unit_number)
  if ui.selected_inserter_id ~= selected_inserter_id then
    ui.selected_inserter_id = selected_inserter_id
    ui.inserter_min_price = record and record.min_unit_price and tostring(record.min_unit_price) or ""
    ui.inserter_debug_visible = false
    ui.inserter_feedback = nil
    local existing_input = find_descendant(frame, constants.gui.inserter_min_price)
    if existing_input then existing_input.text = ui.inserter_min_price end
  end

  local content = find_descendant(frame, INSERTER_CONTENT)
  clear_children(content)
  local box_record, order = inserter_trade_context(selected, record)
  local settled_unit_price = inserter_settled_unit_price(record, order)
  local last_lock_seen_tick = record and record.last_seen_tick and record.last_seen_tick > 0 and record.last_seen_tick or nil
  local has_pending_state =
    record and
    record.pending_box_id ~= nil and
    record.pending_item_name ~= nil and
    util.is_positive_integer(record.pending_unit_price)

  add_wrapped_label(content, "bold_label", localised("trade-status"))
  add_wrapped_detail_row(content, localised("status"), inserter_status_caption(selected, record, box_record, order))
  add_wrapped_detail_row(content, localised("trade-order"), inserter_order_caption(order))
  add_wrapped_detail_row(
    content,
    localised("drop-target"),
    box_record and entities.describe_box(box_record.box_id) or describe_entity_target(selected.drop_target)
  )

  if not find_descendant(frame, constants.gui.inserter_min_price) then
  local edit_row = frame.add({type = "flow", direction = "horizontal", style = "player_input_horizontal_flow"})
  edit_row.style.horizontally_stretchable = true
  edit_row.add({type = "label", style = "caption_label", caption = localised("minimum-acceptable-price")})
  local price_input = edit_row.add({
    type = "textfield",
    name = constants.gui.inserter_min_price,
    text = ui.inserter_min_price or "",
    numeric = true,
    allow_decimal = false,
    allow_negative = false,
    clear_and_focus_on_right_click = true,
  })
  price_input.style.width = 110
  edit_row.add({
    type = "button",
    name = constants.gui.inserter_min_price_save,
    caption = localised("save"),
  })
  edit_row.add({
    type = "button",
    name = constants.gui.inserter_reset_pending,
    caption = localised("inserter-reset-trading"),
  })
  end

  add_wrapped_detail_row(content, localised("last-trade"), format.localised_tick_age(game.tick, stats and stats.last_trade_tick or nil))
  add_wrapped_detail_row(content, localised("lifetime-payout"), format.localised_money(stats and stats.lifetime_payout or 0))
  add_wrapped_label(content, "caption_label", localised("inserter-min-price-note"))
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

    local diagnosis_lines = inserter_diagnosis_lines(player, selected, record)
    add_wrapped_label(content, "bold_label", localised("inserter-diagnosis-header"))
    for _, line in ipairs(diagnosis_lines) do
      add_wrapped_label(content, "caption_label", line)
    end
  end
end

local function filtered_orders(player)
  local filter_text = string.lower(ui_state(player.index).market_filter or "")
  local list = {}
  for _, order in ipairs(orders.list_current(root().orders)) do
    if filter_text == "" or string.find(string.lower(order.item_name), filter_text, 1, true) then
      list[#list + 1] = order
    end
  end
  return list
end

local function refresh_market_tab(player)
  local summary = main_element(player, constants.gui.market_results)
  local scroll = main_element(player, MARKET_SCROLL)
  local summary_content = main_element(player, MARKET_SUMMARY)
  if not summary or not scroll or not summary_content then
    return
  end

  local market_orders = filtered_orders(player)
  summary.caption = localised("listings-count", #market_orders)
  clear_children(summary_content)

  local active_count = 0
  local paused_count = 0
  local buyers = {}
  for _, order in ipairs(market_orders) do
    if order.status == "active" then
      active_count = active_count + 1
    elseif order.status == "paused" then
      paused_count = paused_count + 1
    end
    buyers[order.buyer_id] = true
  end

  local buyer_count = 0
  for _ in pairs(buyers) do
    buyer_count = buyer_count + 1
  end

  add_detail_row(summary_content, localised("matching-orders"), tostring(#market_orders))
  add_detail_row(summary_content, localised("active-orders"), tostring(active_count))
  add_detail_row(summary_content, localised("paused-orders"), tostring(paused_count))
  add_detail_row(summary_content, localised("buyers"), tostring(buyer_count))

  local force_name = player_force_name(player)
  local snapshot = economy.snapshot(force_name)
  local second = runtime_state.current_second(game.tick)
  local state = root()
  local last_minute_trade = metrics.trade_last_minute(state.metrics, second, force_name)
  local last_minute_ubi = metrics.ubi_last_minute(state.metrics, second, force_name)
  local online_player_count = #runtime_state.online_player_ids(force_name)
  local team_gold_per_second, ore_per_player_per_minute =
    ubi.compute_team_gold_per_second(constants.ubi, snapshot.recent_raw_ore_per_minute, online_player_count)

  summary_content.add({type = "line", direction = "horizontal"})
  add_wrapped_label(summary_content, "bold_label", localised("market-economy"))
  add_detail_row(summary_content, localised("last-minute-trade"), format.localised_money(last_minute_trade))
  add_detail_row(summary_content, localised("last-minute-ubi"), format.localised_money(last_minute_ubi))
  add_detail_row(summary_content, localised("ore-throughput"), localised("units-per-minute-compact", string.format("%.1f", snapshot.recent_raw_ore_per_minute)))
  add_wrapped_label(summary_content, "caption_label", localised("ubi-formula"))
  add_wrapped_label(
    summary_content,
    "caption_label",
    localised(
      "ubi-variables",
      string.format("%.2f", constants.ubi.base_income or 0),
      string.format("%.3f", constants.ubi.income_scale or 0),
      string.format("%.3f", constants.ubi.income_exponent or 0),
      tostring(online_player_count)
    )
  )
  add_wrapped_label(
    summary_content,
    "caption_label",
    localised(
      "ubi-sample",
      string.format("%.2f", ore_per_player_per_minute or 0),
      string.format("%.2f", team_gold_per_second or 0)
    )
  )
  add_wrapped_label(summary_content, "caption_label", localised("market-filter-note"))
  add_wrapped_label(summary_content, "caption_label", localised("market-trade-box-note"))

  clear_children(scroll)
  if #market_orders == 0 then
    scroll.add({type = "label", style = "caption_label", caption = localised("no-buy-orders-match")})
    return
  end

  local table_element = scroll.add({type = "table", name = constants.gui.market_orders_table, style = "table_with_selection", column_count = 6})
  table_element.style.horizontally_stretchable = true
  table_element.draw_horizontal_line_after_headers = true
  table_element.add({type = "label", style = "bold_label", caption = localised("item")})
  table_element.add({type = "label", style = "bold_label", caption = localised("price")})
  table_element.add({type = "label", style = "bold_label", caption = localised("buyer")})
  table_element.add({type = "label", style = "bold_label", caption = localised("box")})
  table_element.add({type = "label", style = "bold_label", caption = localised("status")})
  table_element.add({type = "label", style = "bold_label", caption = localised("last-trade")})
  for _, order in ipairs(market_orders) do
    table_element.add({type = "label", caption = item_caption(order.item_name)})
    table_element.add({type = "label", caption = format.localised_money(order.unit_price)})
    table_element.add({type = "label", caption = runtime_state.player_name(order.buyer_id)})
    table_element.add({type = "label", caption = entities.describe_box(order.box_id)})
    table_element.add({type = "label", caption = localised_status(order.status)})
    table_element.add({type = "label", caption = format.localised_tick_age(game.tick, order.last_trade_tick)})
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
  local force_name = player_force_name(player)
  local visible_for_force = selected
  if not visible_for_force then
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

  if selected.creator_id == current_player_id and selected.assignee_id ~= nil and selected.status == "assigned" then
    local payout_flow = container.add({type = "flow", direction = "horizontal"})
    payout_flow.style.horizontally_stretchable = true
    local button = payout_flow.add({type = "button", name = constants.gui.contract_pay, caption = localised("pay-assignee")})
    button.style.horizontally_stretchable = true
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

local function refresh_economy_tab(player)
  local container = main_element(player, constants.gui.economy_tab)
  if not container then
    return
  end
  clear_children(container)

  local force_name = player_force_name(player)
  local snapshot = economy.snapshot(force_name)
  local second = runtime_state.current_second(game.tick)
  local state = root()

  local cards = container.add({type = "flow", direction = "horizontal"})
  cards.style.horizontally_stretchable = true
  cards.style.horizontal_spacing = 12
  add_metric_card(cards, localised("ubi-rate"), localised("gold-per-second", string.format("%.2f", snapshot.gold_per_second)), localised("current-force-payout"))
  add_metric_card(cards, localised("ore-throughput"), localised("units-per-minute-compact", string.format("%.1f", snapshot.recent_raw_ore_per_minute)), localised("tracked-raw-ore-force"))
  add_metric_card(cards, localised("last-minute-ubi"), format.localised_money(metrics.ubi_last_minute(state.metrics, second, force_name)), localised("rolling-window"))
  add_metric_card(cards, localised("last-minute-trade"), format.localised_money(metrics.trade_last_minute(state.metrics, second, force_name)), localised("rolling-window"))

  local graph_stack = container.add({type = "flow", direction = ECONOMY_LAYOUT.headline_graph_stack_direction})
  graph_stack.style.horizontally_stretchable = true
  graph_stack.style.vertical_spacing = 12

  local trade_income_series = graph_series.trade(state.metrics, second, GRAPH_WINDOW_SECONDS, GRAPH_BUCKET_COUNT, force_name)
  local ubi_income_series = graph_series.ubi(state.metrics, second, GRAPH_WINDOW_SECONDS, GRAPH_BUCKET_COUNT, force_name)
  local total_income_series = graph_series.combine(trade_income_series, ubi_income_series)
  add_series_graph(player, graph_stack, "trade-income", localised("income-graph-trade"), trade_income_series, ECONOMY_LAYOUT.headline_graph_width, ECONOMY_LAYOUT.headline_graph_height)
  add_series_graph(player, graph_stack, "ubi-income", localised("income-graph-ubi"), ubi_income_series, ECONOMY_LAYOUT.headline_graph_width, ECONOMY_LAYOUT.headline_graph_height)
  add_series_graph(player, graph_stack, "total-income", localised("income-graph-total"), total_income_series, ECONOMY_LAYOUT.headline_graph_width, ECONOMY_LAYOUT.headline_graph_height)

  local player_graph_row = container.add({type = "flow", direction = "horizontal"})
  player_graph_row.style.horizontally_stretchable = true
  add_player_income_graph(player, player_graph_row, force_name, state.metrics, second)

  local upper_row = container.add({type = "flow", direction = "horizontal"})
  upper_row.style.horizontally_stretchable = true
  upper_row.style.horizontal_spacing = 12

  local _, ore_content = add_section(upper_row, localised("ore-throughput"))
  local ore_table = ore_content.add({type = "table", column_count = 2})
  ore_table.style.horizontally_stretchable = true
  add_two_column_header(ore_table, localised("resource"), localised("units-per-minute"))
  for _, ore_name in ipairs(constants.ore_names) do
    ore_table.add({type = "label", caption = item_caption(ore_name)})
    ore_table.add({type = "label", caption = string.format("%.1f", snapshot.breakdown_per_minute[ore_name] or 0)})
  end

  local _, balance_content = add_section(upper_row, localised("top-balances"))
  local balance_rows = runtime_state.force_wallet_rows(force_name, 5)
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
  local columns = container.add({type = "flow", direction = "horizontal"})
  columns.style.horizontally_stretchable = true
  columns.style.horizontal_spacing = 12

  local left = columns.add({type = "flow", direction = "vertical"})
  left.style.horizontally_stretchable = true
  left.style.vertical_spacing = 12

  local toolbar = left.add({type = "frame", style = "subheader_frame"})
  toolbar.style.horizontally_stretchable = true
  toolbar.add({type = "label", style = "subheader_caption_label", caption = localised("buy-orders")})
  add_horizontal_pusher(toolbar)
  toolbar.add({type = "label", style = "caption_label", caption = localised("filter")})
  local filter_field = toolbar.add({type = "textfield", name = constants.gui.market_filter, text = ui_state(player.index).market_filter or ""})
  filter_field.style.minimal_width = 220
  toolbar.add({type = "label", name = constants.gui.market_results, style = "caption_label", caption = localised("listings-count", 0)})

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
  sidebar.style.minimal_width = 250
  sidebar.style.maximal_width = 250
  sidebar.style.vertical_spacing = 12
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
  local frame = player.gui.relative.add({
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
  local save_button = primary_buttons.add({type = "button", name = constants.gui.buy_order_save, caption = localised("save-order")})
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

function gui.show_selected_inserter(player)
  destroy_named_panel(player, constants.gui.inserter_panel)
  local selected = current_inserter_entity(player)
  if not selected or not selected.valid or selected.type ~= "inserter" then
    return
  end

  local frame = player.gui.relative.add({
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
  local content = content_frame.add({type = "flow", name = INSERTER_CONTENT, direction = "vertical"})
  content.style.horizontally_stretchable = true
  content.style.vertical_spacing = 8
  local ui = ui_state(player.index)
  local selected_inserter_id = util.id_key(selected.unit_number)
  local record = entities.register_inserter(selected)
  ui.selected_inserter_id = selected_inserter_id
  ui.inserter_min_price = record and record.min_unit_price and tostring(record.min_unit_price) or ""
  ui.inserter_debug_visible = false
  ui.inserter_feedback = nil
  refresh_inserter_panel(player)
end

function gui.handle_click(event)
  local player = game.players[event.player_index]
  local name = event.element.name
  if name == constants.gui.buy_order_save or name == constants.gui.buy_order_toggle
    or name == constants.gui.buy_order_delete or name == constants.gui.buy_order_reset_locks then
    local box = current_box_record(player)
    local order = box and orders.get_by_box_id(root().orders, box.box_id)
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
    local existing = orders.get_by_box_id(state.orders, box_record.box_id)
    if existing then
      orders.update_order(state.orders, existing.id, {
        item_name = item_name,
        unit_price = unit_price,
        status = existing.status,
        tick = game.tick,
      })
    else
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
    box_record.tracked_item_count = entities.box_inventory(box_record.entity).get_item_count(item_name)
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
    local order = orders.get_by_box_id(root().orders, box_record.box_id)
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
    local order = orders.get_by_box_id(root().orders, box_record.box_id)
    if order then
      orders.cancel_order(root().orders, order.id, game.tick)
      entities.sync_box_filters(box_record.box_id)
      entities.refresh_tags_for_box(box_record.box_id)
      trade.mark_box_dirty(box_record.box_id)
      box_record.tracked_item_count = 0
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

  if name == constants.gui.inserter_min_price_save or name == constants.gui.inserter_reset_pending then
    local selected = current_inserter_entity(player)
    if selected and selected.force.name ~= player.force.name then return end
  end

  if name == constants.gui.inserter_min_price_save then
    local selected = current_inserter_entity(player)
    if not selected or not selected.valid or selected.type ~= "inserter" then
      set_feedback(player, "inserter_feedback", "error", localised("inserter-feedback-no-selection"))
      refresh_inserter_panel(player)
      return
    end

    local ui = ui_state(player.index)
    local text = ui.inserter_min_price or ""
    local min_unit_price = nil
    if text ~= "" then
      min_unit_price = parse_numeric_text(text)
      if not min_unit_price then
        set_feedback(player, "inserter_feedback", "error", localised("inserter-feedback-invalid"))
        refresh_inserter_panel(player)
        return
      end
    end

    local updated = entities.set_inserter_min_price(selected, min_unit_price)
    if not updated.ok then
      set_feedback(player, "inserter_feedback", "error", localised("inserter-feedback-save-failed"))
    elseif min_unit_price then
      set_feedback(player, "inserter_feedback", "success", localised("inserter-feedback-saved", format.localised_money(min_unit_price)))
    else
      set_feedback(player, "inserter_feedback", "success", localised("inserter-feedback-cleared"))
    end
    ui.inserter_min_price = min_unit_price and tostring(min_unit_price) or ""
    refresh_inserter_panel(player)
    return
  end

  if name == constants.gui.inserter_reset_pending then
    local selected = current_inserter_entity(player)
    if not selected or not selected.valid or selected.type ~= "inserter" then
      set_feedback(player, "inserter_feedback", "error", localised("inserter-feedback-no-selection"))
      refresh_inserter_panel(player)
      return
    end

    if not selected.held_stack.valid_for_read then entities.clear_inserter_pending(selected) end
    set_feedback(player, "inserter_feedback", "success", localised("inserter-feedback-reset"))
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
  local player = game.players[event.player_index]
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
  if event.element.name == constants.gui.inserter_min_price then
    ui.inserter_min_price = event.element.text
    return
  end
end

function gui.handle_elem_changed(event)
  local player = game.players[event.player_index]
  if event.element.name == constants.gui.buy_order_item then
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
