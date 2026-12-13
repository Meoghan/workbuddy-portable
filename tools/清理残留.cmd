@echo off
chcp 936 >nul 2>nul
title WorkBuddy 清理残留
setlocal EnableExtensions
rem 程序根靠便携标记定位（tools 放在哪一级都不会指错）
set "SELFDIR=%~dp0"
if "%SELFDIR:~-1%"=="\" set "SELFDIR=%SELFDIR:~0,-1%"
set "ROOT="
for %%D in ("%SELFDIR%." "%SELFDIR%\.." "%SELFDIR%\..\..") do (
    if not defined ROOT if exist "%%~fD\.workbuddy\.wb-portable.marker" for %%I in ("%%~fD") do set "ROOT=%%~I"
)
if not defined ROOT for %%I in ("%SELFDIR%\..") do set "ROOT=%%~fI"
set "DRV=%ROOT:~0,2%"
set "T=%ROOT%\data\_trash"
set "SHORTS=_wt _ws _ol _wbtrash_del _pl0 _pl1 _pl2 _pl3 _pl4 _pl5 _pl6 _pl7 _pl8 _pl9"

echo.
echo   清理两类东西：
echo     1. data\_trash（回收暂存）
echo     2. 盘根下本工具自己造的短名目录（_wt / _ws / _ol / _pl0..9 等）
echo   过程：取回权限 -^> 改名到短名 -^> 删除。U 盘较慢，等窗口自己结束。
echo.

rem ---- 先判断有没有活要干，避免为了「本来就干净」弹一次 UAC ----
set "WORK=0"
if exist "%T%" set "WORK=1"
for %%N in (%SHORTS%) do if exist "%DRV%\%%N" set "WORK=1"
if "%WORK%"=="0" goto :nothing

net session >nul 2>nul
if errorlevel 1 goto :elevate

rem ---- 1. data\_trash ----
if not exist "%T%" goto :root_shorts
echo   正在删除 data\_trash ...
icacls "%T%" /reset /T /C /Q >nul 2>nul
takeown /f "%T%" /r /d y >nul 2>nul
rd /s /q "%T%" >nul 2>nul
rem 剩下就改名到盘根短名再删：路径超过 260 字符时 rd 会整段中断
if exist "%T%" move /y "%T%" "%DRV%\_wbtrash_del" >nul 2>nul
if exist "%T%" set "T=%DRV%\_wbtrash_del"

:root_shorts
rem 这些短名只有本项目会用，逐个清；不存在就自动跳过
for %%N in (%SHORTS%) do if exist "%DRV%\%%N" call :kill "%DRV%\%%N"

rem ---- 复查 ----
if exist "%T%" goto :remain
for %%N in (%SHORTS%) do if exist "%DRV%\%%N" goto :remain
echo   清理完成，没有剩余残留。
goto :end

:kill
echo   正在删除 %~1 ...
rem 先判联接：icacls /T 与 rd /s 都会顺着联接动到目标盘里的真实数据
fsutil reparsepoint query "%~1" >nul 2>nul
if not errorlevel 1 goto :kill_link
icacls "%~1" /reset /T /C /Q >nul 2>nul
takeown /f "%~1" /r /d y >nul 2>nul
rd /s /q "%~1" >nul 2>nul
exit /b 0

:kill_link
rd "%~1" >nul 2>nul
exit /b 0

:elevate
echo   需要管理员权限才能彻底删除，正在申请（会弹系统授权框，请点「是」）...
powershell -NoProfile -Command "Start-Process -FilePath cmd.exe -ArgumentList '/c','\"%~f0\"' -Verb RunAs" >nul 2>nul
echo   已交给管理员窗口处理，本窗口可以关掉。
goto :end

:remain
echo   仍有内容删不掉。多半是文件还被进程占着（比如 WorkBuddy 还在跑）。
echo   处理：完全退出 WorkBuddy（含任务栏图标）后重跑本脚本；
echo         仍不行就重启电脑后再跑（重启释放所有句柄）。
goto :end

:nothing
echo   没有需要清理的内容（data\_trash 与盘根短名目录都不存在）。

:end
echo.
pause
endlocal
exit /b 0
