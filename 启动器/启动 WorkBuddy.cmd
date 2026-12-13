@echo off
setlocal EnableExtensions EnableDelayedExpansion
chcp 936 >nul 2>nul
title WorkBuddy 便携启动器

rem ============================================================================
rem  U 盘便携版启动器（机房全新环境可用）
rem
rem  四条硬规则：
rem   1. 配置根只指向本盘（WORKBUDDY_CONFIG_DIR），不写 C 盘
rem      —— 换机器、换用户名、换盘符都不会读到别人的空配置
rem   2. 启动前只清掉本盘自己的实例；主机版（别的目录）不动，可以双开
rem      —— 单实例锁按 --user-data-dir 区分，本地探测端口 18488/18489/18490 自动回退
rem   3. 启动前只预热 node/python/git 三个可执行文件本身
rem      —— 早先这里还会 copy 一遍 175MB 的 app.asar，实测 35 秒，占启动耗时八成，已删
rem   4. 启动后看守渲染进程：首次冷启动若超时，自动重启一次（此时已热，20 秒内起来）
rem
rem  启动耗时预算（2026-12-11 实测，U 盘，已热）：
rem    启动卡出图   约 1.0 秒
rem    boot-prep    约 0.4 秒（闸门命中）/ 约 1.2 秒（首跑或换机）
rem    资源预热      约 0.1 秒
rem    主程序就绪    10-60 秒（受 U 盘随机读限制，启动器这边无法再压）
rem
rem  参数：--print 只打印环境 / --prepare 只检测预热 / --no-kill 不清进程
rem        --kill-all 连主机版一起清 / --repair 强制跑全量自愈（忽略闸门）
rem ============================================================================

rem ---------- 程序根：启动器可能在根目录，也可能在「启动器」子目录 ----------
rem 自适应判定：用便携标记（.workbuddy\.wb-portable.marker）定位程序根，
rem 不再依赖「根目录有没有 versions」—— 程序文件收进 程序\ 之后依然正确。
set "SELFDIR=%~dp0"
if "%SELFDIR:~-1%"=="\" set "SELFDIR=%SELFDIR:~0,-1%"
set "ROOT="
for %%D in ("%SELFDIR%." "%SELFDIR%\.." "%SELFDIR%\..\..") do (
    if not defined ROOT if exist "%%~fD\.workbuddy\.wb-portable.marker" for %%I in ("%%~fD") do set "ROOT=%%~fI"
)
if not defined ROOT set "ROOT=%SELFDIR%"
set "DATA=%ROOT%\.workbuddy"
set "PROFILE=%ROOT%\AppData\WorkBuddy"
rem ---------- 程序根下的 bin 目录：扁平化前是 app\bin，扁平化后是 <根>\bin ----------
rem 扁平化中途两种布局会同时存在，这里自适应，避免误报「kill-portable.ps1 缺失」。
set "BINDIR=%ROOT%\bin"
if not exist "%BINDIR%\kill-portable.ps1" if exist "%ROOT%\..\bin\kill-portable.ps1" for %%I in ("%ROOT%\..\bin") do set "BINDIR=%%~fI"
set "LOGDIR=%DATA%\logs"
set "LOG=%ROOT%\logs\启动日志.txt"
set "REPORT=%ROOT%\logs\启动自检.txt"
if not exist "%ROOT%\logs" md "%ROOT%\logs" >nul 2>nul
set "MARKER=.wb-portable.marker"
rem ---------- 便携 git：直接用 U 盘自带的 PortableGit，不依赖宿主是否装 git ----------
set "GITVER="
if exist "%DATA%\binaries\PortableGit\versions\current" set /p GITVER=<"%DATA%\binaries\PortableGit\versions\current"
if defined GITVER if exist "%DATA%\binaries\PortableGit\versions\%GITVER%\bin\bash.exe" set "CODEBUDDY_CODE_GIT_BASH_PATH=%DATA%\binaries\PortableGit\versions\%GITVER%\bin\bash.exe"
set "KILL=1"

rem ---------- 0. 根目录残留清理已移除 ----------
rem 旧逻辑会在「启动器位于 app\」时删掉 <盘根>\启动 WorkBuddy.cmd，
rem 导致快捷方式永久指向不存在的文件（双击没反应）。已彻底移除。

:args
if "%~1"=="" goto :args_done
if /i "%~1"=="--print"   set "PRINTONLY=1"
if /i "%~1"=="--prepare" set "PREPAREONLY=1"
if /i "%~1"=="--no-kill" set "KILL=0"
if /i "%~1"=="--kill-all" set "KILLALL=1"
if /i "%~1"=="--relocate" set "RELOCATEONLY=1"
if /i "%~1"=="--repair"   set "PREPONLYFORCE=1"
shift
goto :args

:args_done
set "KILLARGS="
if "%KILLALL%"=="1" set "KILLARGS=-All"

rem ---------- 程序根 PROG：installRoot 由 execPath 上两级名是否为 versions 推导 ----------
rem 程序文件收进 程序\ 后，主程序自己把 程序\ 当成安装根，8 个探测文件自动跟着走。
set "PROG=%ROOT%"
set "APPDIR="
set "VERSDIR="
if exist "%ROOT%\程序\versions" set "VERSDIR=%ROOT%\程序\versions"
if not defined VERSDIR if exist "%ROOT%\versions" set "VERSDIR=%ROOT%\versions"
if not defined VERSDIR goto :pick_done

