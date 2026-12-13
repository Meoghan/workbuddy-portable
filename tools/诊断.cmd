@echo off
setlocal EnableExtensions
chcp 936 >nul 2>nul
title WorkBuddy 便携版 - 诊断

for %%I in ("%~dp0..") do set "ROOT=%%~fI"
set "DATA=%ROOT%\.workbuddy"
if not exist "%ROOT%\logs" md "%ROOT%\logs" >nul 2>nul
set "OUT=%ROOT%\logs\诊断.txt"
set "PY=%DATA%\binaries\python\versions\3.13.12\python.exe"

rem 让新 WorkBuddy 直接读这个文件即可定位问题
> "%OUT%" echo WorkBuddy 便携版诊断
>>"%OUT%" echo 时间：%DATE% %TIME%
>>"%OUT%" echo.

>>"%OUT%" echo [1] 进程
tasklist /fi "IMAGENAME eq WorkBuddy-app.exe" >>"%OUT%" 2>nul
>>"%OUT%" echo.

>>"%OUT%" echo [2] 安全数据锁
if exist "%DATA%\security" (
    dir /s /b "%DATA%\security\data.lock*" >>"%OUT%" 2>nul
) else (
    echo   无 security 目录 >>"%OUT%"
)
>>"%OUT%" echo.

>>"%OUT%" echo [3] 最近一次启动（startup 日志尾部）
for /f "delims=" %%F in ('dir /b /o-d "%DATA%\logs\startup\%DATE:~0,4%-%DATE:~5,2%-%DATE:~8,2%\*.log" 2^>nul') do (
    if not defined LAST set "LAST=%%F"
)
if defined LAST (
    type "%DATA%\logs\startup\%DATE:~0,4%-%DATE:~5,2%-%DATE:~8,2%\%LAST%" >>"%OUT%" 2>nul
) else (
    echo   今天没有 startup 日志 >>"%OUT%"
)
>>"%OUT%" echo.

>>"%OUT%" echo [4] main.log 尾部 80 行
if exist "%DATA%\logs\main.log" (
    powershell -NoProfile -Command "Get-Content -LiteralPath '%DATA%\logs\main.log' -Tail 80" >>"%OUT%" 2>nul
) else (
    echo   main.log 不存在 >>"%OUT%"
)
>>"%OUT%" echo.

>>"%OUT%" echo [5] daemon.log 尾部 80 行
if exist "%DATA%\logs\daemon.log" (
    powershell -NoProfile -Command "Get-Content -LiteralPath '%DATA%\logs\daemon.log' -Tail 80" >>"%OUT%" 2>nul
) else (
    echo   daemon.log 不存在（daemon 从未启动） >>"%OUT%"
)
>>"%OUT%" echo.

>>"%OUT%" echo [6] 关键路径检查
for %%P in (
  "%DATA%\workbuddy.db"
  "%DATA%\keyblob"
  "%DATA%\extensions\state.json"
  "%DATA%\binaries\node\versions\22.23.4-6\node.exe"
  "%DATA%\binaries\python\versions\3.13.12\python.exe"
  "%DATA%\binaries\PortableGit\versions\1.3.0\cmd\git.exe"
  "%DATA%\app\app-config.json"
  "%ROOT%\AppData\WorkBuddy"
) do (
    if exist %%P (echo   OK   %%P >>"%OUT%") else (echo   MISS %%P >>"%OUT%")
)

echo.
echo   已生成：%OUT%
echo   把这个文件发给 WorkBuddy 即可定位。
echo.
pause
