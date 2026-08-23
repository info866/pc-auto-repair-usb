#Requires -Version 5.1
<#
.SYNOPSIS
  D: (or current USB) 上の boot.wim に AutoRepair 自動起動を注入する (USB同梱版)
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [ValidatePattern('^[A-Za-z]$')]
    [string]$UsbDriveLetter
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).
    IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw '管理者として実行してください。' }

# This script lives in <USB>\AutoRepair\
$autoRoot = $PSScriptRoot
if (-not $UsbDriveLetter) {
    $UsbDriveLetter = $autoRoot.Substring(0, 1)
}
$usbRoot = '{0}:\' -f $UsbDriveLetter.ToUpperInvariant()
$wim = Join-Path $usbRoot 'sources\boot.wim'
$startnet = Join-Path $autoRoot 'pe\startnet.cmd'
$inject = Join-Path $autoRoot 'tools\Inject-BootWim.ps1'

if (-not (Test-Path -LiteralPath $wim)) { throw "boot.wim not found: $wim" }
if (-not (Test-Path -LiteralPath $startnet)) { throw "startnet not found: $startnet" }
if (-not (Test-Path -LiteralPath $inject)) { throw "Inject-BootWim.ps1 not found: $inject" }
if (-not (Test-Path -LiteralPath (Join-Path $autoRoot 'RunRepair.cmd'))) {
    throw "RunRepair.cmd missing in $autoRoot"
}

$disk = Get-Disk -Number (Get-Partition -DriveLetter $UsbDriveLetter).DiskNumber
if ($disk.BusType -ne 'USB') { throw "Not a USB disk (BusType=$($disk.BusType))" }

Write-Host "Injecting into $wim ..."
& $inject -WimPath $wim -StartnetPath $startnet -BackupDir (Join-Path $env:TEMP 'AutoRepairUSB-backup')
Write-Host 'DONE. This USB will auto-run AutoRepair after boot.' -ForegroundColor Green