rem ---------- 选版本（决定 APPDIR，进而决定 PROG）----------
rem 两条依据，顺序不能反：
rem   ① activation.record 第 4 行 = 主程序自己维护的「当前健康版本」。
rem      升级成功后它改写成新版本，回滚时改回旧版本 —— 跟着它不会选错，
rem      也不会在用户手动降级后又自作聪明跑回新版。
rem   ② 该文件缺失/内容无效时，枚举 versions\* 按「主.次.修订」数值取最大。
rem 绝对不能用 dir /o-n 排序：那是字符串降序，10.0.0 会排在 9.9.9 后面
rem （字符 1 < 9），到 10.x 就静默跑回旧版。2026-12-11 用 10.0.0/9.9.9 实测复现过。
rem   ③ 没有 WorkBuddy-app.exe 的目录一律跳过（解压中断的残留），不选它。
set "RECORD=%ROOT%\程序\activation.record"
if not exist "%RECORD%" set "RECORD=%ROOT%\activation.record"
if exist "%RECORD%" for /f "usebackq skip=3 delims=" %%V in ("%RECORD%") do if not defined APPDIR if exist "%VERSDIR%\%%V\WorkBuddy-app.exe" set "APPDIR=%VERSDIR%\%%V"
if not defined APPDIR for /f "delims=" %%D in ('dir /b /ad "%VERSDIR%" 2^>nul') do call :maxver "%%D"
if not defined APPDIR if defined BESTV set "APPDIR=%VERSDIR%\%BESTV%"
:pick_done
if defined APPDIR if /i "%VERSDIR%"=="%ROOT%\程序\versions" set "PROG=%ROOT%\程序"
rem 没选出版本 = 程序本体没接入。--print / --prepare / --relocate 是诊断模式，
rem 不算错误，照旧往下走；真正的启动路径才引导用户去初始化。
if not defined APPDIR if not defined PRINTONLY if not defined PREPAREONLY if not defined RELOCATEONLY goto :noapp
if not defined PRINTONLY if not defined PREPAREONLY if "%PROG%"=="%ROOT%" if exist "%ROOT%\versions" call :relocate

if defined RELOCATEONLY (
    echo   位置：%ROOT%
    echo   程序：%PROG%
    if defined APPDIR (echo   版本：%APPDIR%) else (echo   [警告] 仍未找到 WorkBuddy-app.exe)
    exit /b 0
)

if not exist "%DATA%" md "%DATA%" >nul 2>nul
rem 标记文件只在内容不符时才写：U 盘写一次约 217ms，读一次约 1ms。
set "CURM="
if exist "%DATA%\%MARKER%" for /f "usebackq delims=" %%V in ("%DATA%\%MARKER%") do set "CURM=%%V"
if /i not "%CURM%"=="%ROOT%" if exist "%DATA%\" >"%DATA%\%MARKER%" echo %ROOT%
if not exist "%PROFILE%" md "%PROFILE%" >nul 2>nul
if not exist "%ROOT%\data\temp" md "%ROOT%\data\temp" >nul 2>nul

rem ---------- 配置根：只认本盘 ----------
set "WORKBUDDY_CONFIG_DIR=%DATA%"
set "WORKBUDDY_DATA_FOLDER_NAME=.workbuddy"

rem ---------- 设备身份：本盘自持，不写死任何人的 ID ----------
rem 这块盘的身份存在 .workbuddy\device-id。第一次启动时由 bin\init-portable.ps1
rem 生成一个随机 GUID 写进去，之后每次启动只读文件（一次 stat + 一次读，约 1ms）。
rem 为什么钉死：应用默认会把 device-id 改写成当前机器的 MachineGuid，换机器就等于
rem   换设备 —— 服务端视为新设备，表现为每次都要重新登录、历史会话不显示。
rem   用 WORKBUDDY_DEVICE_ID 把身份钉在本盘就稳定了。
rem 为什么不写常量：本项目开源分发，写死就意味着所有人共用同一个设备 ID，
rem   会和作者、和其他使用者的设备记录互相覆盖。
rem 另一处：服务端「设备」认的是 machineId，默认取自主机 MachineGuid，同样覆盖
rem   （官方 asar 的 resolveHostMachineId() 里环境变量优先于 MachineGuid）。
set "WB_DEVID="
if not exist "%DATA%\device-id" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\init-portable.ps1" -Root "%ROOT%" -Identity -Quiet >nul 2>nul
if exist "%DATA%\device-id" for /f "usebackq delims=" %%V in ("%DATA%\device-id") do set "WB_DEVID=%%V"
rem 只有拿到合法身份才覆盖；拿不到就让应用用自己的 MachineGuid（能跑，只是不跨机稳定）
rem ---------- host_lock：0 = 不钉死身份，跟随主机 MachineGuid ----------
rem 默认 1（钉在盘上）。设 0 时不注入这两个变量，应用自行取主机 MachineGuid，
rem 效果为「换机即视为新设备」—— 留给「这块盘只在一台机器上用」的少数场景。
set "HOSTLOCK=1"
if exist "%DATA%\portable.conf" for /f "usebackq tokens=1,* delims==" %%A in ("%DATA%\portable.conf") do if /i "%%A"=="host_lock" if not "%%B"=="" set "HOSTLOCK=%%B"
if defined WB_DEVID if not "%HOSTLOCK%"=="0" set "WORKBUDDY_DEVICE_ID=%WB_DEVID%"
if defined WB_DEVID if not "%HOSTLOCK%"=="0" set "CLIENT_INFO_MACHINE_ID=%WB_DEVID%"
rem ---------- 设备显示名：手机端设备列表里看到的名字 ----------
rem 不设就上报主机名，手机上分不清哪台是本盘。默认值通用，用户可在
rem .workbuddy\portable.conf 里改 device_name（多块盘建议各改一个）。
set "WB_DEVICE_NAME=WorkBuddy 便携版"
if exist "%DATA%\portable.conf" for /f "usebackq tokens=1,* delims==" %%A in ("%DATA%\portable.conf") do if /i "%%A"=="device_name" if not "%%B"=="" set "WB_DEVICE_NAME=%%B"
set "WORKBUDDY_OHOS_DEVICE_NAME=%WB_DEVICE_NAME%"

