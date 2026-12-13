@echo off
setlocal EnableExtensions
chcp 936 >nul 2>nul
title 便携版升级 · 从本机官方版搬运

rem ============================================================
rem  便携版无法用官方自动更新，原因不是配置，是官方 launcher 在
rem  可移动介质上拒绝执行 --wb-stage-extract（实测 exit 2、零输出）。
rem  所以升级走「本机官方版已解压好的版本目录 → 搬进便携盘」。
rem
rem  用法：
rem    双击运行                → 自动探测、自动挑最高版本
rem    便携版升级.cmd -DryRun   → 只看计划，不动盘
rem    便携版升级.cmd -Source D:\WorkBuddy  → 指定源
rem ============================================================

set "TOOLS=%~dp0"
set "ROOT=%TOOLS%.."
for %%I in ("%ROOT%") do set "ROOT=%%~fI"
set "BINDIR=%ROOT%\bin"
set "PS1=%BINDIR%\upgrade-from-local.ps1"

if not exist "%PS1%" (
    echo.
    echo   [错误] 缺 bin\upgrade-from-local.ps1
    echo          这个文件是升级逻辑本体，不能少。
    echo.
    pause
    exit /b 1
)

if not exist "%ROOT%\.workbuddy\.wb-portable.marker" (
    echo.
    echo   [警告] 这个目录不像便携版根：缺 .workbuddy\.wb-portable.marker
    echo          仍然继续，但请确认路径正确。
    echo          当前：%ROOT%
    echo.
)

set "PS=powershell.exe"
where /q pwsh.exe && set "PS=pwsh.exe"

echo.
echo   便携根：%ROOT%
echo   解释器：%PS%
echo.

"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Root "%ROOT%" %*

set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" (
    echo   [完成] 退出码 0
) else (
    echo   [退出] 退出码 %RC%  ^(2=本机没找到官方版 / 3=空间不足 / 4=复制失败 / 5=校验未过^)
)
echo.
pause
exit /b %RC%
