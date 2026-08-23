#Requires -Version 5.1
<#
.SYNOPSIS
  Secure Boot Violation 向け: EFI/SYSTEM (ESP) のみを安全に再構築する。
.DESCRIPTION
  - Windows 本体 (NTFS 大容量パーティション) は絶対にフォーマットしない
  - 修復USB自身のボリュームは絶対にフォーマットしない
  - ESP 候補が0件/複数件、Windows が0件/複数件の場合は中止
  - 実行前にカウントダウン（ESCで中止）
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$LogPath,

    [Parameter(Mandatory = $false)]
    [int]$CountdownSeconds = 20,

    [Parameter(Mandatory = $false)]
    [switch]$SkipCountdown,

    [Parameter(Mandatory = $false)]
    [switch]$WhatIf
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ESP GPT type GUID
$script:EspTypeGuid = [guid]'c12a7328-f81f-11d2-ba4b-00a0c9ee2413'
# Size window for ESP (bytes)
$script:EspMinBytes = 50MB
$script:EspMaxBytes = 512MB
# Windows volume minimum size
$script:WinMinBytes = 20GB

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'FATAL', 'OK')]
        [string]$Level = 'INFO'
    )
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    switch ($Level) {
        'ERROR' { Write-Host $line -ForegroundColor Red }
        'FATAL' { Write-Host $line -ForegroundColor Red }
        'WARN'  { Write-Host $line -ForegroundColor Yellow }
        'OK'    { Write-Host $line -ForegroundColor Green }
        default { Write-Host $line -ForegroundColor Cyan }
    }
    if ($script:LogPath) {
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8
    }
}

