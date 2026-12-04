local metrics = require("trade_mode.core.metrics")
local stats = require("trade_mode.graph.stats")
local util = require("trade_mode.core.util")

local series = {}

local DEFAULT_WINDOW = 60
local DEFAULT_BUCKET_COUNT = 12

local function bucket_index_for_second(second, window_start_second, window_seconds, bucket_count)
  local span = second - window_start_second
  local bucket_index = math.floor((span * bucket_count) / window_seconds) + 1
  if bucket_index > bucket_count then
    bucket_index = bucket_count
  end
  if bucket_index < 1 or bucket_index > bucket_count then
    return nil
  end
  return bucket_index
end

local function bucketed_series(state, window_name, current_second, window_seconds, bucket_count, force_name)
  metrics.normalize(state)
  util.assert_non_negative_integer(current_second, "current_second")
  util.assert_positive_integer(window_seconds, "window_seconds")
  util.assert_positive_integer(bucket_count, "bucket_count")

  local bucket_map = state.windows[window_name]
  local output = {}
  for index = 1, bucket_count do
    output[index] = 0
  end

  local window_start_second = current_second - window_seconds + 1
  for second, bucket in pairs(bucket_map) do
    if second >= window_start_second and second <= current_second then
      local bucket_index = bucket_index_for_second(second, window_start_second, window_seconds, bucket_count)
      if bucket_index then
        if force_name then
          output[bucket_index] = output[bucket_index] + (bucket.by_force[force_name] or 0)
        else
          output[bucket_index] = output[bucket_index] + bucket.total
        end
      end
    end
  end

  return output
end

function series.per_player_income(state, current_second, window_seconds, bucket_count, force_name, player_filter, include_ubi)
  metrics.normalize(state)
  util.assert_non_negative_integer(current_second, "current_second")
  util.assert_positive_integer(window_seconds, "window_seconds")
  util.assert_positive_integer(bucket_count, "bucket_count")

  local traded = state.windows.traded
  local ubi = include_ubi ~= false and state.windows.ubi or {}
  local by_player = {}
  local totals = {}

  local function ensure_player(player_id)
    local player_series = by_player[player_id]
    if player_series then
      return player_series
    end

    player_series = {}
    for index = 1, bucket_count do
      player_series[index] = 0
    end
    by_player[player_id] = player_series
    totals[player_id] = totals[player_id] or 0
    return player_series
  end

  local function include_player(player_id)
    if player_filter and not player_filter(player_id) then
      return false
    end
    return true
  end

  local window_start_second = current_second - window_seconds + 1
  for second, bucket in pairs(traded) do
    if second >= window_start_second and second <= current_second then
      local bucket_index = bucket_index_for_second(second, window_start_second, window_seconds, bucket_count)
      if bucket_index and (player_filter or not force_name or (bucket.by_force[force_name] or 0) > 0) then
        for player_id, amount in pairs(bucket.by_recipient) do
          if amount > 0 and include_player(player_id) then
            local player_series = ensure_player(player_id)
            player_series[bucket_index] = player_series[bucket_index] + amount
            totals[player_id] = totals[player_id] + amount
          end
        end
      end
    end
  end

  for second, bucket in pairs(ubi) do
    if second >= window_start_second and second <= current_second then
      local bucket_index = bucket_index_for_second(second, window_start_second, window_seconds, bucket_count)
      if bucket_index and (not force_name or (bucket.by_force[force_name] or 0) > 0) then
        for player_id, amount in pairs(bucket.by_player) do
          if amount > 0 and include_player(player_id) then
            local player_series = ensure_player(player_id)
            player_series[bucket_index] = player_series[bucket_index] + amount
            totals[player_id] = totals[player_id] + amount
          end
        end
      end
    end
  end

  local rows = {}
  for player_id, values in pairs(by_player) do
    rows[#rows + 1] = {
      player_id = player_id,
      series = values,
      total = totals[player_id] or 0,
    }
  end

  table.sort(rows, function(left, right)
    if left.total == right.total then
      return left.player_id < right.player_id
    end
    return left.total > right.total
  end)

  return rows
end

function series.per_player_trade(state, current_second, window_seconds, bucket_count, force_name, player_filter)
  return series.per_player_income(state, current_second, window_seconds, bucket_count, force_name, player_filter, false)
end

function series.trade(state, current_second, window_seconds, bucket_count, force_name)
  return bucketed_series(state, "traded", current_second, window_seconds or DEFAULT_WINDOW, bucket_count or DEFAULT_BUCKET_COUNT, force_name)
end

function series.ubi(state, current_second, window_seconds, bucket_count, force_name)
  return bucketed_series(state, "ubi", current_second, window_seconds or DEFAULT_WINDOW, bucket_count or DEFAULT_BUCKET_COUNT, force_name)
end

-- Read each window once. Every team uses the same bucket boundaries, including
-- periods when its players were offline or its machines were idle.
function series.team_history(state, current_second, window_seconds, bucket_count, names)
  metrics.normalize(state)
  local first = current_second - window_seconds + 1
  local history = {}
  for _, name in ipairs(names) do history[name] = {} end
  for _, metric in ipairs({"sales", "purchases", "ubi", "sink", "ore"}) do
    for _, team in pairs(history) do
      local values = {}
      for index = 1, bucket_count do values[index] = 0 end
      team[metric] = values
    end
    for second, bucket in pairs(state.windows[metric]) do
      if second >= first and second <= current_second then
        local index = bucket_index_for_second(second, first, window_seconds, bucket_count)
        for name, amount in pairs(bucket.by_force) do
          local team = history[name]
          if team then team[metric][index] = team[metric][index] + amount end
        end
      end
    end
  end
  for _, team in pairs(history) do
    team.income = series.combine(series.combine(team.sales, team.ubi), team.sink)
  end
  return history
end

function series.combine(left, right)
  if type(left) ~= "table" then
    error("left must be a table", 2)
  end
  if type(right) ~= "table" then
    error("right must be a table", 2)
  end
  local count = math.max(#left, #right)
  local combined = {}
  for index = 1, count do
    combined[index] = (left[index] or 0) + (right[index] or 0)
  end
  return combined
end

function series.summary(values)
  if type(values) ~= "table" then
    error("values must be a table", 2)
  end
  if #values == 0 then
    return {
      total = 0,
      average = 0,
      peak = 0,
      minimum = 0,
      median = 0,
      stddev = 0,
      latest = 0,
    }
  end

  local total = stats.sum(values)
  local peak, minimum = stats.maxmin(values)
  return {
    total = total,
    average = stats.mean(values),
    peak = peak,
    minimum = minimum,
    median = stats.median(values),
    stddev = stats.stddev(values),
    latest = values[#values] or 0,
  }
end

return series