set "ELECTRON_RUN_AS_NODE="
rem ---------- TEMP：默认指本盘，可切本机临时目录 ----------
rem 指本盘换来「零 C 盘残留」；代价是所有子进程的临时文件都落在 3.5 MB/s 的慢盘上，
rem npm 解包连接器依赖时尤其明显（正是前端 26 秒 cancel 的放大器）。
rem 想让装依赖快一点，在 portable.conf 里加一行：temp_scope=local
set "TEMPSCOPE=portable"
if exist "%DATA%\portable.conf" for /f "usebackq tokens=1,* delims==" %%A in ("%DATA%\portable.conf") do if /i "%%A"=="temp_scope" if not "%%B"=="" set "TEMPSCOPE=%%B"
set "TEMP=%ROOT%\data\temp"
if /i "%TEMPSCOPE%"=="local" if defined LOCALAPPDATA (
    if not exist "%LOCALAPPDATA%\Temp\wb-portable" md "%LOCALAPPDATA%\Temp\wb-portable" >nul 2>nul
    set "TEMP=%LOCALAPPDATA%\Temp\wb-portable"
)
set "TMP=%TEMP%"
set "MODE=env"

rem ---------- 系统代理：只在「简单的 host:port」时注入，PAC/分协议一律直连 ----------
set "HTTP_PROXY="
set "HTTPS_PROXY="
set "ALL_PROXY="
set "NO_PROXY="
set "PEN="
set "PSRV="
for /f "tokens=2,*" %%A in ('reg query "HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings" /v ProxyEnable 2^>nul ^| findstr /i /c:"ProxyEnable"') do set "PEN=%%B"
for /f "tokens=2,*" %%A in ('reg query "HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings" /v ProxyServer 2^>nul ^| findstr /i /c:"ProxyServer"') do set "PSRV=%%B"
set "PROXYNOTE="
if /i "%PEN%"=="0x1" (
    if not defined PSRV (
        set "PROXYNOTE=系统代理已开但无地址，按直连"
    ) else (
        echo %PSRV% | findstr /c:"=" >nul 2>nul
        if errorlevel 1 (
            set "HTTP_PROXY=http://%PSRV%"
            set "HTTPS_PROXY=http://%PSRV%"
            set "NO_PROXY=127.0.0.1,localhost,::1"
            set "PROXYNOTE=已同步系统代理 %PSRV%"
        ) else (
            set "PROXYNOTE=系统代理为分协议/PAC 形式，按直连（不通再手工设 HTTP_PROXY）"
        )
    )
)

echo.
if defined WB_UI echo [UI] meta;%ROOT%;%APPDIR%
if defined WB_UI echo [UI] stage;1;准备运行时
echo   ------------------------------------------------------------
echo   位置：%ROOT%
if defined APPDIR (echo   程序：%APPDIR%) else (echo   程序：未找到)
echo   数据：%DATA%
echo   模式：便携（配置根固定在 U 盘，不写 C 盘）
if defined PROXYNOTE echo   代理：%PROXYNOTE%
echo.

if defined PRINTONLY (
    echo   DATA=%DATA%
    echo   DOT=%USERPROFILE%\.workbuddy
    echo   PROFILE=%PROFILE%
    echo   TEMP=%TEMP%
    echo   MODE=%MODE%
    echo   CONFIG=%WORKBUDDY_CONFIG_DIR%
    echo   DEVICE_ID=%WORKBUDDY_DEVICE_ID%
    echo   MACHINE_ID=%CLIENT_INFO_MACHINE_ID%
    echo   DEVICE_NAME=%WB_DEVICE_NAME%
    echo   EDGE_NAME=%WORKBUDDY_OHOS_DEVICE_NAME%
    echo   KILL=%KILL% KILLARGS=%KILLARGS%
    echo   GIT_BASH=%CODEBUDDY_CODE_GIT_BASH_PATH%
    if exist "%USERPROFILE%\.workbuddy" (echo   C盘 .workbuddy：存在，保留不动，本实例不使用) else (echo   C盘 .workbuddy：不存在)
    if defined HTTP_PROXY (echo   HTTP_PROXY=%HTTP_PROXY%) else (echo   HTTP_PROXY=未设置)
    exit /b 0
)

if not exist "%ROOT%\workspace" md "%ROOT%\workspace" >nul 2>nul
if not exist "%LOGDIR%" md "%LOGDIR%" >nul 2>nul

