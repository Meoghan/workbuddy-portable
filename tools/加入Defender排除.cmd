@echo off
setlocal EnableExtensions EnableDelayedExpansion
chcp 936 >nul 2>nul
title WorkBuddy 便携版 · Defender 排除
rem ============================================================================
rem  程序根自适应：靠便携标记定位，目录层级怎么放都不会失效
rem ============================================================================
set "SELFDIR=%~dp0"
if "%SELFDIR:~-1%"=="\" set "SELFDIR=%SELFDIR:~0,-1%"
set "ROOT="
for %%D in ("%SELFDIR%." "%SELFDIR%\.." "%SELFDIR%\..\..") do (
    if not defined ROOT if exist "%%~fD\.workbuddy\.wb-portable.marker" for %%I in ("%%~fD") do set "ROOT=%%~I"
)
if not defined ROOT for %%I in ("%SELFDIR%\..") do set "ROOT=%%~fI"
set "DATA=%ROOT%\.workbuddy"
set "BINDIR=%ROOT%\bin"
if not exist "%BINDIR%\prune-logs.py" if exist "%ROOT%\..\bin\prune-logs.py" for %%I in ("%ROOT%\..\bin") do set "BINDIR=%%~fI"
rem ---------- 便携 python：优先读 current 指针，失效才枚举 ----------
set "PY="
if exist "%DATA%\binaries\python\versions\current" for /f "usebackq delims=" %%V in ("%DATA%\binaries\python\versions\current") do if exist "%DATA%\binaries\python\versions\%%V\python.exe" set "PY=%DATA%\binaries\python\versions\%%V\python.exe"
if not defined PY for /f "delims=" %%P in ('dir /b /ad /o-d "%DATA%\binaries\python\versions" 2^>nul') do (
    if not defined PY if exist "%DATA%\binaries\python\versions\%%P\python.exe" set "PY=%DATA%\binaries\python\versions\%%P\python.exe"
)

if not exist "%BINDIR%\defender-exclusion.ps1" (
    echo   [错误] 找不到 %BINDIR%\defender-exclusion.ps1
    pause
    exit /b 1
)
set "ARGS="
if /i "%~1"=="--remove" set "ARGS=-Remove"
if /i "%~1"=="--status" set "ARGS=-Status"
echo ============================================================
echo   Microsoft Defender 路径排除
echo   程序根：%ROOT%
echo ============================================================
echo   作用：让实时保护不再逐个扫描 U 盘上的 exe / asar / node_modules。
echo   实测提示：U 盘冷读只有 25MB/s，排除主要省 CPU 与文件打开开销，
echo             启动时间通常改善 10%-30%，不是「立刻变快十倍」。
echo   需要管理员权限，会弹出系统授权框。
echo.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\defender-exclusion.ps1" -Root "%ROOT%" %ARGS%
echo.
echo   撤销：tools\加入Defender排除.cmd --remove
echo.
pause
endlocal
exit /b 0
