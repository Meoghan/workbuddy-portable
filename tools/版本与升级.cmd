@echo off
setlocal EnableExtensions
chcp 936 >nul 2>nul
title WorkBuddy 便携版 - 版本与升级

rem 程序根自适应：靠便携标记定位，tools 放在哪一级都不会指错
for %%I in ("%~dp0..") do set "ROOT=%%~fI"
if not exist "%ROOT%\.workbuddy\.wb-portable.marker" for %%I in ("%~dp0..\..") do if exist "%%~fI\.workbuddy\.wb-portable.marker" set "ROOT=%%~fI"
set "BINDIR=%ROOT%\bin"
if not exist "%BINDIR%" for %%I in ("%ROOT%\..\bin") do set "BINDIR=%%~fI"

set "PY="
for %%D in ("%ROOT%\.workbuddy\binaries\python\versions") do if exist "%%~fD" for /f "delims=" %%V in ('dir /b /ad /o-d "%%~fD" 2^>nul') do if not defined PY if exist "%%~fD\%%V\python.exe" set "PY=%%~fD\%%V\python.exe"

if not defined PY (
    echo.
    echo   [错误] 找不到便携 python，无法体检。
    echo          看 docs\使用说明.txt 第六节，或跑 tools\U盘自检.cmd 定位。
    echo.
    pause
    exit /b 1
)

echo.
echo   ============================================================
echo    版本与升级体检
echo   ============================================================
echo.
"%PY%" "%BINDIR%\version-info.py"
echo.
echo   ------------------------------------------------------------
echo   [说明] 自动更新是开着的，每小时检查一次 www.workbuddy.cn。
echo          服务器返回 204 = 已是最新，返回 200 才会下载新版本。
echo.
echo          升级是「后台预解压」，不需要管理员权限，不会弹 UAC。
echo          新版本会并存到 程序\versions\ 下，旧版本不会自动删。
echo          每个版本约 1.2GB / 7500 个文件。
echo.
echo          升级期间：不能拔盘、不能强制关机、不要点「退出」。
echo          正常耗时 10-20 分钟（U 盘写 3.5 MB/s、小文件 11.9 个/秒）。
echo          中途断了不会坏：残留目录会被主程序识别并重新解压。
echo   ------------------------------------------------------------
echo.
set "ANS="
set /p "ANS=  要清理旧版本吗（保留当前版 + 最近 1 个旧版）？输入 y 回车执行，直接回车跳过: "
if /i not "%ANS%"=="y" goto :done

echo.
"%PY%" "%BINDIR%\version-info.py" --clean --keep 1
echo.
echo   旧版本已移入 data\_trash。要真正腾出空间，再跑：
echo     tools\清理残留.cmd    （会申请一次管理员）
echo.

:done
echo.
pause
