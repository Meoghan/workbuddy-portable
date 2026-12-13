<#
.SYNOPSIS
    从本机已安装的官方 WorkBuddy 搬运版本目录到便携版。

.DESCRIPTION
    为什么需要这个脚本：
      官方升级链路在可移动介质上走不通。实测（同一份 WorkBuddy.exe，
      md5=a7f3166a92015bb28785074991d77c26）：

        C: (FIXED)     --wb-activation-gc  -> exit 0，正常输出
        D: (FIXED)     --wb-activation-gc  -> exit 0，正常输出
        E: (REMOVABLE) --wb-activation-gc  -> exit 2，零输出
        E: (REMOVABLE) --wb-stage-extract  -> exit 2，零输出

      launcher 在可移动盘上静默拒绝所有 --wb-* 子命令。更新服务下载完
      554MB 的 zip 后调它解压，必然 exit 2，重试 3 次后删包，下次启动
      再来一遍 —— 这就是「便携版永远升不上去、还反复下载」的全部原因。

    所以只能绕开官方链路：
      本机装好的官方版（本地盘）里已经有解压好的 versions\<ver>，
      整个目录搬到便携盘，再改 activation.record 指向它。
      启动器本身是直接 start WorkBuddy-app.exe，不经过 launcher，
      所以搬过来的版本能正常跑。

.PARAMETER Root
    便携版根目录。省略时按 .workbuddy\.wb-portable.marker 上溯自动定位。

.PARAMETER Source
    指定源 installRoot（例如 D:\WorkBuddy）。省略时自动扫描常见安装位置。

.PARAMETER DryRun
    只报告将要做什么，不复制、不写盘。

.PARAMETER RepointRuntime
    把 .workbuddy\binaries\python 的目录联接改指向新版本。
    默认不动 —— 指向旧版本也能用，只要旧版本目录还在。

.PARAMETER KeepOld
    保留旧版本目录（默认保留，只有加 -PurgeOld 才删）。

.EXAMPLE
    .\upgrade-from-local.ps1 -DryRun
    先看一眼会升到哪个版本。

.EXAMPLE
    .\upgrade-from-local.ps1
    执行升级。
#>
[CmdletBinding()]
param(
    [string]$Root = '',
    [string]$Source = '',
    [switch]$DryRun,
    [switch]$RepointRuntime
)

$ErrorActionPreference = 'Stop'

function Say([string]$msg) { Write-Host $msg }
function SayOk([string]$msg) { Write-Host $msg -ForegroundColor Green }
function SayWarn([string]$msg) { Write-Host $msg -ForegroundColor Yellow }
function SayErr([string]$msg) { Write-Host $msg -ForegroundColor Red }

# ---------- 版本号解析：只取前三段数字 ----------
# 5.13.1.46203104 -> 5.13.1
# 必须用 [version] 做数值比较，绝不能字符串比较：
#   "10.0.0" -lt "9.9.9" 在字符串下为真，会导致装了大版本却跑回小版本。
function ConvertTo-Ver([string]$s) {
    if ([string]::IsNullOrWhiteSpace($s)) { return $null }
    $parts = @($s -split '\.' | Where-Object { $_ -match '^\d+$' } | Select-Object -First 3)
    if ($parts.Count -lt 2) { return $null }
    try { return [version]($parts -join '.') } catch { return $null }
}

# ---------- 定位根目录 ----------
if (-not $Root) {
    $d = $PSScriptRoot
    if (-not $d) { $d = (Get-Location).Path }
    $probe = $d
    while ($probe) {
        if (Test-Path -LiteralPath (Join-Path $probe '.workbuddy\.wb-portable.marker')) { $Root = $probe; break }
        $parent = Split-Path -Parent $probe
        if (-not $parent -or $parent -eq $probe) { break }
        $probe = $parent
    }
}
if (-not $Root -or -not (Test-Path -LiteralPath $Root)) {
    SayErr '[错误] 找不到便携版根目录（缺 .workbuddy\.wb-portable.marker）。用 -Root 显式指定。'
    exit 1
}
$Root = (Resolve-Path -LiteralPath $Root).Path

$ProgDir = Join-Path $Root '程序'
$VersDir = Join-Path $ProgDir 'versions'
$Record  = Join-Path $ProgDir 'activation.record'

Say ''
Say '============================================================'
Say '  便携版升级（从本机官方版搬运版本目录）'
Say '============================================================'
Say "  便携根   : $Root"
Say "  程序目录 : $ProgDir"

if (-not (Test-Path -LiteralPath $VersDir)) {
    SayErr "[错误] 程序目录里没有 versions\ —— 程序还没接入，先跑「首次使用.cmd」。"
    exit 1
}

# ---------- 当前版本 ----------
$curVer = $null
$curRev = 0
if (Test-Path -LiteralPath $Record) {
    $rl = [System.IO.File]::ReadAllLines($Record)
    if ($rl.Count -ge 4) {
        $curVer = ConvertTo-Ver $rl[3].Trim()
        [void][int]::TryParse($rl[1].Trim(), [ref]$curRev)
    }
}
Say ("  当前版本 : " + $(if ($curVer) { $curVer.ToString() } else { '(未记录)' }) + "  revision=$curRev")

