@echo off
setlocal EnableExtensions
cd /d "%~dp0"
if not exist "%~dp0logs" mkdir "%~dp0logs"
call "%~dp0Repair-SystemPartition.cmd"
exit /b %ERRORLEVEL%
