param([Parameter(Mandatory)][string]$Destination)
$ErrorActionPreference='Stop'
if (!$env:PGDATABASE -or (Test-Path -LiteralPath $Destination)) {throw 'Set PGDATABASE and provide a new backup filename'}
pg_dump --format=custom --no-owner --file=$Destination --dbname=$env:PGDATABASE
if ($LASTEXITCODE) {throw 'pg_dump failed'}
pg_restore --list $Destination | Out-Null
if ($LASTEXITCODE) {throw 'Archive index is not readable'}
Get-FileHash -Algorithm SHA256 -LiteralPath $Destination
