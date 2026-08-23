@echo off
setlocal EnableExtensions EnableDelayedExpansion

REM WinPE ESP repair: assign S: -> format FAT32 -> bcdboot
REM diskpart/format/bcdboot only. Delay uses ping. No keyboard prompts.

set "ARROOT=%~dp0"
if "%ARROOT:~-1%"=="\" set "ARROOT=%ARROOT:~0,-1%"
set "LOGDIR=%ARROOT%\logs"
if not exist "%LOGDIR%" mkdir "%LOGDIR%"
set "STAMP=%RANDOM%%RANDOM%"
set "LOG=%LOGDIR%\repair-%STAMP%.log"
set "W=%LOGDIR%\work-%STAMP%"
mkdir "%W%" >nul 2>&1
set "ESPLTR=S"

call :Log "=== AutoRepair start ==="
if not exist "%SystemRoot%\System32\diskpart.exe" (set "FCODE=91"&set "FMSG=diskpart.exe missing"&goto :DoFail)
if not exist "%SystemRoot%\System32\format.com" if not exist "%SystemRoot%\System32\format.exe" (set "FCODE=92"&set "FMSG=format missing"&goto :DoFail)

set "WIN="
set "WINCOUNT=0"
call :ScanWindowsLetters
if %WINCOUNT% EQU 0 (
  call :Log "assign missing volume letters"
  call :AssignBlankVolumes
  set "WINCOUNT=0"
  call :ScanWindowsLetters
)
if %WINCOUNT% EQU 0 (set "FCODE=11"&set "FMSG=No Windows installation found"&goto :DoFail)
if %WINCOUNT% GTR 1 (set "FCODE=12"&set "FMSG=Multiple Windows installations - abort"&goto :DoFail)
if /I "%WIN%"=="%ESPLTR%:" (set "FCODE=21"&set "FMSG=Windows is on S: - abort"&goto :DoFail)
call :Log "WIN=%WIN%"

set "WINDISK="
> "%W%\detwin.txt" (echo select volume %WIN%& echo detail volume& echo exit)
diskpart /s "%W%\detwin.txt" >"%W%\detwin.out" 2>&1
type "%W%\detwin.out" >>"%LOG%"
call :ParseStarDiskNumber "%W%\detwin.out"
if not defined WINDISK (set "FCODE=15"&set "FMSG=Could not resolve Windows disk number"&goto :DoFail)
call :Log "WINDISK=%WINDISK%"

set "STRONGCOUNT=0"
set "STRONGPART="
set "STRONGSZ="
> "%W%\lp.txt" (echo select disk %WINDISK%& echo list partition& echo exit)
diskpart /s "%W%\lp.txt" >"%W%\lp.out" 2>&1
type "%W%\lp.out" >>"%LOG%"

for /f "usebackq delims=" %%L in ("%W%\lp.out") do (
  set "LINE=%%L"
      echo.!LINE! | find /I "GB" >nul
  if !errorlevel! NEQ 0 (
    echo.!LINE! | find /I "MB" >nul
    if !errorlevel! EQU 0 (
      call :ParsePartSizeLine "!LINE!"
      if defined PNUM if defined SZ (
        rem 100MB class ESP (includes common 100/260MB)
        if !SZ! GEQ 50 if !SZ! LEQ 300 (
          call :EvaluateEsp !PNUM! !SZ!
        )
      )
    )
  )
)

if %STRONGCOUNT% EQU 0 (set "FCODE=13"&set "FMSG=No EFI SYSTEM partition found"&goto :DoFail)
if %STRONGCOUNT% GTR 1 (set "FCODE=14"&set "FMSG=Multiple EFI SYSTEM partitions - abort"&goto :DoFail)
set "ESPPART=%STRONGPART%"
set "ESPSZ=%STRONGSZ%"
call :Log "ESPPART=%ESPPART% ESPSZ=%ESPSZ%"

