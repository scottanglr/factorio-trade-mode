param(
  [string]$SourceRoot = (Split-Path -Parent $PSScriptRoot),
  [string]$OutputDir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'dist'),
  [ValidateRange(0, 2147483647)]
  [int]$PatchOffset = 0
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

function New-PackageZip($source, $archivePath, $prefix = '') {
  $archive = [IO.Compression.ZipFile]::Open($archivePath, 'Create')
  try {
    foreach ($file in (Get-ChildItem -LiteralPath $source -Recurse -File)) {
      $relativePath = $file.FullName.Substring($source.Length + 1).Replace('\', '/')
      [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, ($prefix + $relativePath)) | Out-Null
    }
  } finally {
    $archive.Dispose()
  }
}

$toolRoot = Split-Path -Parent $PSScriptRoot
$info = Get-Content -LiteralPath (Join-Path $SourceRoot 'info.json') -Raw | ConvertFrom-Json
if ($info.name -ne 'factorio-trade-mode' -or $info.version -notmatch '^(\d+)\.(\d+)\.(\d+)$') {
  throw 'The Trade Mode manifest must have the expected name and a numeric version.'
}
$sourceVersion = $info.version
$patch = [long]$Matches[3] + $PatchOffset
if ([long]$Matches[1] -gt 65535 -or [long]$Matches[2] -gt 65535 -or $patch -gt 65535) {
  throw 'Each part of a Factorio mod version must be at most 65535.'
}
$info.version = '{0}.{1}.{2}' -f $Matches[1], $Matches[2], $patch

$chartsArchives = @{
  '2.0' = 'factorio-charts_1.1.0.zip'
  '2.1' = 'factorio-charts_1.3.0.zip'
}
$chartsZipName = $chartsArchives[$info.factorio_version]
if (!$chartsZipName) {
  throw "No Factorio Charts archive is configured for Factorio $($info.factorio_version)."
}
$vendorRoot = Join-Path $SourceRoot 'vendor'
if (!(Test-Path -LiteralPath $vendorRoot -PathType Container)) {
  # Earlier commits in the same push can use the vendored dependencies from the tip.
  $vendorRoot = Join-Path $toolRoot 'vendor'
}
$chartsZip = Join-Path $vendorRoot $chartsZipName

$packageName = "$($info.name)_$($info.version)"
$bundleZipName = "trade-mode-bundle_$($info.version).zip"
$staging = Join-Path ([IO.Path]::GetTempPath()) ("trade-mode-dist-" + [guid]::NewGuid())
$mod = Join-Path $staging $packageName
$bundle = Join-Path $staging 'bundle'

try {
  New-Item -ItemType Directory -Path $mod, $bundle -Force | Out-Null
  foreach ($name in @('control.lua', 'data.lua', 'settings.lua', 'changelog.txt', 'locale', 'prototypes', 'trade_mode')) {
    Copy-Item -LiteralPath (Join-Path $SourceRoot $name) -Destination $mod -Recurse
  }
  $dataUpdates = Join-Path $SourceRoot 'data-updates.lua'
  if (Test-Path -LiteralPath $dataUpdates -PathType Leaf) {
    Copy-Item -LiteralPath $dataUpdates -Destination $mod
  }
  [IO.File]::WriteAllText((Join-Path $mod 'info.json'), (($info | ConvertTo-Json -Depth 10) + "`n"))
  if ($PatchOffset -gt 0) {
    $changelogPath = Join-Path $mod 'changelog.txt'
    $changelog = Get-Content -LiteralPath $changelogPath -Raw
    $entry = [regex]::Match($changelog, '(?m)^Version: ([^\r\n]+)').Groups[1]
    if ($entry.Value -ne $sourceVersion) {
      throw 'The first changelog entry must match info.json.'
    }
    $changelog = $changelog.Remove($entry.Index, $entry.Length).Insert($entry.Index, $info.version)
    [IO.File]::WriteAllText($changelogPath, $changelog)
  }

  Copy-Item -LiteralPath (Join-Path $toolRoot 'installer/update-trade-mode.bat') -Destination $bundle
  $updater = Join-Path $toolRoot 'trade_mode/update-trade-mode.ps1'
  Copy-Item -LiteralPath $updater -Destination $bundle
  Copy-Item -LiteralPath $updater -Destination (Join-Path $mod 'trade_mode')
  Copy-Item -LiteralPath (Join-Path $toolRoot 'auto-update.bat') -Destination $mod
  Copy-Item -LiteralPath (Join-Path $toolRoot 'trade_mode/auto-update.bat') -Destination (Join-Path $mod 'trade_mode')

  New-PackageZip $mod (Join-Path $bundle "$packageName.zip") "$packageName/"
  Copy-Item -LiteralPath $chartsZip -Destination $bundle
  $manifest = @{
    factorio_version = $info.factorio_version
    archives = @("$packageName.zip", $chartsZipName)
  }
  [IO.File]::WriteAllText((Join-Path $bundle 'bundle.json'), (($manifest | ConvertTo-Json) + "`n"))
  $bundleZip = Join-Path $staging $bundleZipName
  New-PackageZip $bundle $bundleZip

  New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
  Copy-Item -LiteralPath @($bundleZip, (Join-Path $bundle "$packageName.zip"), $chartsZip) -Destination $OutputDir -Force
  Write-Host "Built $bundleZipName in $OutputDir"
}
finally {
  $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
  $resolvedStaging = [IO.Path]::GetFullPath($staging)
  if ((Split-Path -Parent $resolvedStaging) -eq $tempRoot -and (Test-Path -LiteralPath $resolvedStaging)) {
    Remove-Item -LiteralPath $resolvedStaging -Recurse -Force
  }
}
