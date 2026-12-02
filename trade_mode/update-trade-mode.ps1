param(
  [string]$ModsDir = (Join-Path $env:APPDATA 'Factorio\mods')
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-InstallHash($file) {
  $stream = [IO.File]::OpenRead($file)
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    return [BitConverter]::ToString($sha.ComputeHash($stream))
  } finally {
    $sha.Dispose()
    $stream.Dispose()
  }
}

function Install-File($source, $destination) {
  if ((Test-Path -LiteralPath $destination -PathType Leaf) -and
      (Get-InstallHash $source) -eq (Get-InstallHash $destination)) {
    return
  }
  $pending = "$destination.$([guid]::NewGuid()).tmp"
  try {
    [IO.File]::Copy($source, $pending)
    if ([IO.File]::Exists($destination)) {
      [IO.File]::Replace($pending, $destination, [NullString]::Value)
    } else {
      [IO.File]::Move($pending, $destination)
    }
  } finally {
    [IO.File]::Delete($pending)
  }
}

$ModsDir = [IO.Path]::GetFullPath($ModsDir)
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
$staging = Join-Path $tempRoot ("trade-mode-update-" + [guid]::NewGuid())
$bundle = $PSScriptRoot

try {
  New-Item -ItemType Directory -Path $staging | Out-Null
  if (!(Test-Path -LiteralPath (Join-Path $bundle 'bundle.json') -PathType Leaf)) {
    Write-Host 'Checking for the latest Trade Mode release...'
    $headers = @{ 'User-Agent' = 'factorio-trade-mode-updater' }
    $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/scottanglr/factorio-trade-mode/releases/latest' -Headers $headers
    $asset = $release.assets | Where-Object { $_.name -match '^trade-mode-bundle_\d+\.\d+\.\d+\.zip$' } | Select-Object -First 1
    if (!$asset) {
      throw 'The latest GitHub release has no installer bundle. Download a bundled release to install offline.'
    }
    $download = Join-Path $staging 'download.zip'
    Invoke-WebRequest -Uri $asset.browser_download_url -Headers $headers -OutFile $download -UseBasicParsing
    $bundle = Join-Path $staging 'bundle'
    Expand-Archive -LiteralPath $download -DestinationPath $bundle
  }

  $manifest = Get-Content -LiteralPath (Join-Path $bundle 'bundle.json') -Raw | ConvertFrom-Json
  $modNames = @('factorio-trade-mode', 'factorio-charts')
  if ($manifest.archives.Count -ne $modNames.Count) {
    throw 'The installer bundle must contain Trade Mode and Charts.'
  }
  foreach ($name in $modNames) {
    $pattern = '^' + [regex]::Escape($name) + '_(\d+\.\d+\.\d+)\.zip$'
    $matchesForMod = @($manifest.archives | Where-Object { $_ -cmatch $pattern })
    if ($matchesForMod.Count -ne 1) {
      throw "The installer bundle must contain one $name ZIP."
    }
    $archiveName = $matchesForMod[0]
    $modFolder = [IO.Path]::GetFileNameWithoutExtension($archiveName)
    $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $bundle $archiveName))
    try {
      $entry = $archive.GetEntry("$modFolder/info.json")
      if (!$entry) {
        throw "Missing mod manifest in $archiveName."
      }
      $reader = [IO.StreamReader]::new($entry.Open())
      try {
        $info = $reader.ReadToEnd() | ConvertFrom-Json
      } finally {
        $reader.Dispose()
      }
      if ($info.name -cne $name -or ($name + '_' + $info.version) -cne $modFolder -or $info.factorio_version -cne $manifest.factorio_version) {
        throw "The mod manifest in $archiveName does not match the bundle."
      }
    } finally {
      $archive.Dispose()
    }
  }

  Write-Host "Installing Trade Mode and Charts for Factorio $($manifest.factorio_version) in $ModsDir"
  New-Item -ItemType Directory -Path $ModsDir -Force | Out-Null
  $modListPath = Join-Path $ModsDir 'mod-list.json'
  $modList = if (Test-Path -LiteralPath $modListPath) {
    Get-Content -LiteralPath $modListPath -Raw | ConvertFrom-Json
  } else {
    [pscustomobject]@{ mods = @([pscustomobject]@{ name = 'base'; enabled = $true }) }
  }
  if ($modList.mods -isnot [array]) {
    throw "Invalid mod list at $modListPath."
  }
  foreach ($name in $modNames) {
    $existing = $modList.mods | Where-Object { $_.name -eq $name } | Select-Object -First 1
    if ($existing) {
      $existing.enabled = $true
    } else {
      $modList.mods += [pscustomobject]@{ name = $name; enabled = $true }
    }
  }
  $newModList = Join-Path $staging 'mod-list.json'
  [IO.File]::WriteAllText($newModList, (($modList | ConvertTo-Json -Depth 20) + [Environment]::NewLine))

  foreach ($name in @($manifest.archives) + @('update-trade-mode.bat', 'update-trade-mode.ps1')) {
    Install-File (Join-Path $bundle $name) (Join-Path $ModsDir $name)
  }
  Install-File $newModList $modListPath
  Write-Host "Installation complete. For future updates, run update-trade-mode.bat in $ModsDir."
} finally {
  $resolvedStaging = [IO.Path]::GetFullPath($staging)
  if ((Split-Path -Parent $resolvedStaging) -eq $tempRoot -and (Test-Path -LiteralPath $resolvedStaging)) {
    Remove-Item -LiteralPath $resolvedStaging -Recurse -Force
  }
}
