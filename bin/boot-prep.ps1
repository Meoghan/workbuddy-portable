param(
    [string]$Root = '',
    [switch]$All,
    [switch]$NoKill,
    [switch]$Force,
    [switch]$Quiet
)

# ============================================================================
#  boot-prep.ps1 —— 启动前的全部准备，只用一个 PowerShell 进程做完。
#
#  原来 cmd 依次起 4 个 powershell -File：
#    kill-portable.ps1      （清本盘实例）
#    repair-runtime.ps1     （运行时/路径自愈）
#    portable-local.ps1     （目录联接）
#    portable-session.ps1   （cookie 密钥重封装）
#  每次 powershell 冷启动约 450 ms，4 次 = 1.8 s 纯进程开销；
#  更贵的是脚本自身的 U 盘 IO：repair 递归扫 binaries 要 4.9 s，
#  portable-local 要 2.6 s（里面还套了 2 次 cmd.exe 去 dir /al）。
#
#  这里合并成一个进程，并加两道闸门，把「不需要做的事」整段跳过：
#    闸门 1 指纹：Root / 盘符 / MachineGuid / 三个运行时 current 指针 / device-id
#                 全部未变 -> 跳过 repair 与 session（这两段只在换机换盘时才需要）
#    闸门 2 联接：两条联接的 target 已等于本盘期望值 -> 跳过 portable-local
#  闸门本身全是廉价操作（实测合计 < 50 ms），任何一项抛异常一律按「不匹配」
#  处理：闸门失灵时退回原来的全量自愈，绝不因为优化而漏修。
#
#  闸门命中时整体约 100-200 ms，未命中时退回全量（和以前一样慢，但只慢一次）。
# ============================================================================

$ErrorActionPreference = 'SilentlyContinue'
$sw = [Diagnostics.Stopwatch]::StartNew()

if (-not $Root -or $Root.Trim() -eq '') { $Root = Split-Path $PSScriptRoot -Parent }
$Root = $Root.TrimEnd('\')

$bin   = $PSScriptRoot
$udata = Join-Path $Root '.workbuddy'
$datadir = Join-Path $Root 'data'
$temp  = Join-Path $datadir 'temp'
if (-not (Test-Path -LiteralPath $temp)) { New-Item -ItemType Directory -Path $temp -Force | Out-Null }
$stampFile = Join-Path $temp 'prep.stamp'
$CMP = [System.StringComparison]::OrdinalIgnoreCase

# 设备身份以本盘 .workbuddy\device-id 为准（开源版不写死任何人的 ID）。
# 文件缺失时现场调 init-portable.ps1 生成随机 GUID —— 这样下面闸门的 devOk
# 判定永远有基准，不会因为「没有 ID」每轮都误判成需要自愈。
$idPath = Join-Path $udata 'device-id'
if (-not (Test-Path -LiteralPath $idPath)) {
    $initScript = Join-Path $bin 'init-portable.ps1'
    if (Test-Path -LiteralPath $initScript) { try { & $initScript -Root $Root -Identity -Quiet } catch { } }
}
$DEV_ID = ''
if (Test-Path -LiteralPath $idPath) { try { $DEV_ID = ([System.IO.File]::ReadAllText($idPath)).Trim() } catch { } }


function Say([string]$m) { if (-not $Quiet) { Write-Output $m } }

function Read-Tiny([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return '' }
    try { return ([System.IO.File]::ReadAllText($p)).Trim() } catch { return '' }
}

# ---------------------------------------------------------------------------
#  0. 程序根/运行时校验：路径不对就什么都不做，直接报出来
# ---------------------------------------------------------------------------
if (-not (Test-Path -LiteralPath $udata)) {
    Say ('PREP warn  未找到 ' + $udata + '，跳过准备工作')
    return
}

# ---------------------------------------------------------------------------
#  1. 本盘进程清理：只按镜像路径前缀清，主机版一律不动（双开基础）
#     没有本盘实例时只花一次 Get-Process -Name（实测 3-6 ms），不再全枚举取 Path
# ---------------------------------------------------------------------------
$prefix = $Root + '\'
$mainNames   = @('WorkBuddy-app', 'WorkBuddy', 'WorkBuddyUpdateService', 'RepairApp')
$workerNames = @('node', 'python', 'git', 'bash')

$own = @()
$keepHost = 0

if (-not $NoKill) {
    foreach ($p in @(Get-Process -Name $mainNames -ErrorAction SilentlyContinue)) {
        $path = [string]$p.Path
        if ($All -or ($path -and $path.StartsWith($prefix, $CMP))) { $own += $p } else { $keepHost++ }
    }
    if ($own.Count -gt 0 -or $All) {
        foreach ($p in @(Get-Process -Name $workerNames -ErrorAction SilentlyContinue)) {
            $path = [string]$p.Path
            if ($path -and $path.StartsWith($prefix, $CMP)) { $own += $p }
        }
    }
}

if ($own.Count -eq 0) {
    if ($keepHost -gt 0) { Say ('PREP kill=none  keep-host={0}' -f $keepHost) }
    else { Say 'PREP kill=none' }
}
else {
    $ids = @()
    foreach ($p in $own) {
        $ids += $p.Id
        Say ('PREP kill  pid={0,-6} {1}' -f $p.Id, $p.ProcessName)
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    }
    # 等句柄/端口真正释放，最多 10 秒。以前 cmd 那边固定 ping 等 2 秒，纯浪费。
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline) {
        if (@(Get-Process -Id $ids -ErrorAction SilentlyContinue).Count -eq 0) { break }
        Start-Sleep -Milliseconds 120
    }
    $left = @(Get-Process -Id $ids -ErrorAction SilentlyContinue)
    if ($left.Count -gt 0) { Say ('PREP kill-left={0}' -f $left.Count) }
    else { Say ('PREP kill=done  {0} 个进程已退出' -f $ids.Count) }
}

