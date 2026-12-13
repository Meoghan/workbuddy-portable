param(
    [string]$Root = '',
    [switch]$Identity,
    [switch]$Quiet
)

# ============================================================================
#  init-portable.ps1 -- 便携版首次初始化 / 身份自举
#
#  做的事：
#    1. 定位程序根（.wb-portable.marker 上溯，不依赖盘符）
#    2. 生成设备身份：device-id / device-id.machine 写入随机 GUID v4
#       （开源版不携带任何人的固定 ID -- 每块盘第一次跑时各生成一个，
#        服务端据此把这块盘当成一台独立设备，不会和作者或别人的设备撞车）
#    3. 写 portable.conf（设备显示名等可改项）
#    4. 建运行时骨架目录
#    5. 写便携标记 .wb-portable.marker
#
#  纪律：本脚本会被 boot 链同进程 `&` 调用，所以一律 return，绝不 exit。
# ============================================================================

$ErrorActionPreference = 'SilentlyContinue'
$CMP = [System.StringComparison]::OrdinalIgnoreCase

function Say([string]$m) { if (-not $Quiet) { Write-Output $m } }

function Read-Tiny([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return '' }
    try { return ([System.IO.File]::ReadAllText($p)).Trim() } catch { return '' }
}

function Write-Tiny([string]$p, [string]$v) {
    try {
        $dir = Split-Path -Parent $p
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        # UTF-8 无 BOM + LF：这些是数据文件，不是脚本，不受 GBK 纪律约束
        [System.IO.File]::WriteAllText($p, $v, (New-Object System.Text.UTF8Encoding($false)))
        return $true
    } catch { return $false }
}

function Write-Ansi([string]$p, [string]$v) {
    # portable.conf 必须存 ANSI(GBK)：启动器用 cmd 的 for /f 读它，
    # 而 for /f 按当前代码页（chcp 936）解码 -- 存 UTF-8 会让中文变乱码。
    try {
        $dir = Split-Path -Parent $p
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        [System.IO.File]::WriteAllText($p, $v, [System.Text.Encoding]::GetEncoding(936))
        return $true
    } catch { return $false }
}

# ---------- 1. 定位程序根 ----------
if (-not $Root -or $Root.Trim() -eq '') {
    $Root = Split-Path -Parent $PSScriptRoot
    # 从自身往上找标记
    $probe = $Root
    for ($i = 0; $i -lt 3; $i++) {
        if (Test-Path -LiteralPath (Join-Path $probe '.workbuddy\.wb-portable.marker')) { $Root = $probe; break }
        $up = Split-Path -Parent $probe
        if (-not $up -or $up -eq $probe) { break }
        $probe = $up
    }
}
$Root = $Root.TrimEnd('\')
if (-not $Root) { Say 'INIT fail  无法确定程序根'; return }

$data = Join-Path $Root '.workbuddy'
if (-not (Test-Path -LiteralPath $data)) { New-Item -ItemType Directory -Path $data -Force | Out-Null }

# ---------- 2. 设备身份 ----------
$idFile = Join-Path $data 'device-id'
$idMach = Join-Path $data 'device-id.machine'
$guidRx = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'

$cur = Read-Tiny $idFile
$curM = Read-Tiny $idMach

$valid = ($cur -match $guidRx)
if (-not $valid) {
    $newId = ([guid]::NewGuid()).ToString().ToLower()
    Write-Tiny $idFile $newId | Out-Null
    Write-Tiny $idMach $newId | Out-Null
    Say ('INIT identity  new device-id=' + $newId)
    $cur = $newId
}
elseif ($curM -ne $cur) {
    # 两份必须同值：一条路径读文件、一条读环境变量，不一致会让服务端记录打架
    Write-Tiny $idMach $cur | Out-Null
    Say 'INIT identity  device-id.machine 已同步'
}
else {
    Say ('INIT identity  reuse device-id=' + $cur)
}

# ---------- 3. portable.conf ----------
$conf = Join-Path $data 'portable.conf'
if (-not (Test-Path -LiteralPath $conf)) {
    # device_name 默认整行注释掉：默认值写在启动器里（WorkBuddy 便携版），
    # 这里留空就不会因为编码问题把中文写坏。用户要改名时取消注释即可。
    $tmpl = @(
        '# WorkBuddy 便携版配置 -- 首次运行自动生成，可手工修改',
        '#',
        '# 【编码要求】本文件必须存成 ANSI（GBK）。启动器用 cmd 的 for /f 读它，',
        '# 存成 UTF-8 会让中文设备名变乱码。记事本「另存为」选 ANSI 即可。',
        '#',
        '# device_name  设备显示名。手机端「我的设备」列表里看到的就是它。',
        '#              多块盘建议各改一个名字，方便区分。取消下一行注释即启用。',
        '# device_name=我的便携盘',
        '#',
        '# host_lock    1=把设备身份钉死在本盘（推荐）',
        '#              0=跟随主机 MachineGuid（换机即视为新设备）',
        'host_lock=1'
    ) -join "`r`n"
    Write-Ansi $conf ($tmpl + "`r`n") | Out-Null
    Say 'INIT config   portable.conf 已生成（ANSI 编码）'
}

# ---------- 4. 运行时骨架 ----------
$dirs = @(
    '程序', 'data', 'data\temp', 'data\backup',
    'logs', 'workspace', 'AppData', 'localdata'
)
$made = 0
foreach ($d in $dirs) {
    $p = Join-Path $Root $d
    if (-not (Test-Path -LiteralPath $p)) {
        New-Item -ItemType Directory -Path $p -Force | Out-Null
        $made++
    }
}

# ---------- 5. 便携标记 ----------
$marker = Join-Path $data '.wb-portable.marker'
if ((Read-Tiny $marker) -ne $Root) {
    Write-Tiny $marker $Root | Out-Null
    Say 'INIT marker   已写入'
}

if ($made -gt 0) { Say ('INIT layout   补齐 {0} 个目录' -f $made) }

# ---------- 6. 只做身份就到此为止（给 cmd 的首次调用，路径最短） ----------
if ($Identity) { Say 'INIT done (identity only)'; return }

# ---------- 7. 体检摘要 ----------
$versRoot = Join-Path $Root '程序\versions'
$hasApp = $false
$picked = ''
if (Test-Path -LiteralPath $versRoot) {
    foreach ($v in @(Get-ChildItem -LiteralPath $versRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
        if (Test-Path -LiteralPath (Join-Path $v.FullName 'WorkBuddy-app.exe')) { $hasApp = $true; $picked = $v.Name; break }
    }
}

Say ''
Say '  ---------------- 便携版初始化摘要 ----------------'
Say ('  位置      ' + $Root)
Say ('  设备 ID   ' + $cur)
Say ('  配置      ' + $conf)
if ($hasApp) { Say ('  程序      已就绪，版本 ' + $picked) }
else { Say  '  程序      未接入（运行「首次使用.cmd」自动接入，或手动放入 程序\versions\<版本>\）' }
Say '  -------------------------------------------------'
Say ''
return
