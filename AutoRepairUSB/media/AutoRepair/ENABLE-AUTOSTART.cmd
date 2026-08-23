@echo off
cd /d "%~dp0"
echo ========================================
echo  AutoRepair: enable USB auto-start
echo  (boot.wim injection - admin required)
echo ========================================
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -File \"%~dp0Enable-Autostart.ps1\"' -Wait"
echo.
pause
