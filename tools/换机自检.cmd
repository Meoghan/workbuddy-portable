@echo off
setlocal EnableExtensions
chcp 936 >nul 2>nul
title WorkBuddy 换机自检
for %%I in ("%~dp0..") do set "ROOT=%%~fI"
set "DATA=%ROOT%\.workbuddy"
set "PY="
for /f "delims=" %%P in ('dir /b /ad /o-d "%DATA%\binaries\python\versions" 2^>nul') do (
    if not defined PY if exist "%DATA%\binaries\python\versions\%%P\python.exe" set "PY=%DATA%\binaries\python\versions\%%P\python.exe"
)

echo.
echo   WorkBuddy 换机自检
echo   %ROOT%
echo   ------------------------------------------------------------
echo.
if not defined PY (
    echo   [FAIL] 未找到内置 python，无法体检
    echo.
    pause
    exit /b 1
)

"%PY%" "%ROOT%\bin\fix-drive-paths.py" --root "%ROOT%" --check
set "RC=%ERRORLEVEL%"

echo.
echo   ------------------------------------------------------------
if "%RC%"=="2" (
    echo   路径：有旧盘符残留 —— 双击 "启动 WorkBuddy.cmd" 会自动修正后再启动。
) else (
    echo   路径：正常，历史对话的工作目录都能找到。
)
echo   DEVICE_ID / machineId 应始终等于本盘 .workbuddy\device-id 里的值
echo   （首次运行「首次使用.cmd」时随机生成）；显示名为便携版默认名。
echo   哪一项显示未设置或尚未产生，就用 "启动 WorkBuddy.cmd" 重启一次再看。
echo.
echo   双开：启动器只清本盘自己的实例，主机版不受影响；
echo   要连主机版一起清，用 "启动 WorkBuddy.cmd" --kill-all
echo.
pause
exit /b 0
