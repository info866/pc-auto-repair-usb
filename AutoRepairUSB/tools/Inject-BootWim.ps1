#Requires -Version 5.1
<#
.SYNOPSIS
  boot.wim の各インデックスに startnet.cmd を注入し、USB起動後に AutoRepair を自動実行する。
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$WimPath,

    [Parameter(Mandatory = $true)]
    [string]$StartnetPath,

    [Parameter(Mandatory = $false)]
    [string]$BackupDir = "$env:TEMP\AutoRepairUSB-backup"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-Admin {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).
        IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { throw '管理者権限が必要です。' }
}

Assert-Admin

if (-not (Test-Path -LiteralPath $WimPath)) { throw "WIM not found: $WimPath" }
if (-not (Test-Path -LiteralPath $StartnetPath)) { throw "startnet not found: $StartnetPath" }

New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupWim = Join-Path $BackupDir "boot.wim.bak-$stamp"
Write-Host "Backing up boot.wim -> $backupWim"
Copy-Item -LiteralPath $WimPath -Destination $backupWim -Force

# Read image count
$info = & dism.exe /Get-WimInfo /WimFile:$WimPath
$indexes = @()
foreach ($line in $info) {
    if ($line -match '^\s*インデックス\s*:\s*(\d+)' -or $line -match '^\s*Index\s*:\s*(\d+)') {
        $indexes += [int]$Matches[1]
    }
}
if ($indexes.Count -eq 0) {
    throw 'Failed to parse WIM indexes from DISM output'
}
Write-Host ("WIM indexes: {0}" -f ($indexes -join ', '))

$mountRoot = Join-Path $env:TEMP ("bootwim-mount-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $mountRoot -Force | Out-Null

try {
    foreach ($index in $indexes) {
        $mountDir = Join-Path $mountRoot "idx$index"
        New-Item -ItemType Directory -Path $mountDir -Force | Out-Null
        Write-Host "Mounting index $index ..."
        & dism.exe /Mount-Wim /WimFile:$WimPath /Index:$index /MountDir:$mountDir
        if ($LASTEXITCODE -ne 0) { throw "Mount failed index $index exit=$LASTEXITCODE" }

        try {
            $target = Join-Path $mountDir 'Windows\System32\startnet.cmd'
            $sys32 = Join-Path $mountDir 'Windows\System32'
            if (-not (Test-Path -LiteralPath $sys32)) {
                throw "Not a PE/Setup image? Missing $sys32"
            }

            # Backup original startnet inside image (stored beside target)
            if (Test-Path -LiteralPath $target) {
                Copy-Item -LiteralPath $target -Destination ($target + '.orig') -Force
            }

            Copy-Item -LiteralPath $StartnetPath -Destination $target -Force
            Write-Host "Injected startnet.cmd -> index $index"

            # Force WinPE shell to launch startnet via cmd.exe (scripts cannot be listed alone)
            $winpeshl = Join-Path $sys32 'winpeshl.ini'
            $winpeshlBody = @"
[LaunchApps]
%SYSTEMROOT%\System32\cmd.exe, /k %SYSTEMROOT%\System32\startnet.cmd
"@
            Set-Content -LiteralPath $winpeshl -Value $winpeshlBody -Encoding ASCII
            Write-Host "Wrote winpeshl.ini -> cmd.exe /k startnet.cmd (index $index)"
        }
        finally {
            Write-Host "Unmounting/committing index $index ..."
            & dism.exe /Unmount-Wim /MountDir:$mountDir /Commit
            if ($LASTEXITCODE -ne 0) {
                & dism.exe /Unmount-Wim /MountDir:$mountDir /Discard
                throw "Unmount/Commit failed index $index"
            }
        }
    }
}
catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Original WIM backup is at: $backupWim"
    throw
}
finally {
    if (Test-Path -LiteralPath $mountRoot) {
        Remove-Item -LiteralPath $mountRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "Injection complete. Backup: $backupWim" -ForegroundColor Green
