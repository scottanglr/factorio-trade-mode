param(
  [string]$GameRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) "factorio-game"),
  [int]$UntilTick = 1200
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$buildScript = Join-Path $PSScriptRoot "build-mod.ps1"
$factorioExe = Join-Path $GameRoot "bin\x64\factorio.exe"
$modsRoot = Join-Path $GameRoot "mods"
$savesRoot = Join-Path $GameRoot "saves"
$configDir = Join-Path $GameRoot "config"
$configPath = Join-Path $configDir "config.ini"
$scenarioName = "factorio-trade-mode/trade-tests"
$reportPrefix = "TRADE_MODE_TEST_REPORT "
$testResultsRoot = Join-Path $repoRoot "test-results"
$reportOutputPath = Join-Path $testResultsRoot "factorio-report.json"
$coverageOutputPath = Join-Path $testResultsRoot "factorio-coverage.json"

if (-not (Test-Path -LiteralPath $factorioExe)) {
  throw "Factorio executable not found: $factorioExe"
}

if (-not (Test-Path -LiteralPath $configPath)) {
  New-Item -ItemType Directory -Force -Path $configDir | Out-Null
  Set-Content -LiteralPath $configPath -Encoding UTF8 -Value @"
[path]
read-data=__PATH__executable__/../../data
write-data=__PATH__executable__/../..
"@
}

New-Item -ItemType Directory -Force -Path $modsRoot | Out-Null
New-Item -ItemType Directory -Force -Path $savesRoot | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $GameRoot "scenarios") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $GameRoot "archive") | Out-Null
New-Item -ItemType Directory -Force -Path $testResultsRoot | Out-Null

function Get-SavePaths {
  if (-not (Test-Path -LiteralPath $savesRoot)) {
    return @()
  }

  return @(Get-ChildItem -LiteralPath $savesRoot -Recurse -Filter *.zip -File | Select-Object -ExpandProperty FullName)
}

function Invoke-FactorioCapture {
  param(
    [string[]]$Arguments,
    [string]$Description
  )

  $output = & $factorioExe @Arguments 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) {
    throw "$Description failed with exit code $LASTEXITCODE.`n$output"
  }
  return $output
}

function Get-LatestGeneratedSave {
  param(
    [datetime]$StartTime,
    [string[]]$ExistingPaths
  )

  $existingLookup = @{}
  foreach ($path in $ExistingPaths) {
    $existingLookup[$path] = $true
  }

  $candidates = Get-ChildItem -LiteralPath $savesRoot -Recurse -Filter *.zip -File | Where-Object {
    $_.LastWriteTime -ge $StartTime -or -not $existingLookup.ContainsKey($_.FullName)
  } | Sort-Object LastWriteTime -Descending

  return $candidates | Select-Object -First 1
}

function Parse-ReportFromOutput {
  param(
    [string]$Output
  )

  $lines = $Output -split "`r?`n"
  $reportLine = $lines | Where-Object { $_ -like "*$reportPrefix*" } | Select-Object -Last 1
  if (-not $reportLine) {
    throw "Factorio output did not contain a structured test report line.`n$Output"
  }

  $markerIndex = $reportLine.IndexOf($reportPrefix)
  if ($markerIndex -lt 0) {
    throw "Structured report marker was not found in the selected report line."
  }

  $jsonText = $reportLine.Substring($markerIndex + $reportPrefix.Length).Trim()
  if (-not $jsonText) {
    throw "Structured report line did not contain JSON payload."
  }

  return $jsonText | ConvertFrom-Json
}

