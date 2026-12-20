#Requires -Version 7.2
# Only creates and drops isolated test databases on a dedicated local test cluster.
$ErrorActionPreference='Stop'
if ($env:PGHOST -ne '127.0.0.1') {throw 'Use a dedicated loopback verification cluster'}
$old=$env:PGDATABASE
$suffix=[guid]::NewGuid().ToString('N')
$source="mb_rehearse_$suffix"
$restored="mb_restore_$suffix"
$file=Join-Path ([IO.Path]::GetTempPath()) "$source.dump"
$created=@()
function Invoke-DatabaseCheck {
 param([string[]]$Arguments)
 & psql -X -q -v ON_ERROR_STOP=1 @Arguments
 if($LASTEXITCODE){throw "psql failed $LASTEXITCODE"}
}
try {
 $env:PGDATABASE='postgres'
 foreach($id in @($source,$restored)) {
  Invoke-DatabaseCheck @('-c',"CREATE DATABASE $id")
  $created+=$id
 }
 $env:PGDATABASE=$source
 foreach($iteration in 1..2){
  Get-ChildItem -Path "$PSScriptRoot/../migrations/*.sql"|Sort-Object Name|ForEach-Object {Invoke-DatabaseCheck @('-f',$_.FullName)}
 }
 Invoke-DatabaseCheck @('-v','subject=backup-review','-v','department=demo','-v','profile=reviewer','-v','days=1','-f',"$PSScriptRoot/enroll.sql")
 Invoke-DatabaseCheck @('-c',"UPDATE bridge.settings SET writes=true")
 & "$PSScriptRoot/backup.ps1" -Destination $file
 $env:PGDATABASE=$restored
 $clock=[Diagnostics.Stopwatch]::StartNew()
 pg_restore --exit-on-error --single-transaction --no-owner --dbname=$restored $file
 if($LASTEXITCODE){throw 'pg_restore failed'}
 Invoke-DatabaseCheck @('-c',"UPDATE bridge.settings SET writes=false,revision=revision+1")
 $counts=Invoke-DatabaseCheck @('-At','-c',"SELECT (SELECT count(*) FROM bridge.bindings),(SELECT count(*) FROM bridge.events),(SELECT count(*) FROM bridge.definitions),writes FROM bridge.settings")
 if ($counts -ne '1|1|3|f') {throw 'Restored data mismatch'}
 Write-Output "Restore verified in $($clock.ElapsedMilliseconds) ms. Writes disabled."
} finally {
 $env:PGDATABASE='postgres'
 foreach ($id in $created){Invoke-DatabaseCheck @('-c',"DROP DATABASE $id")}
 $env:PGDATABASE=$old
 if(Test-Path -LiteralPath $file){Remove-Item -LiteralPath $file}
}
