param(
    [string]$Root = '',
    [string]$Source = '',
    [ValidateSet('copy', 'link')]
    [string]$Mode = 'copy',
    [switch]$Force,
    [switch]$DryRun,
    [switch]$Quiet
)

# ============================================================================
#  link-app.ps1 -- 把官方 WorkBuddy 程序接入便携版
#
#  为什么需要这一步：本仓库只包含「便携外壳」（启动器、维护脚本、目录约定），
#  不包含 WorkBuddy 本体（约 1.4 GB，且著作权属于官方）。任何使用者需要先
#  在本机安装一次官方版本，再由本脚本把程序接入到 <根>\程序\。
#
#  两种接入方式：
#    copy（默认）  robocopy 整目录复制到 <根>\程序\
#                  -- 独立、干净，升级写的是本盘，原安装不受影响
#                  -- 本地盘约 30-90 秒；U 盘按 3.5 MB/s 约 6-7 分钟
#    link          用目录联接把 <根>\程序\versions 指向源 versions
#                  -- 几乎不占空间，但升级会写回源安装目录，且源目录不能删
#
#  探测顺序（找到第一个合格的就用）：
#    1. -Source 显式指定
#    2. %LOCALAPPDATA%\Programs\WorkBuddy
#    3. %PROGRAMFILES%\WorkBuddy
#    4. %PROGRAMFILES(X86)%\WorkBuddy
#    5. 注册表卸载项里的 InstallLocation
# ============================================================================

$ErrorActionPreference = 'SilentlyContinue'
function Say([string]$m) { if (-not $Quiet) { Write-Output $m } }
function SayAlways([string]$m) { Write-Output $m }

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
$prog = Join-Path $Root '程序'
New-Dir $prog

# ---------- 判断一个目录是不是合格的程序目录 ----------
function Test-AppDir([string]$p) {
    if (-not $p -or -not (Test-Path -LiteralPath $p)) { return $null }
    $versRoot = Join-Path $p 'versions'
    $best = ''
    if (Test-Path -LiteralPath $versRoot) {
        foreach ($v in @(Get-ChildItem -LiteralPath $versRoot -Directory -ErrorAction SilentlyContinue)) {
            if (Test-Path -LiteralPath (Join-Path $v.FullName 'WorkBuddy-app.exe')) {
                if (-not $best -or ([version]($v.Name -replace '[^0-9.]', '') ) -gt ([version]($best -replace '[^0-9.]', ''))) { $best = $v.Name }
            }
        }
    }
    if (-not $best) { return $null }
    return [pscustomobject]@{ Path = $p; Version = $best; Versions = $versRoot }
}

