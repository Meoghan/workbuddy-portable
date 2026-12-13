@echo off
setlocal EnableExtensions
for %%I in ("%~dp0..") do set "ROOT=%%~fI"
chcp 65001 >nul 2>nul
title WorkBuddy portable - self check
cls
echo.
echo   WorkBuddy portable - post-reboot self check
echo   ------------------------------------------------
echo   Verifies: device-id lock + cookie key + processes
echo.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\bin\post-reboot-check.ps1" -NoPause
set "RC=%ERRORLEVEL%"
echo.
echo   [exit code] %RC%
if not "%RC%"=="0" echo   [hint] non-zero: read the messages above
echo.
pause