rem ---------- 1. 启动前准备：一个 PowerShell 进程做完四件事 ----------
rem 原来是四次独立的 powershell -File，串行跑：
rem   kill-portable（清本盘实例）→ repair-runtime（自愈）
rem   → portable-local（目录联接）→ portable-session（cookie 密钥）
rem 每次 powershell 冷启动约 450ms，四次光是进程开销就 1.8 秒；更贵的是脚本自身：
rem repair 递归扫 binaries 要 4.9 秒，portable-local 要 2.6 秒（里面还套了两次 cmd.exe）。
rem 合并成 bin\boot-prep.ps1，并带两道闸门：
rem   指纹未变（同一台机器 + 同一盘符 + device-id 正确）→ 跳过 repair 与密钥重封装
rem   两条目录联接已指向本盘                          → 跳过 portable-local
rem 闸门命中约 0.4 秒；未命中退回原来的全量自愈，和以前一样慢，但只慢第一次。
rem
rem 只清本盘实例：kill-portable 按可执行文件路径前缀判定，主机版一律保留（双开基础）。
rem 需要连主机版一起清（排查单实例锁 / 端口冲突）时加参数 --kill-all。
set "PREPARG="
if "%KILL%"=="0" set "PREPARG=%PREPARG% -NoKill"
if "%KILLALL%"=="1" set "PREPARG=%PREPARG% -All"
if defined PREPONLYFORCE set "PREPARG=%PREPARG% -Force"
if exist "%BINDIR%\boot-prep.ps1" (
    echo   正在准备运行时（清进程 / 自愈 / 挂接数据目录）...
    "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\boot-prep.ps1" -Root "%ROOT%" %PREPARG% >"%ROOT%\data\prep.log" 2>&1
) else (
    echo   [提示] bin\boot-prep.ps1 缺失，退回逐个调用（慢但可用）
    if not "%KILL%"=="0" if exist "%BINDIR%\kill-portable.ps1" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\kill-portable.ps1" -Root "%ROOT%" %KILLARGS%
    if exist "%BINDIR%\repair-runtime.ps1" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\repair-runtime.ps1" -Root "%ROOT%" >"%ROOT%\data\repair.log" 2>&1
    if exist "%BINDIR%\portable-local.ps1" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\portable-local.ps1" -Root "%ROOT%" >"%ROOT%\data\portable-local-run.log" 2>&1
    if exist "%BINDIR%\portable-session.ps1" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\portable-session.ps1" >"%ROOT%\data\session-rewrap.log" 2>&1
)

rem ---------- 1.5 布局迁移已永久停用 ----------
rem 2026-12-09 那次 relayout 把 extensions/plugins 里的绝对路径写坏成
rem 变成了 <盘>:/app/...（少了根目录名），daemon 校验 "outside the store" 后直接退出，
rem 界面全白。脚本已改名 .disabled，启动器这里也彻底不再调用。

rem ---------- 2. 日志轮转（本次日志从零开始，看守才好判读） ----------
call :rotate
set /a DCNT=0
for /f "delims=" %%D in ('dir /b /ad /o-n "%LOGDIR%\20*" 2^>nul') do (
    set /a DCNT+=1
    if !DCNT! GTR 3 rd /s /q "%LOGDIR%\%%D" >nul 2>nul
)

rem ---------- 2.5 运行时自愈 ----------
rem 已并入上面的 boot-prep.ps1：同一进程内执行，指纹未变时整段跳过。
rem 单独跑仍是这一条（排查用）：powershell -File bin\repair-runtime.ps1 -Root <根>

rem ---------- 3.5 产品数据根挂到 U 盘（登录会话真正落盘的位置） ----------
rem 实测确认：登录会话既不在 cookie，也不在 safeStorage/DPAPI 里，而是写在
rem   %LOCALAPPDATA%\CodeBuddyExtension\Data\Public\auth\workbuddy-desktop.info
rem 这份密文用 <盘>\.workbuddy\keyblob 的 static-v1 静态密钥封装，与机器无关、
rem 可跨机通用；但默认位置在 C 盘，机房还原卡每次开机回滚就把它抹掉 -> 每次都要重登。
rem 这里把整个产品数据根做成目录联接指向 U 盘，会话随盘走。
rem 联接维护已并入 boot-prep.ps1：只在联接 target 不指向本盘时才重建（通常不用动）。

