@echo off
chcp 936 >nul
setlocal enabledelayedexpansion
for %%I in ("%~dp0..") do set "ROOT=%%~fI"
set "LAUNCH=%ROOT%\启动器"
set "PS=%LAUNCH%\WorkBuddy启动.ps1"
set "OFF=%LAUNCH%\WorkBuddy启动.ps1.off"

echo ============================================================
echo   启动方式切换
echo ============================================================
echo   当前：
if exist "%PS%"  (echo     1 图形启动卡（无黑框，推荐）) else (echo     2 命令行黑框（诊断用）)
echo.
echo   1 = 图形启动卡  2 = 命令行黑框
set "C=1"
set /p "C=选择 [1]: "
if "%C%"=="" set "C=1"

if "%C%"=="1" (
    if exist "%OFF%" ren "%OFF%" "WorkBuddy启动.ps1"
    echo   已切到图形启动卡
) else (
    if exist "%PS%" ren "%PS%" "WorkBuddy启动.ps1.off"
    echo   已切到命令行黑框
)

echo.
echo   正在重建快捷方式...
python "%ROOT%\bin\make-lnk-com.py"
if errorlevel 1 (
    echo   [X] 重建失败，请检查 Python 是否可用
    goto :end
)
echo.
echo   完成。双击根目录 WorkBuddy.lnk 验证。
:end
echo.
pause
