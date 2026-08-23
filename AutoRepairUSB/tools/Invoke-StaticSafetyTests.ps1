#Requires -Version 5.1
<#
.SYNOPSIS
  修復スクリプトの静的安全テスト（実ディスクは変更しない）
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$script = Join-Path $root 'media\AutoRepair\Repair-SystemPartition.ps1'
$startnet = Join-Path $root 'media\AutoRepair\pe\startnet.cmd'
$run = Join-Path $root 'media\AutoRepair\RunRepair.cmd'

$failures = @()

function Ok($m) { Write-Host "[OK] $m" -ForegroundColor Green }
function Bad($m) { Write-Host "[NG] $m" -ForegroundColor Red; $script:failures += $m }

if (-not (Test-Path $script)) { Bad "missing $script" } else { Ok 'Repair-SystemPartition.ps1 exists' }
if (-not (Test-Path $startnet)) { Bad "missing $startnet" } else { Ok 'startnet.cmd exists' }
if (-not (Test-Path $run)) { Bad "missing $run" } else { Ok 'RunRepair.cmd exists' }

# Parse checks
$txt = Get-Content -LiteralPath $script -Raw

$requiredSnippets = @(
    'c12a7328-f81f-11d2-ba4b-00a0c9ee2413',
    'Test-IsRepairMediaVolume',
    'Refusing to format repair media',
    'Refusing to format Windows install',
    'Multiple ESP partitions matched',
    'Multiple Windows installations found',
    'Get-RepairMediaDiskNumbers',
    'also hosts repair media',
    'bcdboot',
    'format.com',
    'Escape'
)

foreach ($s in $requiredSnippets) {
    if ($txt -notmatch [regex]::Escape($s)) { Bad "missing snippet: $s" } else { Ok "contains: $s" }
}

# Dangerous patterns that should NOT format C: blindly
if ($txt -match 'format\s+C:') { Bad 'script contains format C:' } else { Ok 'no format C:' }
if ($txt -match 'format\.com[^\r\n]*C:') { Bad 'format.com targets C:' } else { Ok 'format.com not hardcoding C:' }

# Syntax check
$errs = $null
$tokens = $null
[System.Management.Automation.Language.Parser]::ParseFile($script, [ref]$tokens, [ref]$errs) | Out-Null
if ($errs -and $errs.Count -gt 0) {
    foreach ($e in $errs) { Bad ("parse error: {0}" -f $e.Message) }
} else {
    Ok 'PowerShell parse OK'
}

# startnet must search AutoRepair
$st = Get-Content $startnet -Raw
if ($st -notmatch 'AutoRepair\\RunRepair\.cmd') { Bad 'startnet missing RunRepair search' } else { Ok 'startnet searches RunRepair' }
if ($st -notmatch 'wpeinit') { Bad 'startnet missing wpeinit' } else { Ok 'startnet calls wpeinit' }

$inject = Join-Path $root 'tools\Inject-BootWim.ps1'
$inj = Get-Content $inject -Raw
if ($inj -notmatch 'cmd\.exe,\s*/k') { Bad 'Inject-BootWim must launch startnet via cmd.exe /k' } else { Ok 'winpeshl uses cmd.exe /k startnet' }

if ($failures.Count -gt 0) {
    Write-Host "`nFAILED:" -ForegroundColor Red
    $failures | ForEach-Object { Write-Host " - $_" }
    exit 1
}

Write-Host "`nAll static safety checks passed." -ForegroundColor Green
exit 0