if defined WB_UI echo [UI] stage;2;资源预热
rem 只让三个可执行文件各启动一次，把冷读的开销吃掉。
rem
rem 以前这里还会 copy /b 一遍 175MB 的 app.asar 到 %TEMP%（TEMP 就指向 U 盘）。
rem 实测那一步 35 秒，占全部启动耗时的八成，是「双击后半天没反应」的头号原因 ——
rem 主程序本来就会顺序读 app.asar，多读一遍既提不高命中率，还白等 35 秒，已删除。
echo   正在预热运行时...
set "NODE="
set "PY="
set "GIT="
rem versions\current 指针文件里直接写着目录名，读它比 dir 枚举快，省三个进程。
if exist "%DATA%\binaries\node\versions\current" for /f "usebackq delims=" %%V in ("%DATA%\binaries\node\versions\current") do if exist "%DATA%\binaries\node\versions\%%V\node.exe" set "NODE=%DATA%\binaries\node\versions\%%V\node.exe"
if exist "%DATA%\binaries\python\versions\current" for /f "usebackq delims=" %%V in ("%DATA%\binaries\python\versions\current") do if exist "%DATA%\binaries\python\versions\%%V\python.exe" set "PY=%DATA%\binaries\python\versions\%%V\python.exe"
if exist "%DATA%\binaries\PortableGit\versions\current" for /f "usebackq delims=" %%V in ("%DATA%\binaries\PortableGit\versions\current") do if exist "%DATA%\binaries\PortableGit\versions\%%V\cmd\git.exe" set "GIT=%DATA%\binaries\PortableGit\versions\%%V\cmd\git.exe"
rem 指针缺失或内容失效时回退成目录枚举（换机首次、被手工删过的情况）
if not defined NODE for /f "delims=" %%N in ('dir /b /ad /o-d "%DATA%\binaries\node\versions" 2^>nul') do (
    if not defined NODE if exist "%DATA%\binaries\node\versions\%%N\node.exe" set "NODE=%DATA%\binaries\node\versions\%%N\node.exe"
)
if not defined PY for /f "delims=" %%P in ('dir /b /ad /o-d "%DATA%\binaries\python\versions" 2^>nul') do (
    if not defined PY if exist "%DATA%\binaries\python\versions\%%P\python.exe" set "PY=%DATA%\binaries\python\versions\%%P\python.exe"
)
if not defined GIT for /f "delims=" %%G in ('dir /b /ad /o-d "%DATA%\binaries\PortableGit\versions" 2^>nul') do (
    if not defined GIT if exist "%DATA%\binaries\PortableGit\versions\%%G\cmd\git.exe" set "GIT=%DATA%\binaries\PortableGit\versions\%%G\cmd\git.exe"
)
rem 每个只跑一次（以前 node 跑了两次，纯重复）
if defined NODE "%NODE%" -e "0" >nul 2>nul
if defined PY  "%PY%" -V >nul 2>nul
if defined GIT "%GIT%" --version >nul 2>nul
echo   预热完成。

if defined PREPAREONLY (
    echo.
    echo   仅检测/预热模式结束，未启动应用。
    exit /b 0
)

rem ---------- 5. 设备身份落盘（文件与环境变量取同值，避免两处代码路径打架） ----------
rem 同样只在不一致时写。这两个文件是「服务端把本盘当同一台设备」的依据，
rem 内容不对必须纠正，内容对就一个字节都不写。
set "CD1="
set "CD2="
if exist "%DATA%\device-id" for /f "usebackq delims=" %%V in ("%DATA%\device-id") do set "CD1=%%V"
if exist "%DATA%\device-id.machine" for /f "usebackq delims=" %%V in ("%DATA%\device-id.machine") do set "CD2=%%V"
if exist "%DATA%\" (
    if not "%CD1%"=="%WB_DEVID%" >"%DATA%\device-id" echo %WB_DEVID%
    if not "%CD2%"=="%WB_DEVID%" >"%DATA%\device-id.machine" echo %WB_DEVID%
)

rem ---------- 5.4 DPAPI 主密钥补回（已停用，仅留说明） ----------
rem 原假设：登录态由 Electron safeStorage（DPAPI）封装。该假设已被 3.5 段证伪，
rem 保留脚本文件以便回退，但不再调用，避免污染 %APPDATA%\Microsoft\Protect 和拖慢启动。
rem 如需回退到旧方案，把下面两行前面的 rem 去掉即可。
rem if exist "%BINDIR%\portable-dpapi.ps1" (
rem     "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\portable-dpapi.ps1" -Ensure >"%ROOT%\data\dpapi-run.log" 2>&1
rem )

rem ---------- 5.5 cookie 密钥重封装（只影响 cookie，不影响登录态） ----------
rem 登录态已确认走 3.5 段的 auth 文件，与 cookie 无关；这段保留只是让网页侧会话
rem 也能跨还原。Chromium 的 cookie 主密钥在 Local State 的 os_crypt.encrypted_key，
rem 格式为 "DPAPI"+Blob(32 字节 AES 密钥)，绑定本机 DPAPI 主密钥，还原卡一重启就废。
rem 这里把 32 字节明文密钥固化在盘上，启动前用当前机器 DPAPI 重新封装写回。
rem 必须在应用启动前执行：应用运行时会锁定 Local State。
rem 已并入 boot-prep.ps1：机器指纹（MachineGuid）未变时跳过，不再每次启动都重读
rem Local State 与 Cookies（那两个文件在 U 盘上各读一遍要几百毫秒）。
rem 单独跑仍是这一条（换机后手工排查用）：
rem   powershell -File bin\portable-session.ps1 -Check

rem ---------- 6. 启动 + 看守 + 冷启动失败自动重启 ----------
set "ATTEMPT=0"
set "VERDICT=未完成"
set "READYNOTE="

:launch
if defined WB_UI if "%ATTEMPT%"=="0" echo [UI] stage;3;拉起主程序
set /a ATTEMPT+=1
>>"%LOG%" echo [%DATE% %TIME%] mode=%MODE% attempt=%ATTEMPT% root=%ROOT% dot=%USERPROFILE%\.workbuddy
rem /high：让主进程在 IO 队列里排前面，U 盘读 app.asar 时少被后台任务插队。
start "" /high "%APPDIR%\WorkBuddy-app.exe" --user-data-dir="%PROFILE%"
rem ---------- 6.1 看门狗 ----------
rem 已简化为纯命令行的换路熔断器，不再自动拉起任何进程/窗口。
rem 需要时手动运行：python bin\wb-watchdog.py check

if "%ATTEMPT%"=="1" (
    echo.
    echo   已启动。U 盘冷启动通常 10 秒到 2 分钟，窗口出来前不要重复双击、不要拔盘。
    echo   本窗口会继续看守：若首次冷启动超时，会自动重启一次。
    echo.
) else (
    echo.
    echo   首次冷启动未在时限内就绪，正在自动重启（此时已热，会快很多）...
    echo.
)