# ---------------------------------------------------------------------------
#  2. 闸门 1：指纹
# ---------------------------------------------------------------------------
function Get-MachineGuid {
    try {
        return (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Cryptography' -Name MachineGuid -ErrorAction Stop).MachineGuid
    } catch { return 'unknown' }
}

$binDir  = Join-Path $udata 'binaries'
$curNode = Read-Tiny (Join-Path $binDir 'node\versions\current')
$curPy   = Read-Tiny (Join-Path $binDir 'python\versions\current')
$curGit  = Read-Tiny (Join-Path $binDir 'PortableGit\versions\current')
$mg      = Get-MachineGuid
$devA    = Read-Tiny (Join-Path $udata 'device-id')
$devB    = Read-Tiny (Join-Path $udata 'device-id.machine')

$drive = ''
if ($Root.Length -ge 2) { $drive = $Root.Substring(0, 1) }
$fp   = @($Root, $drive, $mg, $curNode, $curPy, $curGit) -join '|'
$last = Read-Tiny $stampFile

$devOk   = $DEV_ID -and ($devA -eq $DEV_ID) -and ($devB -eq $DEV_ID)
$fpSame  = (-not $Force) -and ($last -eq $fp)
$needRepair  = (-not $fpSame) -or (-not $devOk)
$needSession = (-not $fpSame)

# ---------------------------------------------------------------------------
#  3. 闸门 2：目录联接是否已指向本盘
# ---------------------------------------------------------------------------
function Test-Link([string]$link, [string]$want) {
    $i = Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue
    if (-not $i) { return $false }
    if (-not ($i.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return $false }
    $t = @($i.Target)
    if ($t.Count -eq 0) { return $false }
    $t = [string]$t[0]
    if (-not $t) { return $false }
    return ($t.TrimEnd('\') -ieq $want.TrimEnd('\'))
}

$wantCE = Join-Path $Root 'localdata\CodeBuddyExtension'
$wantKF = Join-Path $Root 'localdata\.workbuddy-key-fallback'

$ceLinks = @()
if ($env:LOCALAPPDATA) { $ceLinks += (Join-Path $env:LOCALAPPDATA 'CodeBuddyExtension') }
if ($env:USERPROFILE) {
    $alt = Join-Path $env:USERPROFILE 'AppData\Local\CodeBuddyExtension'
    if ($ceLinks -notcontains $alt) { $ceLinks += $alt }
}

$linksOk = $true
foreach ($l in $ceLinks) { if (-not (Test-Link $l $wantCE)) { $linksOk = $false } }
if ($env:USERPROFILE) {
    if (-not (Test-Link (Join-Path $env:USERPROFILE '.workbuddy-key-fallback') $wantKF)) { $linksOk = $false }
}

# ---------------------------------------------------------------------------
#  4. 按需执行（按需 = 闸门未命中的那一段）
# ---------------------------------------------------------------------------
$did = @()

if ($needRepair) {
    $s = Join-Path $bin 'repair-runtime.ps1'
    if (Test-Path -LiteralPath $s) {
        Say 'PREP repair 运行时自愈（盘符/机器/路径记录有变化）'
        try { & $s -Root $Root *>&1 | ForEach-Object { Say ('  ' + $_) } }
        catch { Say ('PREP warn  repair 中途出错（不影响启动）：' + $_.Exception.Message) }
        $did += 'repair'
    }
}

if (-not $linksOk) {
    $s = Join-Path $bin 'portable-local.ps1'
    if (Test-Path -LiteralPath $s) {
        Say 'PREP relink 重建数据目录联接'
        try { & $s -Root $Root *>&1 | ForEach-Object { Say ('  ' + $_) } }
        catch { Say ('PREP warn  relink 中途出错（不影响启动）：' + $_.Exception.Message) }
        $did += 'relink'
    }
}

if ($needSession) {
    $s = Join-Path $bin 'portable-session.ps1'
    if (Test-Path -LiteralPath $s) {
        Say 'PREP session 重封装 cookie 密钥'
        try { & $s -Quiet *>&1 | ForEach-Object { Say ('  ' + $_) } }
        catch { Say ('PREP warn  session 中途出错（不影响启动）：' + $_.Exception.Message) }
        $did += 'session'
    }
}

if ($did.Count -eq 0) { Say 'PREP gate=hit  盘符与机器未变，跳过自愈/联接/密钥' }
else { Say ('PREP gate=miss 执行 ' + ($did -join ',')) }
if ($linksOk) { Say 'PREP link=ok' }

# ---------------------------------------------------------------------------
#  5. 落指纹（device-id 没修好就不写，下次继续自愈）
# ---------------------------------------------------------------------------
$devA2 = Read-Tiny (Join-Path $udata 'device-id')
$devB2 = Read-Tiny (Join-Path $udata 'device-id.machine')
if (($devA2 -eq $DEV_ID) -and ($devB2 -eq $DEV_ID)) {
    try {
        [System.IO.File]::WriteAllText($stampFile, $fp, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
} else {
    Say 'PREP warn  device-id 仍不是本盘固定值，下次启动继续自愈'
}

$sw.Stop()
Say ('PREP done  {0} ms' -f $sw.ElapsedMilliseconds)
return
