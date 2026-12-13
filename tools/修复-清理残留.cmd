@echo off
setlocal EnableExtensions
chcp 936 >nul 2>nul
title WorkBuddy 便携版 - 清理残留

for %%I in ("%~dp0..") do set "ROOT=%%~fI"
set "DATA=%ROOT%\.workbuddy"

echo.
echo   清理上次崩溃留下的残留（不影响对话、记忆、登录态）
echo   ------------------------------------------------------------

rem 1) 只结束本盘上的实例
if exist "%ROOT%\bin\kill-portable.ps1" (
    "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\bin\kill-portable.ps1" -Root "%ROOT%" >nul 2>nul
) else (
    echo   [提示] 没有 kill-portable.ps1，跳过进程清理
)
echo   1/3 已结束本盘实例

rem 2) 安全数据锁（崩溃时 holder 进程已死，但文件还在，daemon 会一直等）
if exist "%DATA%\security" (
    for /r "%DATA%\security" %%F in (data.lock) do if exist "%%F" del /f /q "%%F" >nul 2>nul
    for /r "%DATA%\security" %%F in (data.lock.holder) do if exist "%%F" del /f /q "%%F" >nul 2>nul
)
echo   2/3 已清安全数据锁

rem 3) 崩溃转储（下次启动自动重建）。CodeCache 有 50MB，清了首启会慢几秒，
rem    所以本脚本不动它；确实要清就手动删 %DATA%\app\CodeCache。
rem    注意：%DATA%\app\cache 里是已下载的专家包，不是缓存，绝对不能删。
if exist "%DATA%\app\Crashpad" rd /s /q "%DATA%\app\Crashpad" >nul 2>nul
if exist "%ROOT%\AppData\WorkBuddy\Crashpad" rd /s /q "%ROOT%\AppData\WorkBuddy\Crashpad" >nul 2>nul
echo   3/3 已清缓存

echo.
echo   完成。现在双击根目录的 WorkBuddy.lnk。
echo   注意：同一个 Windows 用户下只能有一个 WorkBuddy 实例，
echo         如果托盘里还开着别的 WorkBuddy，请先退出。
echo.
pause