function Get-RepoRelativePath {
  param(
    [string]$BasePath,
    [string]$FullPath
  )

  $relative = $FullPath.Substring($BasePath.Length).TrimStart('\', '/')
  return ($relative -replace '\\', '/')
}

function Get-InstrumentableLineNumbers {
  param(
    [string]$Path
  )

  $lineNumbers = @()
  $lines = @(Get-Content -LiteralPath $Path)
  for ($index = 0; $index -lt $lines.Count; $index++) {
    $trimmed = $lines[$index].Trim()
    if ($trimmed -eq "" -or $trimmed.StartsWith("--")) {
      continue
    }
    $lineNumbers += ($index + 1)
  }

  return $lineNumbers
}

function New-CoverageArtifact {
  param(
    $Coverage,
    [string]$RepoRoot
  )

  $artifact = [ordered]@{
    generated_at = (Get-Date).ToString("o")
    metric = "non_empty_non_comment_line_coverage"
    runtime_files = @()
    summary = [ordered]@{
      available = $false
      coverage_started = $false
      runtime_file_count = 0
      executed_file_count = 0
      instrumentable_line_count = 0
      covered_line_count = 0
      coverage_percent = 0
      uncovered_files = @()
    }
  }

  if (-not $Coverage) {
    return $artifact
  }

  $artifact.raw_summary = $Coverage.summary
  $artifact.summary.available = [bool]$Coverage.available
  $artifact.summary.coverage_started = [bool]($Coverage.start -and $Coverage.start.ok)
  $artifact.start = $Coverage.start

  $runtimeFiles = @()
  $controlPath = Join-Path $RepoRoot "control.lua"
  if (Test-Path -LiteralPath $controlPath) {
    $runtimeFiles += Get-Item -LiteralPath $controlPath
  }
  $tradeModeRoot = Join-Path $RepoRoot "trade_mode"
  if (Test-Path -LiteralPath $tradeModeRoot) {
    $runtimeFiles += Get-ChildItem -LiteralPath $tradeModeRoot -Recurse -Filter *.lua -File
  }

  $coverageFiles = @{}
  if ($Coverage.files) {
    foreach ($property in $Coverage.files.PSObject.Properties) {
      $coverageFiles[$property.Name] = $property.Value
    }
  }

  $instrumentableLineCount = 0
  $coveredLineCount = 0
  $executedFileCount = 0
  $uncoveredFiles = @()

  foreach ($file in ($runtimeFiles | Sort-Object FullName)) {
    $relativePath = Get-RepoRelativePath -BasePath $RepoRoot -FullPath $file.FullName
    $instrumentableLines = @(Get-InstrumentableLineNumbers -Path $file.FullName)
    $instrumentableLookup = @{}
    foreach ($lineNumber in $instrumentableLines) {
      $instrumentableLookup[[int]$lineNumber] = $true
    }

    $executedLines = @()
    if ($coverageFiles.ContainsKey($relativePath)) {
      $executedLines = @($coverageFiles[$relativePath].executed_lines)
    }

    $coveredLines = @()
    $coveredLookup = @{}
    foreach ($lineNumber in $executedLines) {
      $lineNumber = [int]$lineNumber
      if ($instrumentableLookup.ContainsKey($lineNumber) -and -not $coveredLookup.ContainsKey($lineNumber)) {
        $coveredLookup[$lineNumber] = $true
        $coveredLines += $lineNumber
      }
    }
    $coveredLines = @($coveredLines | Sort-Object)

    $uncoveredLines = @()
    foreach ($lineNumber in $instrumentableLines) {
      if (-not $coveredLookup.ContainsKey([int]$lineNumber)) {
        $uncoveredLines += [int]$lineNumber
      }
    }

    if ($coveredLines.Count -gt 0) {
      $executedFileCount += 1
    }
    if ($uncoveredLines.Count -gt 0) {
      $uncoveredFiles += $relativePath
    }

    $instrumentableLineCount += $instrumentableLines.Count
    $coveredLineCount += $coveredLines.Count

    $artifact.runtime_files += [ordered]@{
      path = $relativePath
      instrumentable_line_count = $instrumentableLines.Count
      covered_line_count = $coveredLines.Count
      coverage_percent = if ($instrumentableLines.Count -gt 0) {
        [math]::Round(($coveredLines.Count / $instrumentableLines.Count) * 100, 2)
      } else {
        100
      }
      covered_lines = $coveredLines
      uncovered_lines = $uncoveredLines
      total_hit_count = if ($coverageFiles.ContainsKey($relativePath)) {
        [int]$coverageFiles[$relativePath].total_hit_count
      } else {
        0
      }
    }
  }

  $artifact.summary.runtime_file_count = $runtimeFiles.Count
  $artifact.summary.executed_file_count = $executedFileCount
  $artifact.summary.instrumentable_line_count = $instrumentableLineCount
  $artifact.summary.covered_line_count = $coveredLineCount
  $artifact.summary.coverage_percent = if ($instrumentableLineCount -gt 0) {
    [math]::Round(($coveredLineCount / $instrumentableLineCount) * 100, 2)
  } else {
    100
  }
  $artifact.summary.uncovered_files = @($uncoveredFiles)

  return $artifact
}

$env:FACTORIO_ENABLE_COVERAGE = "1"
try {
  & $buildScript -GameRoot $GameRoot | Out-Host
}
finally {
  Remove-Item Env:FACTORIO_ENABLE_COVERAGE -ErrorAction SilentlyContinue
}

$existingSaves = Get-SavePaths
$scenarioConversionStart = Get-Date
Invoke-FactorioCapture -Description "scenario conversion" -Arguments @(
  "--mod-directory",
  $modsRoot,
  "--scenario2map",
  $scenarioName,
  "--disable-audio"
) | Out-Host

$generatedSave = Get-LatestGeneratedSave -StartTime $scenarioConversionStart -ExistingPaths $existingSaves
if (-not $generatedSave) {
  throw "Scenario conversion did not produce a save in $savesRoot."
}

$runOutput = Invoke-FactorioCapture -Description "bounded save run" -Arguments @(
  "--mod-directory",
  $modsRoot,
  "--load-game",
  $generatedSave.FullName,
  "--until-tick",
  $UntilTick.ToString(),
  "--disable-audio"
)
$runOutput | Out-Host

$report = Parse-ReportFromOutput -Output $runOutput
$report | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $reportOutputPath -Encoding UTF8
$coverageArtifact = New-CoverageArtifact -Coverage $report.coverage -RepoRoot $repoRoot
$coverageArtifact | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $coverageOutputPath -Encoding UTF8
$passed = [int]$report.summary.passed
$failed = [int]$report.summary.failed

Write-Output ("Scenario report: passed={0} failed={1} skipped={2}" -f $passed, $failed, $report.summary.skipped)
if ($coverageArtifact.summary.coverage_started) {
  Write-Output ("Coverage summary: files={0}/{1} lines={2}/{3} ({4}%)" -f `
    $coverageArtifact.summary.executed_file_count, `
    $coverageArtifact.summary.runtime_file_count, `
    $coverageArtifact.summary.covered_line_count, `
    $coverageArtifact.summary.instrumentable_line_count, `
    $coverageArtifact.summary.coverage_percent)
  Write-Output ("Coverage artifact: {0}" -f $coverageOutputPath)
}
if ($failed -gt 0) {
  $report.scenarios | Where-Object { -not $_.ok } | ForEach-Object {
    Write-Output ("FAILED {0}: {1}" -f $_.name, ($_.details | ConvertTo-Json -Depth 6 -Compress))
  }
  throw "Factorio scenario suite reported failures."
}
