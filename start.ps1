[CmdletBinding()]
param(
  [ValidateSet('app', 'core')]
  [string]$Mode = 'app',
  [ValidateSet('js', 'wasm', 'wasm-gc')]
  [string]$Target = 'js',
  [switch]$WithTests
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location -LiteralPath $root

if ($Mode -eq 'app') {
  if ($env:PORT -and [int]$env:PORT -ne 3210) { throw 'The MoonBridge local demo uses fixed port 3210.' }
  $env:PORT = '3210'
  $node = Get-Command node -ErrorAction Stop
  $options = @('apps/console/local.mjs')
  if ($WithTests) { $options += '--test' }
  & $node.Source @options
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
