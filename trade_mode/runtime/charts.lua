local constants = require("trade_mode.runtime.constants")
local runtime_state = require("trade_mode.runtime.state")

local factorio_charts = require("__factorio-charts__.charts")

local charts = {}

local SURFACE_NAME = "trade_mode_charts_surface"
local VIEWPORT_WIDTH = 640
local VIEWPORT_HEIGHT = 220
local DEFAULT_WIDGET_WIDTH = 360
local DEFAULT_WIDGET_HEIGHT = 140
local SERIES_NAME = "gold"

local function format_axis_number(value)
  return (string.format("%.2f", value):gsub("0+$", ""):gsub("%.$", ""))
end

local function format_gold_axis_label(value)
  return format_axis_number(value) .. "g"
end

local function ensure_runtime_charts()
  local runtime = runtime_state.runtime()
  runtime.charts = runtime.charts or {
    surface_data = nil,
    render_states_by_player = {},
  }
  runtime.charts.render_states_by_player = runtime.charts.render_states_by_player or {}
  return runtime.charts
end

local function ensure_surface_data()
  local chart_runtime = ensure_runtime_charts()
  local surface_data = chart_runtime.surface_data
  if not surface_data or not surface_data.surface or not surface_data.surface.valid then
    surface_data = factorio_charts.create_surface(SURFACE_NAME, {
      viewport_width = VIEWPORT_WIDTH,
      viewport_height = VIEWPORT_HEIGHT,
    })
    chart_runtime.surface_data = surface_data
  end

  if surface_data and surface_data.surface and surface_data.surface.valid then
    for _, force in pairs(game.forces) do
      force.set_surface_hidden(surface_data.surface, true)
    end
  end

  return surface_data
end

local function ensure_render_state(player_index, chart_key)
  local chart_runtime = ensure_runtime_charts()
  chart_runtime.render_states_by_player[player_index] = chart_runtime.render_states_by_player[player_index] or {}
  local player_states = chart_runtime.render_states_by_player[player_index]
  if not player_states[chart_key] then
    local surface_data = ensure_surface_data()
    player_states[chart_key] = factorio_charts.create_render_state(surface_data, {
      viewport_width = VIEWPORT_WIDTH,
      viewport_height = VIEWPORT_HEIGHT,
    })
  end
  return player_states[chart_key]
end