set /a TICKS=0
set /a SCANCYCLE=0
rem 日志大小闸门：日志是纯追加的，大小没变就不可能有新行，
rem 于是每秒一次的「就绪 / 失败」扫描可以整段跳过，不再反复读 U 盘。
set "LOGSZ=x"
set "SCANSZ=x"
set "BADSZ=x"
:watch
if defined WB_UI if "%TICKS%"=="0" echo [UI] stage;4;等待界面就绪
rem 1 秒一轮（以前是 5 秒）：窗口一出来就能立刻判「就绪」，感知延迟从 5 秒降到 1 秒。
ping -n 2 127.0.0.1 >nul 2>nul
set /a TICKS+=1

tasklist /fi "IMAGENAME eq WorkBuddy-app.exe" 2>nul | findstr /i /c:"WorkBuddy-app.exe" >nul
if errorlevel 1 (
    rem 版本升级时主程序会先 app.quit() 再由 launcher（%PROG%\WorkBuddy.exe）拉起新版本，
    rem 中间有 1-3 秒没有 WorkBuddy-app.exe。只看 app.exe 会误判成「启动即退出」，
    rem 然后用 %APPDIR%（旧版本目录）再起一个实例，与升级后的新实例抢单实例锁。
    rem 这里只在 app.exe 消失的这一刻补查一次 launcher，正常启动零额外开销。
    tasklist /fi "IMAGENAME eq WorkBuddy.exe" 2>nul | findstr /i /c:"WorkBuddy.exe" >nul
    if not errorlevel 1 if %TICKS% LEQ 120 goto :watch
    if "%ATTEMPT%"=="1" if %TICKS% LEQ 60 (
        rem 启动即退出：多为残留实例抢了单实例锁，或被安全软件拦下，热一次再来
        call :rotate
        start "" /high "%APPDIR%\WorkBuddy-app.exe" --user-data-dir="%PROFILE%"
        set /a ATTEMPT+=1
        echo   应用启动即退出，正在重试一次...
        set /a TICKS=0
        goto :watch
    )
    set "VERDICT=应用已退出（启动即退出，多半是别的实例抢了单实例锁）"
    goto :done
)

rem 就绪判定：先用文件大小做闸门（一次 stat，几乎不花时间）。
rem 只有大小变了才真去 findstr，判据与以前一模一样，不会漏判；
rem main.log 长到几百 KB 时，这一步把每秒一次整文件读省掉了。
set "LOGSZ="
for %%F in ("%LOGDIR%\main.log") do set "LOGSZ=%%~zF"
if "!LOGSZ!"=="!SCANSZ!" goto :ready_skip
set "SCANSZ=!LOGSZ!"
findstr /c:"renderer-mounted -> ready" "%LOGDIR%\main.log" >nul 2>nul
if not errorlevel 1 (
    set "VERDICT=就绪"
    goto :done
)
:ready_skip

rem 三个失败判据每 3 秒扫一次：它们本来就跟超时绑定，不需要秒级精度，
rem 每轮全扫只是把 U 盘 IO 花在同一份没变的 700KB 日志上。
set "BADREASON="
set /a SCANCYCLE+=1
if %SCANCYCLE% LSS 3 goto :scan_done
set "SCANCYCLE=0"
rem 同样按大小闸门：日志没长就说明没有新行，三段 findstr 一并跳过。
if "!LOGSZ!"=="!BADSZ!" goto :scan_done
set "BADSZ=!LOGSZ!"
findstr /c:"exhausted all retries" "%LOGDIR%\main.log" >nul 2>nul
if not errorlevel 1 set "BADREASON=渲染进程等待超时"
if not defined BADREASON (
    findstr /c:"daemon-bringup reason=step-timeout" "%LOGDIR%\main.log" >nul 2>nul
    if not errorlevel 1 set "BADREASON=启动管线超时"
)
if not defined BADREASON (
    findstr /c:"daemon recovery gave up" "%LOGDIR%\main.log" >nul 2>nul
    if not errorlevel 1 set "BADREASON=daemon 启动失败"
)

:scan_done

if defined BADREASON (
    if "%ATTEMPT%"=="1" (
        "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\kill-portable.ps1" -Root "%ROOT%"
        rem 这一步确实要等：旧实例必须完全退出、端口释放，新实例才拿得到监听。
        rem 原来固定等 10 秒（两次 ping -n 6），现在 6 秒（两次 ping -n 4）。
        ping -n 4 127.0.0.1 >nul 2>nul
        ping -n 4 127.0.0.1 >nul 2>nul
        call :rotate
        goto :launch
    ) else (
        set "VERDICT=失败：!BADREASON!"
        goto :done
    )
)

if %TICKS% GEQ 600 (
    if "%ATTEMPT%"=="1" (
        "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%BINDIR%\kill-portable.ps1" -Root "%ROOT%"
        ping -n 4 127.0.0.1 >nul 2>nul
        ping -n 4 127.0.0.1 >nul 2>nul
        call :rotate
        goto :launch
    ) else (
        set "VERDICT=失败：10 分钟内未就绪"
        goto :done
    )
)

