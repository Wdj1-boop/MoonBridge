[CmdletBinding()]
param(
  [ValidateSet('native', 'web', 'legacy', 'core')]
  [string]$Mode = 'native',
  [ValidateSet('js', 'wasm', 'wasm-gc')]
  [string]$Target = 'js',
  [switch]$WithTests
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location -LiteralPath $root

if ($Mode -in @('native', 'web')) {
  if ($env:PORT -and [int]$env:PORT -ne 3210) { throw 'The Native local demo uses fixed port 3210.' }
  $env:PORT = '3210'
  $node = Get-Command node -ErrorAction Stop
  $options = @('apps/console/local.mjs')
  if ($WithTests) { $options += '--test' }
  & $node.Source @options
  exit $LASTEXITCODE
}

if ($Mode -eq 'legacy') {
  $node = Get-Command node -ErrorAction SilentlyContinue
  if (-not $node) { throw 'Node.js 22.13+ is required. Install Node.js 24 and retry.' }
  $nodeVersion = [version](& $node.Source --version).TrimStart('v')
  if ($nodeVersion -lt [version]'22.13.0') { throw "Node.js 22.13+ is required; found $nodeVersion" }
  $port = if ($env:PORT) { [int]$env:PORT } else { 3210 }
  Write-Host "Node.js: $(& $node.Source --version)"
  Write-Host "`n[1/3] Checking full-stack application..."
  & $node.Source --check apps/web/server.mjs
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  & $node.Source --check apps/web/public/app.js
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  if ($WithTests) {
    Write-Host "`n[2/3] Running API and permission tests..."
    & $node.Source --test --test-concurrency=1 apps/web/tests/*.test.mjs
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  } else {
    Write-Host "`n[2/3] Tests skipped (use -WithTests to include them)."
  }
  try {
    $health = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/health" -TimeoutSec 2
    if ($health.data.service -eq 'MoonBridge Control') {
      Write-Host "`nMoonBridge Control is already running: http://127.0.0.1:$port"
      exit 0
    }
  } catch { }
  Write-Host "`n[3/3] Starting MoonBridge Control..."
  Write-Host "Open http://127.0.0.1:$port after the ready message. Press Ctrl+C to stop."
  & $node.Source apps/web/server.mjs
  exit $LASTEXITCODE
}

$candidates = @()
if ($env:MOON) { $candidates += $env:MOON }
$pathMoon = Get-Command moon -ErrorAction SilentlyContinue
if ($pathMoon) { $candidates += $pathMoon.Source }
$candidates += @((Join-Path $env:USERPROFILE '.moon\bin\moon.exe'), 'F:\MoonBit365\Resources\seekmoon\toolchains\moonbit\windows-x64\bin\moon.exe')
$moon = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -First 1
if (-not $moon) { throw 'MoonBit compiler not found. Set $env:MOON to the full path of moon.exe.' }
$env:PATH = "$(Split-Path -Parent $moon);$env:PATH"
& $moon check --deny-warn
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
if ($WithTests) { & $moon test --target $Target; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE } }
& $moon run apps/core-demo --target $Target
exit $LASTEXITCODE
