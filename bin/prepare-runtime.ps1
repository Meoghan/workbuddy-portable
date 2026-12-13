param(
    [string]$Root = '',
    [switch]$Force,
    [switch]$Quiet
)

# ============================================================================
#  prepare-runtime.ps1 -- 把 vendor 里的运行时接到 .workbuddy\binaries
#
#  为什么需要：官方 WorkBuddy 的 python / PortableGit 并不常驻，而是放在
#  版本目录的 resources\vendor\ 下，首次启动时由主程序建目录联接指过去。
#  在用户「第一次启动主程序之前」，所有工具脚本（版本体检、一键维护、
#  U盘自检里调 python 的分支）都会报「找不到便携 python」。
#
#  本脚本提前把这两条联接建好，让工具在接入程序后立即可用。
#  已存在且指向正确时整段跳过（一次 stat，约 1ms）。
#
#  node 不在这里处理：vendor 里是 node.zip（35 MB），解压出 361 MB，
#  由主程序自己按需解压更合适（它也负责 node_modules 的完整性）。
#
#  纪律：本脚本被 boot 链同进程 `&` 调用，一律 return，绝不 exit。
# ============================================================================

$ErrorActionPreference = 'SilentlyContinue'
function Say([string]$m) { if (-not $Quiet) { Write-Output $m } }

function New-Dir([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
}

# ---------- 定位根 ----------
if (-not $Root -or $Root.Trim() -eq '') {
    $Root = Split-Path -Parent $PSScriptRoot
    $probe = $Root
    for ($i = 0; $i -lt 3; $i++) {
        if (Test-Path -LiteralPath (Join-Path $probe '.workbuddy\.wb-portable.marker')) { $Root = $probe; break }
        $up = Split-Path -Parent $probe
        if (-not $up -or $up -eq $probe) { break }
        $probe = $up
    }
}
$Root = $Root.TrimEnd('\')
$data = Join-Path $Root '.workbuddy'
$binDir = Join-Path $data 'binaries'

# ---------- 选当前版本目录 ----------
$versRoot = Join-Path $Root '程序\versions'
if (-not (Test-Path -LiteralPath $versRoot)) { Say 'RUNTIME skip  程序未接入'; return }

$appVer = ''
# 优先 activation.record 第 4 行，与启动器选版口径保持一致
$rec = Join-Path $Root '程序\activation.record'
if (Test-Path -LiteralPath $rec) {
    try {
        $lines = [System.IO.File]::ReadAllLines($rec)
        if ($lines.Count -ge 4 -and $lines[3].Trim()) {
            $v = $lines[3].Trim()
            if (Test-Path -LiteralPath (Join-Path $versRoot "$v\WorkBuddy-app.exe")) { $appVer = $v }
        }
    } catch { }
}
if (-not $appVer) {
    $best = $null
    foreach ($d in @(Get-ChildItem -LiteralPath $versRoot -Directory -ErrorAction SilentlyContinue)) {
        if (-not (Test-Path -LiteralPath (Join-Path $d.FullName 'WorkBuddy-app.exe'))) { continue }
        $key = ($d.Name -replace '[^0-9.]', '').Trim('.')
        $parts = @($key -split '\.' | ForEach-Object { if ($_) { [int]$_ } else { 0 } })
        $t = ($parts + @(0, 0, 0))[0..2]
        if (-not $best -or ($t -gt $best[0])) { $best = @($t, $d.FullName) }
    }
    if ($best) { $appVer = Split-Path $best[1] -Leaf }
}
if (-not $appVer) { Say 'RUNTIME skip  没有可用版本目录'; return }
Say ('RUNTIME app    版本 ' + $appVer)

$vendor = Join-Path $versRoot "$appVer\resources\vendor"

# ---------- 通用：建联接 + 写 current 指针 ----------
function Link-Runtime([string]$name, [string]$vendorSub, [string]$probeExe, [string[]]$verArgs) {
    $src = Join-Path $vendor $vendorSub
    if (-not (Test-Path -LiteralPath $src)) { Say ('RUNTIME skip  ' + $name + ' vendor 缺失'); return }
    $probe = Join-Path $src $probeExe
    if (-not (Test-Path -LiteralPath $probe)) { Say ('RUNTIME skip  ' + $name + ' 缺少 ' + $probeExe); return }

    # 版本号从可执行文件自身读，不猜
    $ver = ''
    try {
        $out = (& $probe @verArgs 2>&1 | Out-String)
        $m = [regex]::Match($out, '\d+\.\d+(\.\d+)?')
        if ($m.Success) { $ver = $m.Value }
    } catch { }
    if (-not $ver) { $ver = 'vendor' }

    $verRoot = Join-Path $binDir "$name\versions"
    New-Dir $verRoot
    $link = Join-Path $verRoot $ver
    $curFile = Join-Path $verRoot 'current'

    $needLink = $true
    if (Test-Path -LiteralPath $link) {
        $i = Get-Item -LiteralPath $link -Force
        if ($i.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            $t = @($i.Target)
            if ($t.Count -gt 0 -and ([string]$t[0]).TrimEnd('\') -ieq $src.TrimEnd('\')) { $needLink = $false }
        }
    }

    if ($needLink) {
        if (Test-Path -LiteralPath $link) {
            $i = Get-Item -LiteralPath $link -Force
            if ($i.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                & "$env:SystemRoot\System32\cmd.exe" /c rmdir "$link" | Out-Null
            } else {
                Remove-Item -LiteralPath $link -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        try {
            New-Item -ItemType Junction -Path $link -Target $src -ErrorAction Stop | Out-Null
            Say ('RUNTIME link  ' + $name + ' ' + $ver + ' -> vendor')
        } catch {
            # Junction 失败（极少数权限场景）退回复制 -- 慢但可用
            Say ('RUNTIME copy  ' + $name + '（联接失败，改为复制）')
            & "$env:SystemRoot\System32\robocopy.exe" $src $link /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
        }
    } else {
        Say ('RUNTIME ok    ' + $name + ' 已接通')
    }

    $cur = ''
    if (Test-Path -LiteralPath $curFile) { try { $cur = ([System.IO.File]::ReadAllText($curFile)).Trim() } catch { } }
    if ($cur -ne $ver) {
        [System.IO.File]::WriteAllText($curFile, $ver, (New-Object System.Text.UTF8Encoding($false)))
        Say ('RUNTIME cur   ' + $name + ' = ' + $ver)
    }
}

Link-Runtime 'python' 'python' 'python.exe' @('-V')
Link-Runtime 'PortableGit' 'PortableGit' 'cmd\git.exe' @('--version')

# ---------- node：只报告，不解压 ----------
$nodeCur = Join-Path $binDir 'node\versions\current'
$hasNode = $false
if (Test-Path -LiteralPath $nodeCur) {
    $nv = ''
    try { $nv = ([System.IO.File]::ReadAllText($nodeCur)).Trim() } catch { }
    if ($nv -and (Test-Path -LiteralPath (Join-Path $binDir "node\versions\$nv\node.exe"))) { $hasNode = $true }
}
if (-not $hasNode) {
    $zip = Join-Path $vendor 'node.zip'
    if (Test-Path -LiteralPath $zip) {
        Say 'RUNTIME note  node 未就绪（vendor 里有 node.zip），首次启动主程序时会自动解压'
    } else {
        Say 'RUNTIME note  node 未就绪，首次启动主程序时会自动准备'
    }
}

Say 'RUNTIME done'
return