local function to_ring_buffer_from_map(series_map)
  local names = {}
  local max_length = 0
  for name, values in pairs(series_map) do
    if type(values) == "table" then
      names[#names + 1] = name
      if #values > max_length then
        max_length = #values
      end
    end
  end

  if #names == 0 then
    names[1] = SERIES_NAME
    series_map = {[SERIES_NAME] = {0, 0}}
    max_length = 2
  elseif max_length == 0 then
    max_length = 2
  elseif max_length == 1 then
    max_length = 2
  end

  table.sort(names, function(left, right)
    return tostring(left) < tostring(right)
  end)

  local data = {}
  local counts = {}
  local sums = {}
  for _, name in ipairs(names) do
    counts[name] = max_length
    sums[name] = 0
  end

  for index = 1, max_length do
    local bucket = {}
    for _, name in ipairs(names) do
      local values = series_map[name] or {}
      local value = values[index] or 0
      bucket[name] = value
      sums[name] = sums[name] + value
    end
    data[index] = bucket
  end

  return data, counts, sums
end

local function add_camera_widget(parent, camera, surface_index, widget_width, widget_height, tooltip)
  local camera_widget = parent.add({
    type = "camera",
    position = camera.position,
    surface_index = surface_index,
    zoom = camera.zoom,
  })
  camera_widget.style.minimal_width = widget_width
  camera_widget.style.maximal_width = widget_width
  camera_widget.style.minimal_height = widget_height
  camera_widget.style.maximal_height = widget_height

  if tooltip then
    camera_widget.tooltip = tooltip
  end

  return camera_widget
end

function charts.initialize()
  local surface_data = ensure_surface_data()
  local restyle_chunk = factorio_charts.surface and factorio_charts.surface.restyle_chunk
  if not surface_data or not restyle_chunk then
    return
  end

  for _, player_states in pairs(ensure_runtime_charts().render_states_by_player) do
    for _, render_state in pairs(player_states) do
      restyle_chunk(surface_data, render_state.chunk)
    end
  end
end

function charts.hide_surface_for_force(force)
  if not force or not force.valid then
    return
  end
  local surface_data = ensure_surface_data()
  if surface_data and surface_data.surface and surface_data.surface.valid then
    force.set_surface_hidden(surface_data.surface, true)
  end
end

function charts.destroy_player_state(player_index)
  local chart_runtime = ensure_runtime_charts()
  local player_states = chart_runtime.render_states_by_player[player_index]
  if not player_states then
    return
  end

  local surface_data = chart_runtime.surface_data
  if surface_data then
    for _, render_state in pairs(player_states) do
      factorio_charts.destroy_render_state(surface_data, render_state)
    end
  end

  chart_runtime.render_states_by_player[player_index] = nil
end

function charts.series_color(index)
  return factorio_charts.get_series_color(index)
end

function charts.series_limit()
  return factorio_charts.get_max_series and factorio_charts.get_max_series() or 12
end

local function time_ago(seconds)
  if seconds == 0 then return "0" end
  return "-" .. format_axis_number(seconds / 60) .. "m"
end

function charts.render_multi_series_camera(player, parent, chart_key, series_map, tooltip, widget_width, widget_height, options)
  if not player or not player.valid then
    return false
  end
  if type(series_map) ~= "table" then
    return false
  end

  local surface_data = ensure_surface_data()
  local render_state = ensure_render_state(player.index, chart_key)
  if not render_state or not render_state.chunk then
    return false
  end

  factorio_charts.clear_render_state(render_state)
  factorio_charts.ensure_tile_coverage(surface_data, render_state.chunk, {
    viewport_width = VIEWPORT_WIDTH,
    viewport_height = VIEWPORT_HEIGHT,
  })

  widget_width = widget_width or DEFAULT_WIDGET_WIDTH
  widget_height = widget_height or DEFAULT_WIDGET_HEIGHT
  local camera = factorio_charts.get_camera_params(render_state.chunk, {
    viewport_width = VIEWPORT_WIDTH,
    viewport_height = VIEWPORT_HEIGHT,
    widget_width = widget_width,
    widget_height = widget_height,
  })
  local data, counts, sums = to_ring_buffer_from_map(series_map)
  -- Factorio Charts ranks colours by sum, breaking ties alphabetically. Equal
  -- sort weights keep a team's colour consistent across metrics and refreshes.
  if options and options.alphabetical then
    for name in pairs(sums) do sums[name] = 0 end
  end
  local render_line_graph = (factorio_charts.render and factorio_charts.render.line_graph) or factorio_charts.render_line_graph
  local ordered_sums, line_ids = render_line_graph(surface_data.surface, render_state.chunk, {
    data = data,
    index = 0,
    length = #data,
    counts = counts,
    sum = sums,
    label_format = options and options.items and format_axis_number or format_gold_axis_label,
    y_range = "zero",
    nice_ticks = true,
    grid_lines = 5,
    line_px = 2,
    x_axis = options and options.bucket_seconds and {
      ticks_per_point = options.bucket_seconds * constants.ticks.second,
      labels = 6,
      format = time_ago,
    },
    camera_zoom = camera.zoom,
    ttl = math.max(constants.ticks.ui_refresh * 2, constants.ticks.second),
    viewport_width = VIEWPORT_WIDTH,
    viewport_height = VIEWPORT_HEIGHT,
  })
  render_state.line_ids = line_ids or {}
  render_state.last_rendered_tick = game.tick

  if not ordered_sums then
    return false
  end

  add_camera_widget(
    parent,
    camera,
    surface_data.surface.index,
    widget_width,
    widget_height,
    tooltip
  )

  return true
end

function charts.render_series_camera(player, parent, chart_key, series, tooltip, widget_width, widget_height)
  if type(series) ~= "table" then
    return false
  end
  return charts.render_multi_series_camera(
    player,
    parent,
    chart_key,
    {[SERIES_NAME] = series},
    tooltip,
    widget_width,
    widget_height
  )
end

return charts