# ---------- 找候选源 ----------
$cands = New-Object System.Collections.Generic.List[string]
if ($Source) { $cands.Add($Source) }

$localApp = $env:LOCALAPPDATA
$progFiles = $env:ProgramFiles
$progFiles86 = ${env:ProgramFiles(x86)}
if ($localApp)  { $cands.Add((Join-Path $localApp  'Programs\WorkBuddy')); $cands.Add((Join-Path $localApp 'WorkBuddy')) }
if ($progFiles) { $cands.Add((Join-Path $progFiles 'WorkBuddy')) }
if ($progFiles86) { $cands.Add((Join-Path $progFiles86 'WorkBuddy')) }

# 各盘根下的 WorkBuddy（主机版常被手动放到 D:\WorkBuddy）
try {
    Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_.Root) { $cands.Add((Join-Path $_.Root 'WorkBuddy')) }
    }
} catch {}

$seen = @{}
$found = New-Object System.Collections.Generic.List[object]

foreach ($c in $cands) {
    if (-not $c) { continue }
    $cFull = $c
    try { $cFull = (Resolve-Path -LiteralPath $c -ErrorAction Stop).Path } catch { continue }
    if ($seen.ContainsKey($cFull)) { continue }
    $seen[$cFull] = $true

    $vd = Join-Path $cFull 'versions'
    if (-not (Test-Path -LiteralPath $vd)) { continue }

    Get-ChildItem -LiteralPath $vd -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $dirName = $_.Name
        # 跳过 .5.13.1.stub / .wb-writeprobe-* 之类的非版本目录
        if ($dirName.StartsWith('.')) { return }
        $v = ConvertTo-Ver $dirName
        if (-not $v) { return }
        $app  = Join-Path $_.FullName 'WorkBuddy-app.exe'
        $asar = Join-Path $_.FullName 'resources\app.asar'
        if (-not (Test-Path -LiteralPath $app)) { return }
        if (-not (Test-Path -LiteralPath $asar)) { return }
        # 大小合理性：app.exe 通常 >100MB
        $appLen = 0
        try { $appLen = (Get-Item -LiteralPath $app).Length } catch {}
        if ($appLen -lt 50MB) { return }

        $found.Add([pscustomobject]@{
            Ver    = $v
            Name   = $dirName
            Path   = $_.FullName
            Src    = $cFull
            AppLen = $appLen
        })
    }
}

if ($found.Count -eq 0) {
    SayWarn ''
    SayWarn '[未找到] 本机没有可用的官方版本目录。'
    SayWarn '         需要先在本机安装一次官方 WorkBuddy（安装器或解压版都行），'
    SayWarn '         装好后 versions\<版本>\ 里会有 WorkBuddy-app.exe 和 resources\app.asar。'
    exit 2
}

Say ''
Say '  本机发现的版本：'
foreach ($f in ($found | Sort-Object Ver -Descending)) {
    Say ("    {0,-12} {1}  (app.exe {2:N0} MB)" -f $f.Ver.ToString(), $f.Src, ($f.AppLen / 1MB))
}

$best = $found | Sort-Object Ver -Descending | Select-Object -First 1

Say ''
if ($curVer -and $best.Ver -le $curVer) {
    SayOk ("[无需升级] 本机最高版本 " + $best.Ver.ToString() + " 不高于便携版当前 " + $curVer.ToString() + "。")
    Say '           想升级请先在本机把官方版升上去，再跑本脚本。'
    exit 0
}

$dstDir = Join-Path $VersDir $best.Name
$dstExists = Test-Path -LiteralPath $dstDir

Say ("  目标版本 : " + $best.Ver.ToString())
Say ("  源目录   : " + $best.Path)
Say ("  目标目录 : " + $dstDir + $(if ($dstExists) { '  (已存在，将增量补齐)' } else { '' }))

