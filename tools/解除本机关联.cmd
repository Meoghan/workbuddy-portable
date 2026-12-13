@echo off
setlocal EnableExtensions
chcp 936 >nul 2>nul
title 解除本机关联

rem ============================================================================
rem  解除本机关联.cmd -- 把便携版在本机留下的目录联接清掉
rem
rem  什么场景需要它：
rem    你把这块盘插到别人 / 机房的机器上用过，拔走之后那台机器上会留着两条
rem    指向本盘的联接。盘符一不在，它们就是「悬空联接」——那台机器之后再装
rem    官方 WorkBuddy，官方会把联接当成自己的数据目录，直接坏掉。
rem
rem  本项目建的是这两条（不要搞错：历史版本曾把 %USERPROFILE%\.workbuddy
rem  当成联接，那不是本项目的产物，只有它确实是联接时才会顺带清掉）：
rem    %LOCALAPPDATA%\CodeBuddyExtension       -> <盘>\localdata\CodeBuddyExtension
rem    %USERPROFILE%\.workbuddy-key-fallback   -> <盘>\localdata\.workbuddy-key-fallback
rem
rem  安全原则：
rem    · 只删「重解析点」（联接 / 符号链接），真实目录一律不碰
rem    · 删前先把目标打出来，让人看清是哪个盘的
rem    · rd 绝不加 /s —— 加了就会顺着联接把 U 盘里的数据一起删掉
rem
rem  用法：双击运行；或  解除本机关联.cmd check   只体检不删除
rem ============================================================================

set "DRY="
if /i "%~1"=="check" set "DRY=1"
set "K=0"
set "SHOW="

echo.
echo   解除本机关联
echo   ------------------------------------------------------------
if defined DRY echo   （体检模式：只显示，不删除）
echo.

if defined LOCALAPPDATA call :unlink "%LOCALAPPDATA%\CodeBuddyExtension"
if not defined LOCALAPPDATA echo   [跳过] LOCALAPPDATA 未设置
call :unlink "%USERPROFILE%\.workbuddy-key-fallback"
call :unlink "%USERPROFILE%\.workbuddy"

echo   ------------------------------------------------------------
if "%K%"=="0" goto :none
if defined DRY goto :dryend
echo   已解除 %K% 条联接。U 盘里的数据一个都没动。
echo   若这台机器还装着官方 WorkBuddy，建议重启它一次再打开。
goto :fin

:none
echo   没有发现本盘建立的联接，本机是干净的。
goto :fin

:dryend
echo   体检到 %K% 条可解除的联接。去掉 check 参数再跑一次即清除。
goto :fin

:fin
echo.
pause
endlocal
exit /b 0

rem ---------------------------------------------------------------------------
:unlink
rem  %1 = 待检查路径
set "SHOW="
if "%~1"=="" goto :eof
if not exist "%~1" goto :u_none

rem  先判它是不是重解析点。fsutil 只读，普通用户权限即可。
fsutil reparsepoint query "%~1" >nul 2>nul
if errorlevel 1 goto :u_real

for /f "delims=" %%T in ('dir /al "%~dp1." 2^>nul ^| findstr /i /c:"%~nx1"') do set "SHOW=%%T"
echo   [联接] %~1
if defined SHOW echo          %SHOW%
if defined DRY goto :u_dry

rd "%~1" >nul 2>nul
if exist "%~1" goto :u_fail
set /a K+=1
echo   [已解除]
goto :eof

:u_dry
set /a K+=1
echo          （体检模式，未删除）
goto :eof

:u_fail
echo   [失败] 删除被拒绝：可能被进程占用，或权限不足。
echo          先退出所有 WorkBuddy，再用管理员身份重跑一次。
goto :eof

:u_none
echo   [无]   %~1 （不存在）
goto :eof

:u_real
echo   [保留] %~1
echo          这是真实目录，不是本盘建立的联接 —— 未做任何改动。
goto :eof