function Initialize-Log {
    if (-not $LogPath) {
        $base = Split-Path -Parent $PSCommandPath
        $dir = Join-Path $base 'logs'
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $LogPath = Join-Path $dir ('repair-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    }
    $script:LogPath = $LogPath
    $logDir = Split-Path -Parent $script:LogPath
    if ($logDir -and -not (Test-Path -LiteralPath $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    '=== AutoRepair SYSTEM/ESP rebuild ===' | Set-Content -LiteralPath $script:LogPath -Encoding UTF8
    Write-Log ("Version file / script: {0}" -f $PSCommandPath)
    Write-Log ("WhatIf={0} Countdown={1}" -f $WhatIf.IsPresent, $CountdownSeconds)
}

function Test-IsRepairMediaVolume {
    param([string]$Root)
    if (-not $Root) { return $false }
    $rootPath = if ($Root.EndsWith('\')) { $Root } else { $Root + '\' }
    $markers = @(
        (Join-Path $rootPath 'AutoRepair\RunRepair.cmd'),
        (Join-Path $rootPath 'AutoRepair\Repair-SystemPartition.ps1')
    )
    foreach ($m in $markers) {
        if (Test-Path -LiteralPath $m) { return $true }
    }
    # Official setup media alone (without our scripts) also must never be formatted
    if ((Test-Path -LiteralPath (Join-Path $rootPath 'sources\boot.wim')) -and
        (Test-Path -LiteralPath (Join-Path $rootPath 'setup.exe'))) {
        return $true
    }
    return $false
}

function Get-VolumeRoot {
    param($Volume)
    if ($null -eq $Volume.DriveLetter -or [string]$Volume.DriveLetter -eq '') {
        return $null
    }
    return ('{0}:\' -f $Volume.DriveLetter)
}

function Find-RepairMediaRoots {
    $roots = @()
    foreach ($letter in @('C','D','E','F','G','H','I','J','K','L','M','N','O','P','Q','R','S','T','U','V','W','Y','Z')) {
        $root = '{0}:\' -f $letter
        if (Test-IsRepairMediaVolume -Root $root) {
            $roots += $root
        }
    }
    return $roots
}

function Test-WindowsInstallRoot {
    param([string]$Root)
    if (-not $Root) { return $false }
    $ntos = Join-Path $Root 'Windows\System32\ntoskrnl.exe'
    $winload = Join-Path $Root 'Windows\System32\winload.efi'
    $bcdboot = Join-Path $Root 'Windows\System32\bcdboot.exe'
    return ((Test-Path -LiteralPath $ntos) -and (Test-Path -LiteralPath $winload) -and (Test-Path -LiteralPath $bcdboot))
}

function Get-CandidateWindows {
    param([string[]]$ExcludeRoots)

    $excludeNorm = @($ExcludeRoots | ForEach-Object { $_.TrimEnd('\').ToUpperInvariant() })
    $results = @()

    foreach ($vol in Get-Volume) {
        $root = Get-VolumeRoot -Volume $vol
        if (-not $root) { continue }
        $norm = $root.TrimEnd('\').ToUpperInvariant()
        if ($excludeNorm -contains $norm) { continue }
        if ($vol.FileSystem -notmatch 'NTFS') { continue }
        if ($vol.Size -lt $script:WinMinBytes) { continue }
        if (-not (Test-WindowsInstallRoot -Root $root)) { continue }

        $results += [pscustomobject]@{
            DriveLetter = [string]$vol.DriveLetter
            Root        = $root
            SizeBytes   = [uint64]$vol.Size
            Label       = [string]$vol.FileSystemLabel
            UniqueId    = [string]$vol.UniqueId
            Path        = [string]$vol.Path
        }
    }
    return $results
}

function Get-RepairMediaDiskNumbers {
    param([string[]]$MediaRoots)
    $nums = @()
    foreach ($root in $MediaRoots) {
        $letter = $root.Substring(0, 1)
        try {
            $part = Get-Partition -DriveLetter $letter -ErrorAction Stop
            $nums += [int]$part.DiskNumber
        }
        catch {
            # ignore
        }
    }
    return @($nums | Select-Object -Unique)
}

function Get-CandidateEsp {
    param(
        [string[]]$ExcludeRoots,
        [string]$WindowsRoot,
        [int[]]$ExcludeDiskNumbers = @()
    )

    $excludeNorm = @($ExcludeRoots | ForEach-Object { $_.TrimEnd('\').ToUpperInvariant() })
    if ($WindowsRoot) {
        $excludeNorm += $WindowsRoot.TrimEnd('\').ToUpperInvariant()
    }
    $excludeDisks = @{}
    foreach ($d in $ExcludeDiskNumbers) { $excludeDisks[[int]$d] = $true }

    $results = @()
    $partitions = Get-Partition | Where-Object {
        $_.GptType -eq $script:EspTypeGuid -or
        ($_.IsSystem -eq $true) -or
        ($null -ne $_.Type -and [string]$_.Type -match 'System')
    }

    foreach ($part in $partitions) {
        # Size gate (ESP is small)
        if ($part.Size -lt $script:EspMinBytes -or $part.Size -gt $script:EspMaxBytes) {
            continue
        }

        # Prefer GPT ESP type; allow IsSystem only if size matches and FAT32
        $isGptEsp = ($part.GptType -eq $script:EspTypeGuid)
        if (-not $isGptEsp -and -not $part.IsSystem) {
            continue
        }

        if ($excludeDisks.ContainsKey([int]$part.DiskNumber)) {
            Write-Log ("Skip ESP on repair-media disk {0}" -f $part.DiskNumber) 'INFO'
            continue
        }

        $disk = Get-Disk -Number $part.DiskNumber

        # Never touch partitions that live on the repair USB disk
        $skipUsb = $false
        $partsOnDisk = @(Get-Partition -DiskNumber $disk.Number)
        foreach ($p2 in $partsOnDisk) {
            if (-not $p2.DriveLetter) { continue }
            $r = '{0}:\' -f $p2.DriveLetter
            if (Test-IsRepairMediaVolume -Root $r) {
                $skipUsb = $true
                break
            }
        }
        if (-not $skipUsb) {
            foreach ($access in @($part.AccessPaths)) {
                if ($access -match '^[A-Z]:\\$' -and (Test-IsRepairMediaVolume -Root $access)) {
                    $skipUsb = $true
                    break
                }
            }
        }
        if ($skipUsb) { continue }

        # Extra guard: if this disk is USB AND also contains setup media markers, skip
        if ($disk.BusType -eq 'USB') {
            foreach ($p2 in $partsOnDisk) {
                if (-not $p2.DriveLetter) { continue }
                $r = '{0}:\' -f $p2.DriveLetter
                if ((Test-Path -LiteralPath (Join-Path $r 'sources\boot.wim')) -and
                    (Test-Path -LiteralPath (Join-Path $r 'setup.exe'))) {
                    $skipUsb = $true
                    break
                }
            }
            if ($skipUsb) { continue }
        }

        $letter = $null
        if ($part.DriveLetter) { $letter = [string]$part.DriveLetter }
        $root = if ($letter) { '{0}:\' -f $letter } else { $null }
        if ($root) {
            $norm = $root.TrimEnd('\').ToUpperInvariant()
            if ($excludeNorm -contains $norm) { continue }
            if (Test-IsRepairMediaVolume -Root $root) { continue }
        }

        # Filesystem check when mounted
        $fs = $null
        $label = $null
        if ($letter) {
            $vol = Get-Volume -DriveLetter $letter -ErrorAction SilentlyContinue
            if ($vol) {
                $fs = [string]$vol.FileSystem
                $label = [string]$vol.FileSystemLabel
                if ($fs -and $fs -notmatch 'FAT32|FAT') {
                    # ESP must be FAT; skip odd filesystems
                    continue
                }
            }
        }

        # Require GPT ESP GUID for automatic mode (strict)
        if (-not $isGptEsp) {
            Write-Log ("Skip non-GPT-ESP candidate Disk{0} Part{1} size={2:N0}" -f $part.DiskNumber, $part.PartitionNumber, $part.Size) 'WARN'
            continue
        }

        $results += [pscustomobject]@{
            DiskNumber      = [int]$part.DiskNumber
            PartitionNumber = [int]$part.PartitionNumber
            SizeBytes       = [uint64]$part.Size
            DriveLetter     = $letter
            Root            = $root
            FileSystem      = $fs
            Label           = $label
            GptType         = [string]$part.GptType
            UniqueId        = [string]$part.UniqueId
            DiskBusType     = [string]$disk.BusType
            DiskFriendly    = [string]$disk.FriendlyName
        }
    }

    return $results
}

function Wait-CountdownOrEscape {
    param([int]$Seconds)
    if ($SkipCountdown -or $Seconds -le 0) { return $true }

    Write-Host ''
    Write-Host '========================================' -ForegroundColor Yellow
    Write-Host ' About to format EFI/SYSTEM (ESP) only' -ForegroundColor Yellow
    Write-Host ' and rebuild Windows boot files.' -ForegroundColor Yellow
    Write-Host ' Windows OS files will NOT be deleted.' -ForegroundColor Yellow
    Write-Host ' Press ESC within countdown to cancel.' -ForegroundColor Yellow
    Write-Host '========================================' -ForegroundColor Yellow

    for ($i = $Seconds; $i -ge 1; $i--) {
        Write-Host ("  Starting in {0,2} sec..." -f $i) -ForegroundColor Yellow
        $end = (Get-Date).AddSeconds(1)
        while ((Get-Date) -lt $end) {
            try {
                if ([Console]::KeyAvailable) {
                    $key = [Console]::ReadKey($true)
                    if ($key.Key -eq 'Escape') {
                        Write-Log 'User cancelled with ESC' 'WARN'
                        return $false
                    }
                }
            }
            catch {
                # コンソールが使えない環境ではカウントダウンのみ続行
            }
            Start-Sleep -Milliseconds 50
        }
    }
    return $true
}

function Invoke-Diskpart {
    param([string[]]$Commands, [string]$WorkDir)
    $scriptFile = Join-Path $WorkDir ('diskpart-{0}.txt' -f ([guid]::NewGuid().ToString('N')))
    $outputFile = Join-Path $WorkDir ('diskpart-{0}.out' -f ([guid]::NewGuid().ToString('N')))
    $Commands | Set-Content -LiteralPath $scriptFile -Encoding ASCII
    Write-Log ("diskpart script: {0}" -f $scriptFile)
    Write-Log (($Commands -join ' || '))

    $p = Start-Process -FilePath "$env:SystemRoot\System32\diskpart.exe" -ArgumentList @('/s', $scriptFile) `
        -Wait -PassThru -NoNewWindow -RedirectStandardOutput $outputFile -RedirectStandardError "$outputFile.err"
    $out = ''
    if (Test-Path -LiteralPath $outputFile) {
        $out = Get-Content -LiteralPath $outputFile -Raw -ErrorAction SilentlyContinue
        Write-Log ("diskpart exit={0}" -f $p.ExitCode)
        foreach ($line in ($out -split "`r?`n")) {
            if ($line.Trim()) { Write-Log ("diskpart: {0}" -f $line) }
        }
    }
    if ($p.ExitCode -ne 0) {
        throw "diskpart failed with exit code $($p.ExitCode)"
    }
    return $out
}

function Resolve-FreeDriveLetter {
    param([string[]]$Preferred = @('S','T','R','Q','P','O','N','M'))
    $used = @{}
    foreach ($v in Get-Volume) {
        if ($v.DriveLetter) { $used[[string]$v.DriveLetter] = $true }
    }
    foreach ($L in 67..90) { # C..Z
        $ch = [char]$L
        $s = [string]$ch
        if ($s -eq 'X') { continue } # WinPE often uses X:
        if (-not $used.ContainsKey($s)) {
            # Prefer list first
        }
    }
    foreach ($p in $Preferred) {
        if (-not $used.ContainsKey($p)) { return $p }
    }
    foreach ($L in 67..90) {
        $s = [string][char]$L
        if ($s -eq 'X') { continue }
        if (-not $used.ContainsKey($s)) { return $s }
    }
    throw 'No free drive letter available'
}

function Ensure-EspLetter {
    param($Esp, [string]$WorkDir)
    if ($Esp.DriveLetter) {
        return [string]$Esp.DriveLetter
    }
    $letter = Resolve-FreeDriveLetter
    Write-Log ("Assigning letter {0}: to Disk{1} Part{2}" -f $letter, $Esp.DiskNumber, $Esp.PartitionNumber)
    Invoke-Diskpart -WorkDir $WorkDir -Commands @(
        "select disk $($Esp.DiskNumber)",
        "select partition $($Esp.PartitionNumber)",
        "assign letter=$letter",
        'exit'
    ) | Out-Null

    Start-Sleep -Seconds 2
    $vol = Get-Volume -DriveLetter $letter -ErrorAction SilentlyContinue
    if (-not $vol) {
        throw "Failed to assign drive letter $letter to ESP"
    }
    return $letter
}

function Format-EspVolume {
    param([string]$Letter, [string]$WorkDir)
    $letter = $Letter.TrimEnd(':')
    $root = '{0}:\' -f $letter

    # Final hard guards
    if (Test-IsRepairMediaVolume -Root $root) {
        throw "Refusing to format repair media volume $root"
    }
    if (Test-WindowsInstallRoot -Root $root) {
        throw "Refusing to format Windows install volume $root"
    }
    $vol = Get-Volume -DriveLetter $letter
    if ($vol.Size -gt $script:EspMaxBytes) {
        throw "Refusing to format volume larger than ESP max: $($vol.Size) bytes"
    }
    if ($vol.Size -lt $script:EspMinBytes) {
        throw "Refusing to format volume smaller than ESP min: $($vol.Size) bytes"
    }

    # Confirm partition under letter is still GPT ESP
    $part = Get-Partition -DriveLetter $letter
    if ($part.GptType -ne $script:EspTypeGuid) {
        throw "Refusing to format non-ESP GPT type: $($part.GptType)"
    }
    if ($part.Size -gt $script:EspMaxBytes -or $part.Size -lt $script:EspMinBytes) {
        throw "ESP partition size out of range: $($part.Size)"
    }

    # Final same-disk repair-media check immediately before format
    foreach ($p2 in @(Get-Partition -DiskNumber $part.DiskNumber)) {
        if (-not $p2.DriveLetter) { continue }
        $r = '{0}:\' -f $p2.DriveLetter
        if (Test-IsRepairMediaVolume -Root $r) {
            throw "Refusing to format: target disk also hosts repair media ($r)"
        }
    }

    Write-Log ("FORMATTING ESP {0}: size={1:N0} label -> SYSTEM" -f $letter, $part.Size) 'WARN'
    if ($WhatIf) {
        Write-Log 'WhatIf: skip format' 'WARN'
        return
    }

    $fmt = Start-Process -FilePath "$env:SystemRoot\System32\format.com" `
        -ArgumentList @("${letter}:", '/FS:FAT32', '/Q', '/V:SYSTEM', '/Y') `
        -Wait -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $WorkDir 'format.out') `
        -RedirectStandardError (Join-Path $WorkDir 'format.err')
    if (Test-Path (Join-Path $WorkDir 'format.out')) {
        Get-Content (Join-Path $WorkDir 'format.out') | ForEach-Object { Write-Log ("format: {0}" -f $_) }
    }
    if ($fmt.ExitCode -ne 0) {
        throw "format.exe failed exit=$($fmt.ExitCode)"
    }
}

function Invoke-BcdBoot {
    param([string]$WindowsRoot, [string]$EspLetter)
    $esp = $EspLetter.TrimEnd(':')
    $bcdboot = Join-Path $WindowsRoot 'Windows\System32\bcdboot.exe'
    if (-not (Test-Path -LiteralPath $bcdboot)) {
        throw "bcdboot not found: $bcdboot"
    }
    $args = @((Join-Path $WindowsRoot 'Windows'), '/s', "${esp}:", '/f', 'UEFI')
    Write-Log ("Running: bcdboot {0}" -f ($args -join ' '))
    if ($WhatIf) {
        Write-Log 'WhatIf: skip bcdboot' 'WARN'
        return
    }
    $outFile = Join-Path (Split-Path $script:LogPath) 'bcdboot.out'
    $p = Start-Process -FilePath $bcdboot -ArgumentList $args -Wait -PassThru -NoNewWindow `
        -RedirectStandardOutput $outFile -RedirectStandardError "$outFile.err"
    if (Test-Path $outFile) {
        Get-Content $outFile | ForEach-Object { Write-Log ("bcdboot: {0}" -f $_) }
    }
    if ($p.ExitCode -ne 0) {
        throw "bcdboot failed exit=$($p.ExitCode)"
    }

    $espRoot = '{0}:\' -f $esp
    $bootmgfw = Join-Path $espRoot 'EFI\Microsoft\Boot\bootmgfw.efi'
    if (-not (Test-Path -LiteralPath $bootmgfw)) {
        throw "After bcdboot, missing $bootmgfw"
    }
    Write-Log ("Verified {0}" -f $bootmgfw) 'OK'
}

function Show-Summary {
    param($Esp, $Win)
    Write-Host ''
    Write-Host '---------- REPAIR TARGET ----------' -ForegroundColor White
    Write-Host (" Windows : {0}  ({1:N1} GB, label={2})" -f $Win.Root, ($Win.SizeBytes/1GB), $Win.Label)
    Write-Host (" ESP     : Disk{0} Part{1}  ({2:N0} MB, letter={3}, bus={4})" -f `
        $Esp.DiskNumber, $Esp.PartitionNumber, ($Esp.SizeBytes/1MB), $Esp.DriveLetter, $Esp.DiskBusType)
    Write-Host (" Disk    : {0}" -f $Esp.DiskFriendly)
    Write-Host '------------------------------------' -ForegroundColor White
    Write-Host ''
}

# ---------------- main ----------------
$exitCode = 1
try {
    Initialize-Log
    Write-Log 'Safety policy: format ESP only; never format Windows or repair USB'

    $workDir = Join-Path (Split-Path -Parent $script:LogPath) ('work-{0}' -f (Get-Date -Format 'yyyyMMddHHmmss'))
    New-Item -ItemType Directory -Path $workDir -Force | Out-Null

    $mediaRoots = Find-RepairMediaRoots
    Write-Log ("Repair media roots: {0}" -f (($mediaRoots -join ', ')))
    if ($mediaRoots.Count -lt 1) {
        throw 'Repair media (AutoRepair) not found on any volume. Abort.'
    }
    $mediaDisks = Get-RepairMediaDiskNumbers -MediaRoots $mediaRoots
    Write-Log ("Repair media disks: {0}" -f (($mediaDisks -join ', ')))

    $windowsList = @(Get-CandidateWindows -ExcludeRoots $mediaRoots)
    Write-Log ("Windows candidates: {0}" -f $windowsList.Count)
    foreach ($w in $windowsList) {
        Write-Log ("  WIN {0} size={1:N1}GB label={2}" -f $w.Root, ($w.SizeBytes/1GB), $w.Label)
    }
    if ($windowsList.Count -eq 0) {
        throw 'No Windows installation found (ntoskrnl.exe + winload.efi + bcdboot.exe). Abort.'
    }
    if ($windowsList.Count -gt 1) {
        throw 'Multiple Windows installations found. Abort to avoid repairing the wrong disk.'
    }
    $win = $windowsList[0]

    $espList = @(Get-CandidateEsp -ExcludeRoots $mediaRoots -WindowsRoot $win.Root -ExcludeDiskNumbers $mediaDisks)
    Write-Log ("ESP candidates: {0}" -f $espList.Count)
    foreach ($e in $espList) {
        Write-Log ("  ESP Disk{0} Part{1} size={2:N0}MB letter={3} gpt={4}" -f `
            $e.DiskNumber, $e.PartitionNumber, ($e.SizeBytes/1MB), $e.DriveLetter, $e.GptType)
    }
    if ($espList.Count -eq 0) {
        throw 'No ESP (EFI System Partition) found matching strict criteria. Abort.'
    }
    if ($espList.Count -gt 1) {
        throw 'Multiple ESP partitions matched. Abort to avoid formatting the wrong partition.'
    }
    $esp = $espList[0]

    # Same disk preference check (warn only if different disks - still OK for some layouts)
    $winPart = Get-Partition -DriveLetter $win.DriveLetter
    if ($winPart.DiskNumber -ne $esp.DiskNumber) {
        Write-Log ("Windows disk {0} != ESP disk {1}" -f $winPart.DiskNumber, $esp.DiskNumber) 'WARN'
        throw 'Windows and ESP are on different disks. Abort for safety.'
    }

    Show-Summary -Esp $esp -Win $win

    if (-not (Wait-CountdownOrEscape -Seconds $CountdownSeconds)) {
        $exitCode = 2
        throw 'Cancelled by user'
    }

    $espLetter = Ensure-EspLetter -Esp $esp -WorkDir $workDir
    Write-Log ("ESP letter for format/bcdboot: {0}:" -f $espLetter)

    # Re-validate after assign
    $espPart2 = Get-Partition -DriveLetter $espLetter
    if ($espPart2.DiskNumber -ne $esp.DiskNumber -or $espPart2.PartitionNumber -ne $esp.PartitionNumber) {
        throw 'ESP identity changed after letter assignment. Abort.'
    }
    if ($espPart2.GptType -ne $script:EspTypeGuid) {
        throw 'ESP GPT type mismatch after letter assignment. Abort.'
    }

    Format-EspVolume -Letter $espLetter -WorkDir $workDir
    Invoke-BcdBoot -WindowsRoot $win.Root -EspLetter $espLetter

    Write-Log 'Repair completed successfully.' 'OK'
    Write-Host ''
    Write-Host '========================================' -ForegroundColor Green
    Write-Host ' REPAIR COMPLETED SUCCESSFULLY' -ForegroundColor Green
    Write-Host ' 1) Shut down this PC' -ForegroundColor Green
    Write-Host ' 2) Remove the USB drive' -ForegroundColor Green
    Write-Host ' 3) Power on and confirm normal boot' -ForegroundColor Green
    Write-Host '========================================' -ForegroundColor Green
    $exitCode = 0
}
catch {
    Write-Log ("ERROR: {0}" -f $_.Exception.Message) 'FATAL'
    if ($_.ScriptStackTrace) {
        Write-Log ($_.ScriptStackTrace) 'ERROR'
    }
    Write-Host ''
    Write-Host 'Repair aborted. Check the log file.' -ForegroundColor Red
    Write-Host $script:LogPath -ForegroundColor Red
    if ($exitCode -eq 0) { $exitCode = 1 }
}
finally {
    Write-Log ("ExitCode={0}" -f $exitCode)
}

exit $exitCode