rem ---------- 就绪旁证：等够 90 秒仍没等到日志那句话时启用 ----------
rem renderer-mounted -> ready 是逆向出来的字符串，官方改一个字就永远判不出来。
rem Electron 就绪后同名进程会从 1 个涨到 >=2（renderer / gpu 同镜像名），
rem 这是通用特征，比字符串抗改。只在 90 秒后启用，避免抢跑误判就绪。
set "READYVIA="
if %TICKS% GEQ 90 call :proccheck
if defined READYVIA set "VERDICT=就绪"
if defined READYVIA set "READYNOTE=（日志判据未命中，按进程数旁证判就绪）"
if defined READYVIA goto :done

goto :watch

:done
if defined WB_UI echo [UI] done;%VERDICT%;%ATTEMPT%;%TICKS%
echo.
echo   结果：%VERDICT%（第 %ATTEMPT% 次尝试，已等 %TICKS% 秒）%READYNOTE%
>>"%LOG%" echo [%DATE% %TIME%] result=%VERDICT% attempt=%ATTEMPT% waited=%TICKS%s

rem 报告整段一次写完：U 盘上每次 >>file echo 都是一次开关文件（约 240ms），
rem 20 行就是 4.8 秒。合成一个括号块 + 一个重定向，同样的内容只要 6 毫秒。
set "CLIPKG=%DATA%\binaries\node\cli-connector-packages"
set "CLITXT=缺失（点「腾讯会议」会触发重装，约 2-3 分钟）"
if exist "%CLIPKG%\tmeet.cmd" set "CLITXT=就绪（tmeet）"
>"%REPORT%" (
echo WorkBuddy 便携启动自检
echo 时间：%DATE% %TIME%
echo 位置：%ROOT%
echo 程序：%APPDIR%
echo 数据：%DATA%
echo 模式：%MODE%（配置根固定在 U 盘）
echo 代理：%PROXYNOTE%
echo 结果：%VERDICT%
if defined READYNOTE echo 说明：%READYNOTE%
echo 尝试次数：%ATTEMPT%
echo ------------------------------------------------------------
echo 运行时：
if defined NODE echo   node   %NODE%
if defined PY   echo   python %PY%
if defined GIT  echo   git    %GIT%
echo ------------------------------------------------------------
echo 连接器 CLI：!CLITXT!
echo ------------------------------------------------------------
echo 关键日志（本次启动）：
if exist "%LOGDIR%\main.log" findstr /c:"step-timeout" /c:"exhausted all retries" /c:"daemon recovery gave up" /c:"[LocalProbe] port" "%LOGDIR%\main.log"
if exist "%LOGDIR%\daemon.log" findstr /c:"ready timed out" /c:"Fatal error" /c:"unexpected_exit" /c:"Harness startup failed" "%LOGDIR%\daemon.log"
echo ------------------------------------------------------------
if exist "%ROOT%\data\portable-local.log" findstr /c:"PORTABLE-LOCAL result" "%ROOT%\data\portable-local.log"
echo 日志目录：%LOGDIR%
)
echo   报告：%REPORT%
echo.
rem 这里刻意不用 if (...) else (...)：call 子过程里有 goto，
rem 而 cmd 在括号块里跨块 goto 会丢掉块上下文，返回后剩下的行可能被跳过。
if /i not "%VERDICT%"=="就绪" goto :done_bad

echo   可以用了：模型列表、历史会话、发消息都应正常。
echo.
echo   窗口将在 3 秒后自动关闭（应用继续运行）。
ping -n 4 127.0.0.1 >nul
rem 深度清理放在最后：应用已经就绪，这里再慢也不占启动时间。
call :prune
endlocal
exit /b 0

:done_bad
echo   仍不正常时，把 %REPORT% 与 %LOGDIR%\main.log 尾部发回即可定位。
echo.
echo   按任意键关闭本窗口（应用继续运行）。
pause >nul
endlocal
exit /b 0

:prune
rem 深度清理：只清「沙盘日志超过 3 天」这一种情况，日期目录仍由上面的 cmd 轮转负责。
rem 放在应用就绪之后执行，所以永远不占启动时间；没东西可清时只花一次 forfiles（约 40ms）。
rem 用 forfiles 先探再跑：python 从 U 盘起来要 0.7 秒，不该为了「本来没东西可清」多等这一刻。
if not exist "%LOGDIR%\sandbox" goto :prune_done
rem 每天最多清一回：昨天以前跑过就不再跑，免得有文件被占用时每次启动都白跑一遍。
if not exist "%ROOT%\data\temp\prune.stamp" goto :prune_probe
forfiles /P "%ROOT%\data\temp" /M prune.stamp /D -1 >nul 2>nul
if errorlevel 1 goto :prune_done
:prune_probe
forfiles /P "%LOGDIR%\sandbox" /D -3 /M *.log >nul 2>nul
if errorlevel 1 goto :prune_done
if not defined PY goto :prune_done
if not exist "%BINDIR%\prune-logs.py" goto :prune_done
>>"%ROOT%\data\prune.log" echo [%DATE% %TIME%] 开始深度清理
rem 上限刻意放到 64MB：截断一个 40MB 的文件在 U 盘上要一两分钟（NTFS 要回收空间），
rem 宁可由「只留 3 天」这条按日期兜底，也不要让某次启动卡在截断上。
"%PY%" "%BINDIR%\prune-logs.py" --quiet --days 3 --cap-mb 64 >>"%ROOT%\data\prune.log" 2>&1
>>"%ROOT%\data\prune.log" echo [%DATE% %TIME%] 深度清理结束
>"%ROOT%\data\temp\prune.stamp" echo %DATE% %TIME%
:prune_done
exit /b 0

