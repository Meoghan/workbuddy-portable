@echo off
setlocal EnableExtensions
chcp 936 >nul 2>nul
title WorkBuddy 便携环境自检
rem 程序根自适应：靠便携标记定位（tools\ 放在别处也不会指错）
set "SELFDIR=%~dp0"
if "%SELFDIR:~-1%"=="\" set "SELFDIR=%SELFDIR:~0,-1%"
set "ROOT="
for %%D in ("%SELFDIR%." "%SELFDIR%\.." "%SELFDIR%\..\..") do (
    if not defined ROOT if exist "%%~fD\.workbuddy\.wb-portable.marker" for %%I in ("%%~fD") do set "ROOT=%%~I"
)
if not defined ROOT for %%I in ("%SELFDIR%\..") do set "ROOT=%%~fI"
set "LOG=%ROOT%\logs\自检报告.txt"
if not exist "%ROOT%\logs" md "%ROOT%\logs" >nul 2>nul
set "DATA=%ROOT%\.workbuddy"
set /a BAD=0

rem 程序根自适应：优先 程序\versions（新布局），回退 根\versions（旧布局）
set "PROG=%ROOT%"
set "APPDIR="
for /f "delims=" %%D in ('dir /b /ad /o-d "%ROOT%\程序\versions" 2^>nul') do (
    if not defined APPDIR if exist "%ROOT%\程序\versions\%%D\WorkBuddy-app.exe" set "APPDIR=%ROOT%\程序\versions\%%D"
)
if defined APPDIR set "PROG=%ROOT%\程序"
if not defined APPDIR for /f "delims=" %%D in ('dir /b /ad /o-d "%ROOT%\versions" 2^>nul') do (
    if not defined APPDIR if exist "%ROOT%\versions\%%D\WorkBuddy-app.exe" set "APPDIR=%ROOT%\versions\%%D"
)

>"%LOG%" echo WorkBuddy 便携部署自检
>>"%LOG%" echo 时间: %DATE% %TIME%
>>"%LOG%" echo 位置: %ROOT%
>>"%LOG%" echo ------------------------------------------------------------

echo.
echo   WorkBuddy 便携部署自检
echo   %ROOT%
echo   ------------------------------------------------------------

set "LAUNCHER=%ROOT%\启动器\启动 WorkBuddy.cmd"
if not exist "%LAUNCHER%" set "LAUNCHER=%ROOT%\启动 WorkBuddy.cmd"
call :check "%LAUNCHER%"
rem 初始化入口：缺了这两个就没法接入程序本体，比任何脚本都重要
call :check "%ROOT%\首次使用.cmd"
call :check "%ROOT%\bin\init-portable.ps1"
call :check "%ROOT%\bin\link-app.ps1"
call :check "%ROOT%\bin\repair-runtime.ps1"
call :check "%ROOT%\bin\boot-prep.ps1"
call :check "%ROOT%\bin\prune-logs.py"
call :check "%ROOT%\bin\verify-layout.py"
call :check "%ROOT%\bin\version-info.py"
call :check "%ROOT%\tools\一键维护.cmd"
call :check "%ROOT%\tools\版本与升级.cmd"
rem 升级相关：activation.record 是主程序维护的「当前健康版本」，启动器选版靠它
call :check "%ROOT%\程序\activation.record"
set "UIPS=%ROOT%\启动器\WorkBuddy启动.ps1"
if exist "%UIPS%" (call :check "%UIPS%") else (
    echo   [WARN] 启动卡缺失，快捷方式会回退到 cmd 黑框
    >>"%LOG%" echo [WARN] 启动卡缺失
)
if not defined APPDIR (call :bad "versions\<版本>\WorkBuddy-app.exe") else (
    call :check "%APPDIR%\WorkBuddy-app.exe"
    call :check "%APPDIR%\resources\app.asar"
    call :check "%APPDIR%\resources\vendor"
)
call :check "%ROOT%\workspace"
call :runtime
call :wsconf
call :writeable
call :arch
call :state
goto :summary

