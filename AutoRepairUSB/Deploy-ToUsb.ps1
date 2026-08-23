#Requires -Version 5.1
<#
.SYNOPSIS
  作業PC上で、指定USBへ AutoRepair を配置し boot.wim に自動起動を注入する。
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[A-Za-z]$')]
    [string]$UsbDriveLetter,

    [Parameter(Mandatory = $false)]
    [string]$BackupDir = "$env:TEMP\AutoRepairUSB-backup"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-Admin {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).
        IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        throw '管理者権限で実行してください (DISM で boot.wim を更新するため)。'
    }
}

function Assert-WindowsMedia {
    param([string]$Root)
    $need = @(
        'setup.exe',
        'sources\boot.wim',
        'sources\install.swm'
    )
    # install.wim OR install.swm OR install.esd
    $hasInstall = (Test-Path (Join-Path $Root 'sources\install.wim')) -or
                  (Test-Path (Join-Path $Root 'sources\install.swm')) -or
                  (Test-Path (Join-Path $Root 'sources\install.esd'))
    if (-not $hasInstall) {
        throw "Windows インストールイメージが見つかりません: $Root\sources\install.*"
    }
    foreach ($n in @('setup.exe', 'sources\boot.wim')) {
        $p = Join-Path $Root $n
        if (-not (Test-Path -LiteralPath $p)) {
            throw "Windows インストールメディアとして不完全です (missing $n)"
        }
    }
}

Assert-Admin

$usbRoot = '{0}:\' -f $UsbDriveLetter.ToUpperInvariant()
if (-not (Test-Path -LiteralPath $usbRoot)) {
    throw "USBドライブ $usbRoot が見つかりません"
}

$part = Get-Partition -DriveLetter $UsbDriveLetter
$disk = Get-Disk -Number $part.DiskNumber
if ($disk.BusType -ne 'USB') {
    throw "安全のため BusType=USB のドライブのみ許可します (現在: $($disk.BusType))"
}
if ($disk.IsBoot -or $disk.IsSystem) {
    throw '起動中のシステムディスクには書き込みません。'
}

Assert-WindowsMedia -Root $usbRoot

$projectRoot = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path (Join-Path $PSScriptRoot 'media\AutoRepair\Repair-SystemPartition.ps1'))) {
    # PSScriptRoot is tools/ or project root depending on placement
}
# This script lives in AutoRepairUSB\
$pkgRoot = $PSScriptRoot
$srcAuto = Join-Path $pkgRoot 'media\AutoRepair'
if (-not (Test-Path (Join-Path $srcAuto 'Repair-SystemPartition.ps1'))) {
    throw "Package missing: $srcAuto"
}

Write-Host "USB: $usbRoot"
Write-Host "Package: $srcAuto"

# Remove leftover non-media junk we might have created (none expected). Do NOT delete Windows files.
$destAuto = Join-Path $usbRoot 'AutoRepair'
if (Test-Path -LiteralPath $destAuto) {
    if ($PSCmdlet.ShouldProcess($destAuto, 'Remove old AutoRepair')) {
        Remove-Item -LiteralPath $destAuto -Recurse -Force
    }
}

if ($PSCmdlet.ShouldProcess($destAuto, 'Copy AutoRepair')) {
    New-Item -ItemType Directory -Path (Join-Path $destAuto 'logs') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $srcAuto 'RunRepair.cmd') -Destination $destAuto -Force
    Copy-Item -LiteralPath (Join-Path $srcAuto 'Repair-SystemPartition.ps1') -Destination $destAuto -Force
    Copy-Item -LiteralPath (Join-Path $srcAuto 'pe') -Destination (Join-Path $destAuto 'pe') -Recurse -Force
    # Place VERSION
    Copy-Item -LiteralPath (Join-Path $pkgRoot 'VERSION.txt') -Destination (Join-Path $destAuto 'VERSION.txt') -Force
    # README for operators
    Copy-Item -LiteralPath (Join-Path $pkgRoot 'README.txt') -Destination (Join-Path $destAuto 'README.txt') -Force -ErrorAction SilentlyContinue
}

# Inject startnet into boot.wim
$inject = Join-Path $pkgRoot 'tools\Inject-BootWim.ps1'
if ($PSCmdlet.ShouldProcess((Join-Path $usbRoot 'sources\boot.wim'), 'Inject startnet.cmd into boot.wim')) {
    & $inject -WimPath (Join-Path $usbRoot 'sources\boot.wim') -StartnetPath (Join-Path $srcAuto 'pe\startnet.cmd') -BackupDir $BackupDir
} else {
    Write-Host 'Skipped boot.wim injection due to -WhatIf / confirmation decline.'
}

Write-Host ''
Write-Host 'Deploy completed.' -ForegroundColor Green
Write-Host 'USB top-level should contain Windows setup files + AutoRepair\ only (plus system folders).'
Get-ChildItem $usbRoot | Select-Object Name, Mode | Format-Table -AutoSize
