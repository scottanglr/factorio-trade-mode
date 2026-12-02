param(
  [string]$GameRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) "factorio-game")
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$env:FACTORIO_GAME_ROOT = $GameRoot

Push-Location $repoRoot
try {
  & node (Join-Path $PSScriptRoot "build-mod.mjs")
  if ($LASTEXITCODE -ne 0) {
    throw "build-mod.mjs failed with exit code $LASTEXITCODE."
  }
}
finally {
  Pop-Location
}
