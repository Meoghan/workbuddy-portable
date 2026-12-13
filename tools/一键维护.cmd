@echo off
setlocal EnableExtensions EnableDelayedExpansion
chcp 936 >nul 2>nul
title WorkBuddy 便携版 · 一键维护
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
if not defined PY for /f "delims=" %%P in ('dir /b /ad /o-n "%DATA%\binaries\python\versions" 2^>nul') do (
    if not defined PY if exist "%DATA%\binaries\python\versions\%%P\python.exe" set "PY=%DATA%\binaries\python\versions\%%P\python.exe"
)

if not defined PY (
    echo   [错误] 找不到便携 python：%DATA%\binaries\python\versions
    echo   处理：正常启动一次 WorkBuddy，运行时会被自动补齐。
    pause
    exit /b 1
)
if not exist "%BINDIR%\prune-logs.py" (
    echo   [错误] 找不到 %BINDIR%\prune-logs.py
    pause
    exit /b 1
)

echo ============================================================
echo   WorkBuddy 便携版 · 一键维护
echo   程序根：%ROOT%
echo ============================================================
echo   这个工具只做三件事：报告占用、清日志与临时残留、校验布局。
echo   不动程序文件，不动 workspace 与历史会话，随时可以重复运行。
echo.
"%PY%" "%BINDIR%\prune-logs.py" --stat
echo.
set "ANS="
set /p "ANS=现在清理日志与临时残留？(Y=清理 / 直接回车=跳过): "
if /i not "%ANS%"=="Y" goto :verify
echo.
echo   ---- 开始清理（保留 3 天，单个日志上限 8MB）----
"%PY%" "%BINDIR%\prune-logs.py" --days 3 --cap-mb 8
echo.
rem 回收目录非空时直接写出处理办法：ACL 锁死的目录普通权限删不掉，必须提权。
if exist "%ROOT%\data\_trash" echo   [提示] data\_trash 还有残留，需要时运行 tools\清理残留.cmd（会自动申请管理员）
:verify
echo ============================================================
echo   布局校验
echo ============================================================
"%PY%" "%BINDIR%\verify-layout.py"
echo.
echo ============================================================
pause
endlocal
exit /b 0