:runtime
set "NODE="
set "PY="
set "GIT="
for /f "delims=" %%N in ('dir /b /ad /o-d "%DATA%\binaries\node\versions" 2^>nul') do (
    if not defined NODE if exist "%DATA%\binaries\node\versions\%%N\node.exe" set "NODE=%DATA%\binaries\node\versions\%%N\node.exe"
)
for /f "delims=" %%P in ('dir /b /ad /o-d "%DATA%\binaries\python\versions" 2^>nul') do (
    if not defined PY if exist "%DATA%\binaries\python\versions\%%P\python.exe" set "PY=%DATA%\binaries\python\versions\%%P\python.exe"
)
for /f "delims=" %%G in ('dir /b /ad /o-d "%DATA%\binaries\PortableGit\versions" 2^>nul') do (
    if not defined GIT if exist "%DATA%\binaries\PortableGit\versions\%%G\cmd\git.exe" set "GIT=%DATA%\binaries\PortableGit\versions\%%G\cmd\git.exe"
)
call :probe "%NODE%" "-e 0" node
call :probe "%PY%" -V python
call :probe "%GIT%" --version git
exit /b 0

:probe
if "%~1"=="" (
    call :bad "运行时 %~3 缺失"
    exit /b 0
)
"%~1" %~2 >nul 2>nul
if errorlevel 1 (call :bad "运行时 %~3 打不开：%~1") else (
    echo   [OK]   %~3 %~1
    >>"%LOG%" echo [OK]   %~3 %~1
)
exit /b 0

:check
if exist "%~1" (
    echo   [OK]   %~1
    >>"%LOG%" echo [OK]   %~1
    exit /b 0
)
echo   [FAIL] %~1
>>"%LOG%" echo [FAIL] %~1
set /a BAD+=1
exit /b 0

:bad
echo   [FAIL] %~1
>>"%LOG%" echo [FAIL] %~1
set /a BAD+=1
exit /b 0

:wsconf
if not exist "%DATA%\app\app-config.json" (
    echo   [WARN] 未找到 app-config.json，首次启动会自动生成
    >>"%LOG%" echo [WARN] 未找到 app-config.json
    exit /b 0
)
rem JSON 里路径是双反斜杠，findstr /c: 会把两个折成一个，改用盘符判断更可靠
findstr /c:"%ROOT:~0,2%" "%DATA%\app\app-config.json" >nul 2>nul
if errorlevel 1 (
    echo   [WARN] 工作区可能还指向别的盘，启动器会自动纠正
    >>"%LOG%" echo [WARN] 工作区未指向本盘
    exit /b 0
)
echo   [OK]   工作区指向本盘
>>"%LOG%" echo [OK]   工作区指向本盘
exit /b 0

:writeable
>"%ROOT%\.wb_write_test" echo test
if exist "%ROOT%\.wb_write_test" (
    del /q "%ROOT%\.wb_write_test" >nul 2>nul
    echo   [OK]   根目录可写
    >>"%LOG%" echo [OK]   根目录可写
    exit /b 0
)
echo   [FAIL] 根目录不可写（写保护或脱盘）
>>"%LOG%" echo [FAIL] 根目录不可写
set /a BAD+=1
exit /b 0

:arch
if /i "%PROCESSOR_ARCHITECTURE%"=="AMD64" (
    echo   [OK]   x64 架构
    >>"%LOG%" echo [OK]   x64 架构
    exit /b 0
)
echo   [WARN] 当前架构 %PROCESSOR_ARCHITECTURE%，本套件为 x64
>>"%LOG%" echo [WARN] 架构 %PROCESSOR_ARCHITECTURE%
exit /b 0

:state
if exist "%USERPROFILE%\.workbuddy" (
    echo   [INFO] C 盘存在 .workbuddy，保留不动；本实例只用 U 盘 %DATA%
    >>"%LOG%" echo [INFO] C 盘存在 .workbuddy，本实例只用 U 盘
) else (
    echo   [OK]   C 盘无 .workbuddy，状态全部在 U 盘
    >>"%LOG%" echo [OK]   C 盘无 .workbuddy
)
exit /b 0

:summary
echo   ------------------------------------------------------------
if "%BAD%"=="0" (
    echo   结论：通过。双击根目录的 WorkBuddy.lnk 即可。
    >>"%LOG%" echo 结论：通过
) else (
    echo   结论：%BAD% 项异常，看上面 FAIL 行。
    >>"%LOG%" echo 结论：%BAD% 项异常
)
>>"%LOG%" echo 报告: %LOG%
>>"%LOG%" echo ------------------------------------------------------------
echo   报告：%LOG%
echo.
pause
exit /b 0