# 空间检查
try {
    $drive = (Split-Path -Qualifier $dstDir)
    $free = (Get-PSDrive -Name $drive.TrimEnd(':') -ErrorAction Stop).Free
    $need = (Get-ChildItem -LiteralPath $best.Path -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    Say ("  需要空间 : {0:N0} MB   可用 {1:N0} MB" -f ($need / 1MB), ($free / 1MB))
    if ($free -lt ($need * 1.1)) {
        SayErr '[错误] 目标盘空间不足（需预留 10%）。'
        exit 3
    }
} catch {}

if ($DryRun) {
    Say ''
    SayOk '[演练模式] 以上是计划，未做任何改动。去掉 -DryRun 执行。'
    exit 0
}

# ---------- 复制 ----------
Say ''
Say '  开始复制（U 盘小文件多，可能需要 10-20 分钟，请勿拔盘）...'
$sw = [DateTime]::Now

# robocopy 退出码 0-7 视为成功；8+ 才是错误
# 不能用 Start-Process -NoNewWindow：它会复制父进程环境块，而本机同时存在
# HTTPS_PROXY 与 https_proxy 两个键，.NET 的字典比较器不区分大小写 ->
# 抛「已添加项。字典中的关键字:"HTTPS_PROXY"所添加的关键字:"https_proxy"」。
# 直接调用外部程序不经过环境块复制，没有这个坑。
$rc = 0
$robArgs = @(
    $best.Path, $dstDir,
    '/E', '/COPY:DAT', '/R:1', '/W:1', '/MT:8',
    '/NFL', '/NDL', '/NJH', '/NJS', '/NP'
)
try {
    & robocopy.exe @robArgs | Out-Null
    $rc = $LASTEXITCODE
    if ($null -eq $rc) { $rc = 0 }
} catch {
    SayErr ('[错误] robocopy 启动失败：' + $_.Exception.Message)
    exit 4
}

$elapsed = [math]::Round(([DateTime]::Now - $sw).TotalSeconds, 1)
Say ("  robocopy 退出码 $rc，耗时 ${elapsed}s")

if ($rc -ge 8) {
    SayErr '[错误] 复制失败（退出码 >= 8）。检查磁盘空间、文件占用、U 盘接触。'
    exit 4
}

# ---------- 校验文件数 ----------
$srcCount = (Get-ChildItem -LiteralPath $best.Path -Recurse -File -ErrorAction SilentlyContinue | Measure-Object).Count
$dstCount = (Get-ChildItem -LiteralPath $dstDir  -Recurse -File -ErrorAction SilentlyContinue | Measure-Object).Count
Say ("  文件数   : 源 $srcCount / 目标 $dstCount")
if ($dstCount -lt $srcCount) {
    SayErr ("[错误] 目标文件数少于源（缺 " + ($srcCount - $dstCount) + " 个），不切换版本。")
    SayErr '       可重跑本脚本（robocopy 是增量的）。'
    exit 5
}

# 关键文件复核
foreach ($k in @('WorkBuddy-app.exe', 'resources\app.asar')) {
    $p = Join-Path $dstDir $k
    if (-not (Test-Path -LiteralPath $p)) {
        SayErr "[错误] 目标缺关键文件 $k，不切换版本。"
        exit 5
    }
}

# ---------- 改 activation.record ----------
if (Test-Path -LiteralPath $Record) {
    $bak = $Record + '.bak-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    Copy-Item -LiteralPath $Record -Destination $bak -Force
    Say ("  已备份   : " + (Split-Path -Leaf $bak))
}

$newRev = $curRev + 1
$lines = @(
    'WB-ACTIVATION-1',
    "$newRev",
    'healthy',
    $best.Name,
    '-',
    '0'
)
# 原文件是 UTF-8 无 BOM + 纯 LF（37 字节），保持一致
$enc = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($Record, (($lines -join "`n") + "`n"), $enc)
SayOk ("  已切换   : activation.record -> " + $best.Name + "  (revision $curRev -> $newRev)")

# ---------- 可选：重定向 python 运行时 ----------
if ($RepointRuntime) {
    $newVendorPy = Join-Path $dstDir 'resources\vendor\python'
    if (Test-Path -LiteralPath $newVendorPy) {
        $pyVers = Join-Path $Root '.workbuddy\binaries\python\versions'
        if (Test-Path -LiteralPath $pyVers) {
            $pyName = Split-Path -Leaf $newVendorPy
            $link = Join-Path $pyVers $pyName
            if (-not (Test-Path -LiteralPath $link)) {
                try {
                    New-Item -ItemType Junction -Path $link -Target $newVendorPy -ErrorAction Stop | Out-Null
                    Set-Content -LiteralPath (Join-Path $pyVers 'current') -Value $pyName -NoNewline -Encoding ASCII
                    SayOk "  已重定向 : python -> $newVendorPy"
                } catch {
                    SayWarn ('  [提示] python 重定向失败：' + $_.Exception.Message + '（不影响启动）')
                }
            } else {
                Say "  python   : 已存在 $pyName，未改动"
            }
        }
    }
} else {
    # 只提示，不改动
    $pyVers = Join-Path $Root '.workbuddy\binaries\python\versions'
    if (Test-Path -LiteralPath $pyVers) {
        Get-ChildItem -LiteralPath $pyVers -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $t = $null
            try { $t = (Get-Item -LiteralPath $_.FullName -Force).Target } catch {}
            if ($t) { Say ("  python   : 联接 " + $_.Name + " -> " + @($t)[0]) }
        }
        SayWarn '           旧版本目录不要删（python 联接可能指着它）。需要改指向加 -RepointRuntime。'
    }
}

# ---------- 完成 ----------
Say ''
Say '============================================================'
SayOk '  升级完成'
Say '============================================================'
Say ("  新版本   : " + $best.Ver.ToString() + "  (" + $best.Name + ")")
Say ''
Say '  下一步：'
Say '    1. 关掉正在运行的便携版（如果开着）'
Say '    2. 双击根目录 WorkBuddy.lnk 启动'
Say '    3. 首屏版本号应显示 ' + $best.Ver.ToString()
Say ''
Say '  回退：把 activation.record 换成刚才那个 .bak 文件即可。'
Say ''