if exist %ESPLTR%:\ (
  if exist %ESPLTR%:\Windows\System32\ntoskrnl.exe (set "FCODE=21"&set "FMSG=S: is Windows - abort"&goto :DoFail)
  if exist %ESPLTR%:\AutoRepair\RunRepair.cmd (set "FCODE=20"&set "FMSG=S: is repair USB - abort"&goto :DoFail)
  if exist %ESPLTR%:\sources\boot.wim (set "FCODE=20"&set "FMSG=S: is setup USB - abort"&goto :DoFail)
  > "%W%\rmS.txt" (echo select volume %ESPLTR%& echo remove letter=%ESPLTR%& echo exit)
  diskpart /s "%W%\rmS.txt" >"%W%\rmS.out" 2>&1
  type "%W%\rmS.out" >>"%LOG%"
)

> "%W%\asgesp.txt" (
  echo select disk %WINDISK%
  echo select partition %ESPPART%
  echo assign letter=%ESPLTR%
  echo detail partition
  echo exit
)
diskpart /s "%W%\asgesp.txt" >"%W%\asgesp.out" 2>&1
type "%W%\asgesp.out" >>"%LOG%"
if not exist %ESPLTR%:\ (set "FCODE=16"&set "FMSG=Failed to assign S:"&goto :DoFail)

if exist %ESPLTR%:\AutoRepair\RunRepair.cmd (set "FCODE=20"&set "FMSG=Refusing repair media"&goto :DoFail)
if exist %ESPLTR%:\sources\boot.wim (set "FCODE=20"&set "FMSG=Refusing setup media"&goto :DoFail)
if exist %ESPLTR%:\Windows\System32\ntoskrnl.exe (set "FCODE=21"&set "FMSG=Refusing Windows volume"&goto :DoFail)
if /I "%ESPLTR%:"=="%WIN%" (set "FCODE=21"&set "FMSG=ESP letter equals Windows letter"&goto :DoFail)

set "OKATTR=0"
find /I "0000000000000005" "%W%\asgesp.out" >nul && set "OKATTR=1"
find /I "c12a7328-f81f-11d2-ba4b-00a0c9ee2413" "%W%\asgesp.out" >nul && set "OKATTR=1"
if "%OKATTR%"=="0" (set "FCODE=26"&set "FMSG=ESP SYSTEM type not confirmed - abort"&goto :DoFail)

call :Log "FORMAT %ESPLTR%:"
format %ESPLTR%: /FS:FAT32 /Q /V:SYSTEM /Y >"%W%\format.out" 2>&1
set "FRC=!ERRORLEVEL!"
type "%W%\format.out" >>"%LOG%"
if not "!FRC!"=="0" (set "FCODE=30"&set "FMSG=format failed"&goto :DoFail)

call :Log "bcdboot"
"%WIN%\Windows\System32\bcdboot.exe" %WIN%\Windows /s %ESPLTR%: /f UEFI >"%W%\bcd.out" 2>&1
set "BRC=!ERRORLEVEL!"
type "%W%\bcd.out" >>"%LOG%"
if not "!BRC!"=="0" (set "FCODE=31"&set "FMSG=bcdboot failed"&goto :DoFail)
if not exist %ESPLTR%:\EFI\Microsoft\Boot\bootmgfw.efi (set "FCODE=32"&set "FMSG=bootmgfw.efi missing"&goto :DoFail)

call :Log "SUCCESS"
echo.
echo ========================================
echo  REPAIR COMPLETED SUCCESSFULLY
echo  1) Shut down
echo  2) Remove USB
echo  3) Power on
echo ========================================
echo Log: %LOG%
exit /b 0

:DoFail
call :Log "FATAL (%FCODE%): %FMSG%"
echo.
echo FAILED: %FMSG%
echo Log: %LOG%
exit /b %FCODE%

:Log
>>"%LOG%" echo [%TIME%] %~1
echo %~1
exit /b 0