# ---------- 探测已安装的官方程序 ----------
function Find-Installed {
    $cands = @()
    if ($Source -and $Source.Trim() -ne '') { $cands += $Source.Trim() }
    if ($env:LOCALAPPDATA)   { $cands += (Join-Path $env:LOCALAPPDATA 'Programs\WorkBuddy') }
    if ($env:ProgramFiles)   { $cands += (Join-Path $env:ProgramFiles 'WorkBuddy') }
    if (${env:ProgramFiles(x86)}) { $cands += (Join-Path ${env:ProgramFiles(x86)} 'WorkBuddy') }

    # 注册表卸载项
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($k in $keys) {
        foreach ($it in @(Get-ItemProperty $k -ErrorAction SilentlyContinue)) {
            if ($it.DisplayName -and $it.DisplayName -like '*WorkBuddy*' -and $it.InstallLocation) {
                $cands += $it.InstallLocation
            }
        }
    }

    foreach ($c in $cands) {
        if (-not $c) { continue }
        $c = $c.TrimEnd('\').Trim('"')
        $hit = Test-AppDir $c
        if ($hit) { return $hit }
    }
    return $null
}

# ---------- 目标是否已经有程序 ----------
$existing = Test-AppDir $prog
if ($existing -and -not $Force) {
    SayAlways ''
    SayAlways ('  [跳过] 程序已接入：版本 ' + $existing.Version)
    SayAlways ('  路径：' + (Join-Path $existing.Versions $existing.Version))
    SayAlways '  如需重新接入，加 -Force'
    SayAlways ''
    return
}

$hit = Find-Installed
if (-not $hit) {
    SayAlways ''
    SayAlways '  [未找到官方 WorkBuddy 安装]'
    SayAlways ''
    SayAlways '  便携版不含程序本体，请先安装一次官方版本：'
    SayAlways '    1. 访问 https://www.workbuddy.cn 下载 Windows 版并安装'
    SayAlways '    2. 安装完成后重新运行本脚本（或双击「首次使用.cmd」）'
    SayAlways ''
    SayAlways '  已经有一份程序目录想在未安装的机器上使用，可以直接指定：'
    SayAlways ('    powershell -File "' + (Join-Path $PSScriptRoot 'link-app.ps1') + '" -Source "D:\某处\WorkBuddy"')
    SayAlways ''
    return
}

SayAlways ''
SayAlways ('  [找到] ' + $hit.Path)
SayAlways ('         版本 ' + $hit.Version)
SayAlways ('  方式   ' + $Mode)
if ($DryRun) { SayAlways '  （演练模式，不做任何改动）'; return }

# ---------- 接入 ----------
$srcSize = 0
try {
    $srcSize = [math]::Round((Get-ChildItem -LiteralPath $hit.Path -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum / 1MB, 0)
} catch { }

# ---------- 空间预检：写满盘会留下半残版本目录，比直接报错更难查 ----------
if ($Mode -ne 'link') {
    try {
        $needMB = [math]::Round($srcSize * 1.15, 0) + 64
        $drvName = $Root.Substring(0, 1)
        $drv = Get-PSDrive -Name $drvName -ErrorAction Stop
        if ($drv -and $drv.Free -gt 0 -and [math]::Round($drv.Free / 1MB, 0) -lt $needMB) {
            SayAlways ('  [空间不足] ' + $drvName + ': 剩余 ' + [math]::Round($drv.Free / 1MB, 0) + ' MB，本次需要约 ' + $needMB + ' MB')
            SayAlways '  请先清理空间，或改用 -Mode link（省空间，代价：升级会写回源目录）。'
            SayAlways ''
            return
        }
    } catch { }
}

if ($Mode -eq 'link') {
    # 联接 versions，launcher 与小文件复制过来（它们很小，且升级要写 installRoot）
    $dstVers = Join-Path $prog 'versions'
    if (Test-Path -LiteralPath $dstVers) {
        $it = Get-Item -LiteralPath $dstVers -Force
        if ($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { & "$env:SystemRoot\System32\cmd.exe" /c rmdir "$dstVers" | Out-Null }
        elseif ($it -is [System.IO.DirectoryInfo]) { Remove-Item -LiteralPath $dstVers -Recurse -Force -ErrorAction SilentlyContinue }
    }
    & "$env:SystemRoot\System32\cmd.exe" /c mklink /J "$dstVers" "$($hit.Versions)" | Out-Null
    if ($LASTEXITCODE -ne 0) { SayAlways '  [失败] 建立联接失败（可能需要管理员或目标已存在）'; return }
    # 这份清单必须与 verify-layout.py 的 PROG_FILES、启动器 :relocate 的清单三方一致。
    # 曾经漏了 WorkBuddyShareTarget.msix，link 模式接完 verify-layout 必报 FAIL。
    foreach ($f in @('WorkBuddy.exe', 'Uninstall WorkBuddy.exe', 'WorkBuddyUpdateService.exe', 'RepairApp.exe', 'RepairApp.exe.config', 'WorkBuddyShareTarget.msix', 'activation.record')) {
        $s = Join-Path $hit.Path $f
        if (Test-Path -LiteralPath $s) { Copy-Item -LiteralPath $s -Destination (Join-Path $prog $f) -Force }
    }
    $st = Join-Path $hit.Path 'share-target'
    if (Test-Path -LiteralPath $st) { Copy-Item -LiteralPath $st -Destination (Join-Path $prog 'share-target') -Recurse -Force }
    SayAlways '  [完成] 已联接。注意：此模式下主程序升级会写回源安装目录。'
}
else {
    # copy：整目录 robocopy
    SayAlways ('  正在复制约 ' + $srcSize + ' MB（本地盘 30-90 秒，U 盘按 3.5 MB/s 约 6-7 分钟）...')
    $rcArgs = @($hit.Path, $prog, '/E', '/R:2', '/W:1', '/NFL', '/NDL', '/NJH', '/NJS', '/NP')
    $out = & "$env:SystemRoot\System32\robocopy.exe" @rcArgs 2>&1
    $rc = $LASTEXITCODE
    if ($rc -ge 8) {
        SayAlways ('  [失败] robocopy 返回 ' + $rc)
        $out | Select-Object -Last 12 | ForEach-Object { SayAlways ('    ' + $_) }
        return
    }
    SayAlways '  [完成] 已复制'
}

$after = Test-AppDir $prog
if ($after) {
    SayAlways ('  [校验] 版本 ' + $after.Version + ' 已可用')

    if ($Mode -ne 'link') {
        # 只查 exe 存在是不够的：robocopy 中途失败时 WorkBuddy-app.exe 往往已经拷到，
        # 选版会选中这个不完整版本，表现为启动后白屏 / 立刻退出。
        # 这里比对「文件数 + 总字节」，判据与 portable-local.ps1 的 Copy-Tree 一致。
        try {
            $srcFiles = @(Get-ChildItem -LiteralPath $hit.Path -Recurse -File -Force -ErrorAction SilentlyContinue)
            $dstFiles = @(Get-ChildItem -LiteralPath $prog -Recurse -File -Force -ErrorAction SilentlyContinue |
                          Where-Object { $_.Name -ne '.gitkeep' })
            $srcSum = ($srcFiles | Measure-Object -Property Length -Sum).Sum
            $dstSum = ($dstFiles | Measure-Object -Property Length -Sum).Sum
            if ($srcFiles.Count -ne $dstFiles.Count -or $srcSum -ne $dstSum) {
                SayAlways ('  [警告] 复制不完整：源 {0} 个文件 / {1} B，目标 {2} 个 / {3} B' -f $srcFiles.Count, $srcSum, $dstFiles.Count, $dstSum)
                SayAlways '  多半是中途失败、盘满或被安全软件拦截。腾出空间后加 -Force 重跑本脚本。'
                SayAlways ''
                return
            }
            SayAlways ('  [完整] {0} 个文件、{1} MB 已核对' -f $dstFiles.Count, [math]::Round($dstSum / 1MB, 0))
        } catch { }
    }

    SayAlways ('  现在可以双击 WorkBuddy.lnk 或 启动器\启动 WorkBuddy.cmd')
} else {
    SayAlways '  [警告] 复制完成但没校验到 WorkBuddy-app.exe，请检查源目录结构'
}
SayAlways ''
return
