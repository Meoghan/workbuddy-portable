@echo off
chcp 936 >nul 2>nul
setlocal EnableExtensions
for %%I in ("%~dp0..") do set "ROOT=%%~fI"
set "LAUNCHER=%ROOT%\启动器\启动 WorkBuddy.cmd"
if not exist "%LAUNCHER%" set "LAUNCHER=%ROOT%\启动 WorkBuddy.cmd"

echo ============================================================
echo   整理程序目录（把程序文件移入「程序」）
echo ============================================================
echo   程序根：%ROOT%
echo.
echo   运行前请先「完全退出 WorkBuddy」。
echo   有实例在跑时文件被占用，本工具会自动跳过、一个文件都不动。
echo.
echo   按任意键开始，Ctrl+C 取消...
pause >nul

if not exist "%LAUNCHER%" (
    echo   [X] 找不到启动器：%LAUNCHER%
    goto :end
)
call "%LAUNCHER%" --relocate

echo.
if exist "%ROOT%\程序\versions" (
    echo   完成。以后从根目录的 WorkBuddy.lnk 启动即可。
) else (
    echo   未完成：还有进程占用。彻底退出 WorkBuddy（含托盘）后重试。
)
:end
echo.
pause