:rotate
rem 本次启动的日志从零开始，看守才好判读；重试前也要再来一次，否则旧日志里的失败行会被误判
for %%F in (main.log daemon.log renderer.log) do (
    if exist "%LOGDIR%\%%F" (
        if exist "%LOGDIR%\%%~nF.prev.log" del /f /q "%LOGDIR%\%%~nF.prev.log" >nul 2>nul
        move /y "%LOGDIR%\%%F" "%LOGDIR%\%%~nF.prev.log" >nul 2>nul
    )
)
exit /b 0

:relocate
rem 只在主程序未运行时被调用；任何一步失败都直接回退旧布局，绝不阻断启动。
if not exist "%ROOT%\程序" md "%ROOT%\程序" >nul 2>nul
echo   首次启动：正在把程序文件整理进「程序」目录（只需一次）...
>>"%LOG%" echo [%DATE% %TIME%] LAYOUT 开始整理程序目录
if not exist "%ROOT%\程序\versions" move "%ROOT%\versions" "%ROOT%\程序\versions" >nul 2>nul
if not exist "%ROOT%\程序\versions" goto :relocate_fail
for %%F in ("WorkBuddy.exe" "Uninstall WorkBuddy.exe" "WorkBuddyUpdateService.exe" "RepairApp.exe" "RepairApp.exe.config" "WorkBuddyShareTarget.msix" "activation.record") do (
    if exist "%ROOT%\%%~F" move /y "%ROOT%\%%~F" "%ROOT%\程序\%%~F" >nul 2>nul
)
if exist "%ROOT%\share-target" if not exist "%ROOT%\程序\share-target" move "%ROOT%\share-target" "%ROOT%\程序\share-target" >nul 2>nul
set "OKAPP="
for /f "delims=" %%D in ('dir /b /ad /o-d "%ROOT%\程序\versions" 2^>nul') do (
    if not defined OKAPP if exist "%ROOT%\程序\versions\%%D\WorkBuddy-app.exe" set "OKAPP=1"
)
if not defined OKAPP goto :relocate_fail
set "PROG=%ROOT%\程序"
>>"%LOG%" echo [%DATE% %TIME%] LAYOUT 完成：%PROG%
echo   完成。
goto :eof

:relocate_fail
echo   [警告] 整理未完成，继续使用原布局（不影响启动）
>>"%LOG%" echo [%DATE% %TIME%] LAYOUT 整理失败，回退原布局
goto :eof

:noapp
if defined WB_UI echo [UI] done;未接入程序本体;0;0
echo.
echo   [未就绪] 还没有 WorkBuddy 程序本体
echo   本项目只含便携外壳，不含官方程序（约 1.4 GB）。
echo   [下一步] 按任意键运行「首次使用.cmd」，它会自动接入本机已装的官方版本；
echo             没装会提示去 https://www.workbuddy.cn 下载安装一次。
>>"%LOG%" echo [%DATE% %TIME%] ERROR 未接入程序本体（PROG=%PROG%）
echo.
pause >nul
if exist "%ROOT%\首次使用.cmd" start "" "%ROOT%\首次使用.cmd"
exit /b 1

:missing
if defined WB_UI echo [UI] done;未找到 WorkBuddy-app.exe;0;0
echo.
echo   [错误] 未找到 %PROG%\versions\<版本>\WorkBuddy-app.exe
echo   [处理] 确认目录为 \WorkBuddy\程序\versions\<版本>\ 且其中含 WorkBuddy-app.exe。
>>"%LOG%" echo [%DATE% %TIME%] ERROR 缺少 versions 下的 WorkBuddy-app.exe（PROG=%PROG%）
pause
exit /b 1

:proccheck
rem 每 30 秒最多查一次进程数；<2 视为未就绪。不看端口：主机版 WorkBuddy 也占 18488-18490，会误判。
set /a RCHK=!TICKS! %% 30
if not !RCHK!==0 goto :eof
set "PROCN="
for /f %%C in ('tasklist /fi "IMAGENAME eq WorkBuddy-app.exe" 2^>nul ^| find /c /i "WorkBuddy-app.exe"') do set "PROCN=%%C"
if not defined PROCN goto :eof
if !PROCN! GEQ 2 set "READYVIA=proc"
goto :eof

:maxver
rem %1 = 候选版本目录名。仅当 APPDIR 还没确定时，用来挑「主.次.修订」最大的一个。
rem 全部用单行 goto 展开，绝不在 ( ) 块里 goto —— 块内 goto 会丢块上下文。
if defined APPDIR goto :eof
if not exist "%VERSDIR%\%~1\WorkBuddy-app.exe" goto :eof
if not defined BESTV goto :maxver_first
for /f "tokens=1,2,3 delims=." %%a in ("%~1") do (
    set "CA=%%a"
    set "CB=%%b"
    set "CC=%%c"
)
for /f "tokens=1,2,3 delims=." %%a in ("!BESTV!") do (
    set "BA=%%a"
    set "BB=%%b"
    set "BC=%%c"
)
if not defined CB set "CB=0"
if not defined CC set "CC=0"
if not defined BB set "BB=0"
if not defined BC set "BC=0"
if !CA! GTR !BA! goto :maxver_first
if !CA! LSS !BA! goto :eof
if !CB! GTR !BB! goto :maxver_first
if !CB! LSS !BB! goto :eof
if !CC! GTR !BC! goto :maxver_first
goto :eof
:maxver_first
set "BESTV=%~1"
goto :eof
