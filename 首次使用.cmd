@echo off
setlocal EnableExtensions EnableDelayedExpansion
chcp 936 >nul 2>nul
title WorkBuddy 便携版 · 首次使用

rem ============================================================================
rem  首次使用.cmd -- 任何人都从这一个入口开始
rem
rem  它做四件事，全部可重复执行（幂等）：
rem    1. 初始化身份：随机生成本盘的 device-id，不携带任何人的固定 ID
rem    2. 建运行时骨架：程序 / data / logs / workspace / AppData / localdata
rem    3. 接入官方程序：本机已装 WorkBuddy 就自动复制进 程序\，
rem       没装就提示去官网装一次（本仓库不含 1.4 GB 程序本体）
rem    4. 创建根目录快捷方式 WorkBuddy.lnk（绝对路径，所以必须现场生成）
rem
rem  编码纪律：本文件是 GBK + CRLF。改的时候别存成 UTF-8 无 BOM。
rem ============================================================================

rem ---------- 定位根：本文件在根目录；也支持被放在子目录时上溯标记 ----------
set "SELFDIR=%~dp0"
if "%SELFDIR:~-1%"=="\" set "SELFDIR=%SELFDIR:~0,-1%"
set "ROOT="
for %%D in ("%SELFDIR%." "%SELFDIR%\.." "%SELFDIR%\..\..") do (
    if not defined ROOT if exist "%%~fD\启动器\启动 WorkBuddy.cmd" for %%I in ("%%~fD") do set "ROOT=%%~fI"
)
if not defined ROOT set "ROOT=%SELFDIR%"
cd /d "%ROOT%"

set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "BINDIR=%ROOT%\bin"

echo.
echo   ============================================================
echo    WorkBuddy 便携版 · 首次使用 / 一键部署
echo   ============================================================
echo    位置：%ROOT%
echo.

if not exist "%BINDIR%\init-portable.ps1" goto :err_bin
if not exist "%BINDIR%\link-app.ps1"     goto :err_bin

rem ---------- 1+2. 初始化身份与骨架 ----------
echo   [1/4] 初始化设备身份与目录骨架...
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\init-portable.ps1" -Root "%ROOT%"
if errorlevel 1 goto :err_init

rem ---------- 3. 接入官方程序 ----------
echo.
echo   [2/4] 检查官方程序...

rem 已经接入就直接跳过，不再跑一遍探测（省 1-2 秒，也避免误改）
set "HASAPP="
for /d %%V in ("%ROOT%\程序\versions\*") do (
    if not defined HASAPP if exist "%%~fV\WorkBuddy-app.exe" set "HASAPP=%%~nxV"
)
if defined HASAPP goto :app_ok

"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\link-app.ps1" -Root "%ROOT%" -Mode copy
echo.
set "HASAPP="
for /d %%V in ("%ROOT%\程序\versions\*") do (
    if not defined HASAPP if exist "%%~fV\WorkBuddy-app.exe" set "HASAPP=%%~nxV"
)
if not defined HASAPP goto :app_missing

:app_ok
echo         程序已就绪：版本 !HASAPP!

rem ---------- 3. 接通运行时 ----------
rem 官方的 python / PortableGit 放在版本目录的 resources\vendor 下，原本由主程序
rem 首次启动时建联接。这里提前建好，让 tools 里的体检/维护脚本接入后立即可用。
echo.
echo   [3/4] 接通运行时（python / git）...
if not exist "%BINDIR%\prepare-runtime.ps1" (
    echo         [提示] bin\prepare-runtime.ps1 缺失，跳过（不影响启动）
) else (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\prepare-runtime.ps1" -Root "%ROOT%"
)

rem ---------- 4. 快捷方式 ----------
:mklnk
echo.
echo   [4/4] 创建快捷方式...
rem 用 bin\make-lnk-com.py 而不是 PowerShell 的 WScript.Shell：
rem 不少机器的安全策略会拦截 PowerShell 的 COM 实例化（WScript.Shell /
rem New-Object -ComObject）。Python 是独立进程，直接调 ole32.CoCreateInstance
rem + IShellLinkW 不受该策略影响，且生成的是带完整 IDList 的原生 lnk
rem （双击一定能被 Explorer 解析）。
set "PY="
if exist "%ROOT%\.workbuddy\binaries\python\versions\current" for /f "usebackq delims=" %%V in ("%ROOT%\.workbuddy\binaries\python\versions\current") do if exist "%ROOT%\.workbuddy\binaries\python\versions\%%V\python.exe" set "PY=%ROOT%\.workbuddy\binaries\python\versions\%%V\python.exe"
if not defined PY for /f "delims=" %%N in ('dir /b /ad /o-d "%ROOT%\.workbuddy\binaries\python\versions" 2^>nul') do if not defined PY if exist "%ROOT%\.workbuddy\binaries\python\versions\%%N\python.exe" set "PY=%ROOT%\.workbuddy\binaries\python\versions\%%N\python.exe"
rem 兜底：系统 PATH 里的 python
if not defined PY for %%P in (python.exe) do if exist "%%~$PATH:P" set "PY=%%~$PATH:P"

if not defined PY goto :lnk_no_py
if not exist "%BINDIR%\make-lnk-com.py" goto :lnk_no_py
"%PY%" "%BINDIR%\make-lnk-com.py"
goto :done

:lnk_no_py
echo         未能创建快捷方式（缺 python 或缺 bin\make-lnk-com.py）
echo         不影响使用，直接双击：启动器\启动 WorkBuddy.cmd
goto :done

:app_missing
echo.
echo   ------------------------------------------------------------
echo    [下一步] 还没有 WorkBuddy 程序本体
echo   ------------------------------------------------------------
echo     本仓库只含便携外壳，不含官方程序（约 1.4 GB）。
echo     请按顺序做一次：
echo       1) 打开 https://www.workbuddy.cn 下载 Windows 版并安装
echo       2) 安装完成后，重新双击本文件「首次使用.cmd」
echo.
echo     已经有一份程序目录（比如从别的盘拷来的），可以直接指定：
echo       powershell -ExecutionPolicy Bypass -File "%BINDIR%\link-app.ps1" -Root "%ROOT%" -Source "D:\路径\WorkBuddy"
echo   ------------------------------------------------------------
goto :done

:done
echo.
echo   ============================================================
if defined HASAPP (
    echo    完成。双击根目录的 WorkBuddy.lnk 即可启动。
) else (
    echo    初始化已完成。装好官方程序后再双击一次本文件。
)
echo   ============================================================
echo.
choice /c YN /n /t 60 /d N /m "  现在就启动 WorkBuddy 吗？(Y=启动 / N=退出，60 秒后自动退出)"
if errorlevel 2 goto :fin
start "" "%ROOT%\启动器\启动 WorkBuddy.cmd"
:fin
endlocal
exit /b 0

:err_bin
echo.
echo   [错误] bin 目录不完整，缺少 init-portable.ps1 或 link-app.ps1
echo   [处理] 请重新完整解压本仓库（不要只拷部分文件）。
echo.
pause
endlocal
exit /b 1

:err_init
echo.
echo   [错误] 初始化失败。
echo   [处理] 常见原因：目录只读 / 安全软件拦截脚本执行。
echo          可尝试右键「以管理员身份运行」，或把目录加入杀软排除。
echo.
pause
endlocal
exit /b 1
