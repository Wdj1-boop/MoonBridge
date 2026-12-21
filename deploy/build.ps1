#Requires -Version 7.2
[CmdletBinding()]
param([switch]$Verify,[switch]$Browser,[string]$OutputDirectory)
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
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
 Invoke-CheckedCommand moon @('build','--target','native','--release','apps/api','apps/worker')
 Invoke-CheckedCommand npm @('--prefix','apps/console','ci','--no-audit','--no-fund')
 Invoke-CheckedCommand npm @('--prefix','apps/console','run','build')
 if ($Verify -or $Browser) {
   if ($env:PGHOST -ne '127.0.0.1') { throw 'Use a dedicated local PostgreSQL test server' }
   $env:PROFILE='release'
   if ($Browser) { $env:UI_TEST='1' }
   Invoke-CheckedCommand node @('apps/console/verify.mjs')
 }
 if ($OutputDirectory) {
   if (Test-Path -LiteralPath $OutputDirectory) {throw 'Use an unused release directory'}
   New-Item -ItemType Directory -Path $OutputDirectory | Out-Null
   Copy-Item -Path _build/native/release/build/apps/api/api.exe,_build/native/release/build/apps/worker/worker.exe -Destination $OutputDirectory
   Copy-Item -LiteralPath 'apps/console/dist','migrations' -Recurse -Destination $OutputDirectory
   $support=Join-Path $OutputDirectory 'deploy'
   New-Item -Type Directory -Path $support|Out-Null
   foreach($name in @('README.md','ACCEPTANCE.md','ERP.md','enroll.sql','backup.ps1','rehearse.ps1','.env.example','nginx.conf.template','Dockerfile','compose.yaml','openapi.yaml','openapi-routes.json','generate-openapi.mjs','audit-archive.mjs')){
     Copy-Item -LiteralPath (Join-Path 'deploy' $name) -Destination $support
   }
   $migrationTools=Join-Path $support 'migration'
   New-Item -ItemType Directory -Path $migrationTools | Out-Null
   Copy-Item -Path 'apps/console/migrations.mjs','apps/console/migrate.mjs' -Destination $migrationTools
   Copy-Item -Path 'apps/console/legacy-import.mjs' -Destination $migrationTools
   Copy-Item -Path 'deploy/migration-tools/package.json','deploy/migration-tools/package-lock.json' -Destination $migrationTools
   $checksums=Get-ChildItem -LiteralPath $OutputDirectory -Recurse -File | Sort-Object FullName | ForEach-Object {
     $relative=[IO.Path]::GetRelativePath($OutputDirectory,$_.FullName).Replace('\','/')
     $hash=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
     "$hash  $relative"
   }
   [IO.File]::WriteAllLines((Join-Path $OutputDirectory 'SHA256SUMS.txt'),$checksums,[Text.UTF8Encoding]::new($false))
   $checksums
 }
} finally {Pop-Location}
