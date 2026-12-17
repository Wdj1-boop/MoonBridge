[CmdletBinding()]
param([switch]$WithTests)
$script = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'start.ps1'
& $script -Mode web -WithTests:$WithTests
