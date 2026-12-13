@echo off
setlocal EnableExtensions
for %%I in ("%~dp0..") do set "ROOT=%%~fI"
chcp 936 >nul 2>nul
title WorkBuddy portable - post-uninstall cleanup

echo.
echo   WorkBuddy portable - post-uninstall cleanup
echo   ------------------------------------------------
echo   This will:
echo     1) rename C:\Users\<you>\.workbuddy  (kept, not deleted)
echo     2) remove the empty D: shell left by the uninstaller
echo     3) rebuild the junction and verify MODE=link
echo.
echo   IMPORTANT: quit WorkBuddy completely first (tray - Quit).
echo.
pause

"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\bin\finish-uninstall.ps1"
if errorlevel 1 (
    echo.
    echo   [ERROR] cleanup did not finish. Read the message above.
)
echo.
pause
