@echo off
chcp 936 >nul
setlocal enabledelayedexpansion
for %%I in ("%~dp0..") do set "ROOT=%%~fI"
set "DATA=%ROOT%\.workbuddy"
set "PKG=%DATA%\binaries\node\cli-connector-packages"
set "CACHE=%DATA%\binaries\node\cli-connector-cache"
set "NODEDIR="
set "QUIET="
if /i "%~1"=="--quiet" set "QUIET=1"

echo ============================================================
echo   连接器 CLI 依赖 体检
echo ============================================================
echo   程序根：%ROOT%
echo.

set "NODE="
for /d %%D in ("%DATA%\binaries\node\versions\*") do if exist "%%D\node.exe" set "NODE=%%D\node.exe"
if not defined NODE (
  echo [X] 找不到便携版 node.exe，无法运行连接器 CLI
  goto :end
)
for %%I in ("%NODE%") do set "NODEDIR=%%~dpI"
echo [OK] node：%NODE%

if not exist "%PKG%\tmeet.cmd" (
  echo [X] tmeet CLI 未安装
  echo     位置：%PKG%\tmeet.cmd
  echo.
  echo     修复办法（联网，U 盘上约 2-3 分钟，期间别关窗口）：
  echo       npm install -g @tencentcloud/tmeet --prefix "%PKG%"
  goto :end
)
echo [OK] tmeet.cmd 存在

set "PATH=%PKG%;%NODEDIR%;%PATH%"
set "TMPOUT=%ROOT%\data\temp\tmeet-ver.txt"
if not exist "%ROOT%\data\temp" mkdir "%ROOT%\data\temp" >nul 2>&1
call "%PKG%\tmeet.cmd" --version > "%TMPOUT%" 2>&1
set "VER="
if exist "%TMPOUT%" set /p VER=<"%TMPOUT%"
if defined VER (
  echo [OK] 版本：!VER!
) else (
  echo [!] tmeet --version 没有输出，依赖可能损坏
)
if exist "%TMPOUT%" del "%TMPOUT%" >nul 2>&1

if exist "%CACHE%\_cacache" (
  echo [OK] npm 缓存存在，万一重装可离线加速
) else (
  echo [!] npm 缓存缺失，重装需要全程联网
)

echo.
echo   结论：以上 [OK] 齐全时，点「腾讯会议」会直接进入授权，
echo         不会再出现「正在安装连接器依赖」。
:end
echo.
if defined QUIET exit /b 0
pause
