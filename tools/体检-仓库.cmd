@echo off
setlocal EnableExtensions
chcp 936 >nul 2>nul
title WorkBuddy 仓库自检

rem ============================================================================
rem  体检-仓库.cmd -- 给改脚本的人用的：提交前跑一次，退出码 0 再 push
rem
rem  它不体检运行环境（那是 U盘自检.cmd 的事），只体检「代码本身」：
rem    · .cmd/.ps1 是不是 GBK+CRLF
rem    · .py 能不能过语法
rem    · 有没有人又用 dir /o-n 选版本（字符串降序会选错版本）
rem    · 附属文件清单三处是否还一致
rem    · 有没有把姓名/学号/主机名/写死 GUID 带进公开仓库
rem ============================================================================

set "SELFDIR=%~dp0"
if "%SELFDIR:~-1%"=="\" set "SELFDIR=%SELFDIR:~0,-1%"
set "ROOT="
for %%D in ("%SELFDIR%." "%SELFDIR%\.." "%SELFDIR%\..\..") do (
    if not defined ROOT if exist "%%~fD\.workbuddy\.wb-portable.marker" for %%I in ("%%~fD") do set "ROOT=%%~I"
)
if not defined ROOT for %%I in ("%SELFDIR%\..") do set "ROOT=%%~fI"
set "DATA=%ROOT%\.workbuddy"

set "PY="
if exist "%DATA%\binaries\python\versions\current" for /f "usebackq delims=" %%V in ("%DATA%\binaries\python\versions\current") do if exist "%DATA%\binaries\python\versions\%%V\python.exe" set "PY=%DATA%\binaries\python\versions\%%V\python.exe"
if not defined PY for /f "delims=" %%P in ('dir /b /ad /o-d "%DATA%\binaries\python\versions" 2^>nul') do (
    if not defined PY if exist "%DATA%\binaries\python\versions\%%P\python.exe" set "PY=%DATA%\binaries\python\versions\%%P\python.exe"
)
if not defined PY for %%P in (python.exe) do if exist "%%~$PATH:P" set "PY=%%~$PATH:P"
if not defined PY (
    echo.
    echo   [错误] 找不到 python。先跑一次「首次使用.cmd」接通运行时。
    echo.
    pause
    endlocal
    exit /b 1
)

"%PY%" "%ROOT%\bin\lint-repo.py"
set "RC=%ERRORLEVEL%"

echo.
if "%RC%"=="0" (
    echo   仓库自检通过，可以提交。
) else (
    echo   仓库自检有失败项，按上面 FAIL 行逐条改，改完再跑一次。
)
echo.
pause
endlocal
exit /b %RC%
