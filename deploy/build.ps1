#Requires -Version 7.2
[CmdletBinding()]
param([switch]$Verify,[switch]$Browser,[string]$OutputDirectory)
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$releasePath=''
$staging=''
$completed=$false
if ($OutputDirectory) {
  $releasePath=if ([IO.Path]::IsPathRooted($OutputDirectory)) {[IO.Path]::GetFullPath($OutputDirectory)} else {[IO.Path]::GetFullPath((Join-Path $root $OutputDirectory))}
  if (Test-Path -LiteralPath $releasePath) {throw 'Use an unused release directory'}
  $staging=$releasePath+'.staging-'+[guid]::NewGuid().ToString('N')
}
$local=Join-Path $env:LOCALAPPDATA 'MoonBridge-dev'
if (!$env:MOON_HOME -and (Test-Path "$local/moon/bin/moon.exe")) { $env:MOON_HOME="$local/moon" }
if ($env:MOON_HOME) { $env:PATH="$env:MOON_HOME/bin;$env:PATH" }
function Invoke-CheckedCommand {
  param([string]$Command,[string[]]$Arguments)
  & $Command @Arguments
  if ($LASTEXITCODE -ne 0) {throw "$Command failed ($LASTEXITCODE)"}
}
Push-Location $root
try {
  Invoke-CheckedCommand moon @('version','--all')
  Invoke-CheckedCommand moon @('check','--target','native','--deny-warn')
  Invoke-CheckedCommand moon @('test','--target','wasm','kernel')
  Invoke-CheckedCommand moon @('test','--target','native','kernel','backend')
  Invoke-CheckedCommand moon @('test','--target','native','apps/audit-verify')
  Invoke-CheckedCommand moon @('test','--target','native','apps/backup-drill')
  Invoke-CheckedCommand moon @('test','--target','native','catalog','apps/definition-migrate')
  Invoke-CheckedCommand moon @('test','--target','native','connector','apps/connector-sdk')
  Invoke-CheckedCommand moon @('build','--target','native','--release','apps/api','apps/worker','apps/audit-verify','apps/definition-migrate','apps/backup-drill','apps/connector-sdk')
  Invoke-CheckedCommand npm @('--prefix','apps/console','ci','--no-audit','--no-fund')
  Invoke-CheckedCommand npm @('--prefix','apps/console','run','build')
  if ($Verify -or $Browser) {
    if ($env:PGHOST -ne '127.0.0.1') { throw 'Use a dedicated local PostgreSQL test server' }
    $env:PROFILE='release'
    if ($Browser) { $env:UI_TEST='1' }
    Invoke-CheckedCommand node @('apps/console/verify.mjs')
  }
  if ($OutputDirectory) {
    $releaseParent=Split-Path -Parent $releasePath
    if (-not (Test-Path -LiteralPath $releaseParent)) { New-Item -ItemType Directory -Path $releaseParent -Force | Out-Null }
    New-Item -ItemType Directory -Path $staging | Out-Null
    Copy-Item -Path _build/native/release/build/apps/api/api.exe,_build/native/release/build/apps/worker/worker.exe,_build/native/release/build/apps/audit-verify/audit-verify.exe,_build/native/release/build/apps/definition-migrate/definition-migrate.exe,_build/native/release/build/apps/backup-drill/backup-drill.exe,_build/native/release/build/apps/connector-sdk/connector-sdk.exe -Destination $staging
    Copy-Item -LiteralPath 'apps/console/dist','migrations' -Recurse -Destination $staging
    $support=Join-Path $staging 'deploy'
    New-Item -Type Directory -Path $support|Out-Null
    foreach($name in @('README.md','ERP.md','enroll.sql','backup.ps1','rehearse.ps1','.env.example','nginx.conf.template','Dockerfile','compose.yaml','openapi.yaml','openapi-routes.json','generate-openapi.mjs','route-coverage.mjs','audit-archive.mjs')){
      Copy-Item -LiteralPath (Join-Path 'deploy' $name) -Destination $support
    }
    Copy-Item -LiteralPath 'docs/design/06-release-checks.md' -Destination (Join-Path $support 'RELEASE-CHECKS.md')
    $migrationTools=Join-Path $support 'migration'
    New-Item -ItemType Directory -Path $migrationTools | Out-Null
    Copy-Item -Path 'apps/console/migrations.mjs','apps/console/migrate.mjs' -Destination $migrationTools
    Copy-Item -Path 'apps/console/legacy-import.mjs' -Destination $migrationTools
    Copy-Item -Path 'deploy/migration-tools/package.json','deploy/migration-tools/package-lock.json' -Destination $migrationTools
    $checksums=Get-ChildItem -LiteralPath $staging -Recurse -File | Sort-Object FullName | ForEach-Object {
      $relative=[IO.Path]::GetRelativePath($staging,$_.FullName).Replace('\','/')
      $hash=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
      "$hash  $relative"
    }
    [IO.File]::WriteAllLines((Join-Path $staging 'SHA256SUMS.txt'),$checksums,[Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $staging -Destination $releasePath
    $completed=$true
    $checksums
  } else {
    $completed=$true
  }
} finally {
  if ($staging -and !$completed -and $staging.StartsWith($releasePath+'.staging-') -and (Test-Path -LiteralPath $staging)) {
    Remove-Item -LiteralPath $staging -Recurse -Force
  }
  Pop-Location
}