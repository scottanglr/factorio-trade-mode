local coverage = {}

_G.__factorio_trade_mode_coverage_state = _G.__factorio_trade_mode_coverage_state or {
  available = true,
  hits_by_file = {},
}
local state = _G.__factorio_trade_mode_coverage_state

local function record_line(file_path, line_number)
  if not file_path or type(line_number) ~= "number" then
    return
  end

  local file_hits = state.hits_by_file[file_path]
  if not file_hits then
    file_hits = {}
    state.hits_by_file[file_path] = file_hits
  end
  file_hits[line_number] = (file_hits[line_number] or 0) + 1
end

function coverage.hit(file_path, line_number)
  record_line(file_path, line_number)
end

function coverage.start()
  return {
    ok = true,
    collector = "build_instrumentation",
  }
end

function coverage.finish(start_result)
  local files = {}
  local executed_file_count = 0
  local unique_executed_line_count = 0
  local total_hit_count = 0

  local file_paths = {}
  for file_path in pairs(state.hits_by_file) do
    file_paths[#file_paths + 1] = file_path
  end
  table.sort(file_paths)

  for _, file_path in ipairs(file_paths) do
    local line_hits = state.hits_by_file[file_path]
    local executed_lines = {}
    local file_total_hits = 0
    for line_number, hit_count in pairs(line_hits) do
      executed_lines[#executed_lines + 1] = line_number
      file_total_hits = file_total_hits + hit_count
      total_hit_count = total_hit_count + hit_count
    end
    table.sort(executed_lines)

    files[file_path] = {
      executed_lines = executed_lines,
      unique_executed_line_count = #executed_lines,
      total_hit_count = file_total_hits,
    }
    executed_file_count = executed_file_count + 1
    unique_executed_line_count = unique_executed_line_count + #executed_lines
  end

  return {
    available = state.available,
    start = start_result or {
      ok = true,
      collector = "build_instrumentation",
    },
    files = files,
    summary = {
      executed_file_count = executed_file_count,
      unique_executed_line_count = unique_executed_line_count,
      total_hit_count = total_hit_count,
    },
  }
end

return coverage