:ScanWindowsLetters
for %%L in (C D E F G H I J K L M N O P Q R T U V W Y Z) do (
  set "SKIP=0"
  if exist "%%L:\AutoRepair\RunRepair.cmd" set "SKIP=1"
  if exist "%%L:\sources\boot.wim" if exist "%%L:\setup.exe" set "SKIP=1"
  if "!SKIP!"=="0" (
    if exist "%%L:\Windows\System32\ntoskrnl.exe" if exist "%%L:\Windows\System32\winload.efi" if exist "%%L:\Windows\System32\bcdboot.exe" (
      set /a WINCOUNT+=1
      set "WIN=%%L:"
      call :Log "windows_candidate=%%L:"
    )
  )
)
exit /b 0

:AssignBlankVolumes
> "%W%\assign.txt" (
  for /L %%V in (0,1,25) do (
    echo select volume %%V
    echo assign
  )
  echo exit
)
diskpart /s "%W%\assign.txt" >"%W%\assign.out" 2>&1
type "%W%\assign.out" >>"%LOG%"
exit /b 0

:ParseStarDiskNumber
set "WINDISK="
for /f "usebackq delims=" %%L in ("%~1") do (
  set "LINE=%%L"
  set "HIT=0"
  echo.!LINE! | find /I "Disk" >nul && set "HIT=1"
  echo.!LINE! | find /I "ディスク" >nul && set "HIT=1"
  if "!HIT!"=="1" (
    echo.!LINE! | find "*" >nul
    if !errorlevel! EQU 0 (
      set "SAFE=!LINE:*=!"
      set "SAFE=!SAFE:?=!"
      set "FOUND="
      for %%N in (!SAFE!) do (
        call :IsDigits "%%N"
        if !errorlevel! EQU 0 (
          if not defined FOUND set "FOUND=%%N"
        )
      )
      if defined FOUND if not defined WINDISK set "WINDISK=!FOUND!"
    )
  )
)
exit /b 0

:ParsePartSizeLine
set "PNUM="
set "SZ="
set "PREV="
set "RAW=%~1"
set "SAFE=!RAW:*=!"
set "SAFE=!SAFE:?=!"
for %%N in (!SAFE!) do (
  if /I "%%N"=="MB" (
    if not defined SZ set "SZ=!PREV!"
  ) else (
    call :IsDigits "%%N"
    if !errorlevel! EQU 0 (
      if not defined PNUM set "PNUM=%%N"
      set "PREV=%%N"
    ) else (
      set "PREV=%%N"
    )
  )
)
exit /b 0

:IsDigits
if "%~1"=="" exit /b 1
set "_S=%~1"
:IsDigitsLoop
if not defined _S exit /b 0
set "_C=!_S:~0,1!"
set "_S=!_S:~1!"
if "!_C!" LSS "0" exit /b 1
if "!_C!" GTR "9" exit /b 1
goto :IsDigitsLoop

:EvaluateEsp
set "PNUM=%~1"
set "SZ=%~2"
> "%W%\esp.txt" (echo select disk %WINDISK%& echo select partition %PNUM%& echo detail partition& echo exit)
diskpart /s "%W%\esp.txt" >"%W%\esp%PNUM%.out" 2>&1
type "%W%\esp%PNUM%.out" >>"%LOG%"
set "STRONG=0"
find /I "c12a7328-f81f-11d2-ba4b-00a0c9ee2413" "%W%\esp%PNUM%.out" >nul && set "STRONG=1"
find /I "0000000000000005" "%W%\esp%PNUM%.out" >nul && set "STRONG=1"
if "!STRONG!"=="0" (
  call :Log "skip part %PNUM% - not SYSTEM/ESP"
  exit /b 0
)
if not defined STRONGPART (
  set "STRONGPART=%PNUM%"
  set "STRONGSZ=%SZ%"
  set "STRONGCOUNT=1"
) else (
  set /a STRONGCOUNT+=1
)
call :Log "ESP_STRONG part=%PNUM% sizeMB=%SZ%"
exit /b 0
