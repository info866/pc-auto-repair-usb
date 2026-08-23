@echo off
setlocal EnableExtensions
wpeinit

set "REPAIR="
set /a ATTEMPT=0

:search
set /a ATTEMPT+=1
set "REPAIR="
for %%L in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do (
  if exist "%%L:\AutoRepair\RunRepair.cmd" (
    set "REPAIR=%%L:\AutoRepair\RunRepair.cmd"
    goto :found
  )
)

echo [AutoRepair] Waiting for USB... attempt %ATTEMPT%/60
if %ATTEMPT% GEQ 60 goto :notfound
ping 127.0.0.1 -n 3 >nul
goto :search

:notfound
echo [AutoRepair] AutoRepair\RunRepair.cmd not found.
exit /b 1

:found
echo [AutoRepair] Starting: %REPAIR%
call "%REPAIR%"
exit /b %ERRORLEVEL%
