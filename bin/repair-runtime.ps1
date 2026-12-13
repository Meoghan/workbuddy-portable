param(
    [string]$Root
)

# 用途：U 盘盘符变化、或 .workbuddy\binaries 下的运行时损坏时，把运行时自动恢复成可用。
#   1) 失效的 junction 重指到当前盘（不复制）；
#   2) 运行时文件缺失（例如联接目标已不存在）时，从 versions\<版本>\resources\vendor 复制真实副本。
# 只动 .workbuddy\binaries，不碰程序本体、不碰数据库、不碰工作区。
# 正常时无任何输出。

$ErrorActionPreference = 'SilentlyContinue'

if (-not $Root) {
    # 程序根 = 启动器所在目录。扁平化后即 <盘>:\WorkBuddy。
    # PSScriptRoot = <根>\bin，Parent 一次正好是根；启动器另外传 -Root "%ROOT%"。
    # 2026-12-09 教训：早期多退了一层（app\ 布局时代码），拼出 <盘>:\app\.workbuddy
    # 每次启动重写配置，插件路径全废。改这里务必核对程序根到底在哪一层。
    $Root = Split-Path $PSScriptRoot -Parent
}
$Root = $Root.TrimEnd('\')

$bin = Join-Path $Root '.workbuddy\binaries'
# 注意：这里不要因为 binaries 缺失就 exit——后面的工作区/路径修复与运行时无关，仍需执行。
# 第 1、2 步内部都用 Test-Path 自行判断，binaries 不存在时自然跳过。

$changed = 0

# ---------- 1) 失效联接：重指到当前盘 ----------
$links = Get-ChildItem -LiteralPath $bin -Recurse -Force -Directory |
         Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }

foreach ($l in $links) {
    $old = @($l.Target) | Select-Object -First 1
    if (-not $old) { continue }
    if (Test-Path -LiteralPath $old) { continue }          # 健康，不动

    $m = [regex]::Match($old, '\\WorkBuddy\\(.*)$')
    if (-not $m.Success) { continue }
    if (-not $l.Parent.FullName.StartsWith($Root, 'OrdinalIgnoreCase')) { continue }

    $new = Join-Path $Root $m.Groups[1].Value
    if (-not (Test-Path -LiteralPath $new)) { continue }

    try {
        Remove-Item -LiteralPath $l.FullName -Force -ErrorAction Stop
        New-Item -ItemType Junction -Path $l.FullName -Target $new -ErrorAction Stop | Out-Null
        Write-Output ("RELINK  " + $l.FullName + "  ->  " + $new)
        $changed++
    } catch {
        Write-Output ("FAIL    " + $l.FullName + "  " + $_.Exception.Message)
    }
}

# ---------- 2) 自愈：运行时缺失就从 vendor 复制真实副本 ----------
$vendor = $null
$vdir = Join-Path $Root '程序\versions'
if (-not (Test-Path -LiteralPath $vdir)) { $vdir = Join-Path $Root 'versions' }
if (Test-Path -LiteralPath $vdir) {
    foreach ($d in (Get-ChildItem -LiteralPath $vdir -Directory | Sort-Object Name -Descending)) {
        $v = Join-Path $d.FullName 'resources\vendor'
        if ((Test-Path -LiteralPath (Join-Path $v 'python')) -and
            (Test-Path -LiteralPath (Join-Path $v 'PortableGit'))) {
            $vendor = $v
            break
        }
    }
}

if ($vendor) {
    $items = @(
        @{ Src = 'python';      Probe = 'python.exe';   VersDir = 'python\versions' },
        @{ Src = 'PortableGit'; Probe = 'cmd\git.exe';  VersDir = 'PortableGit\versions' }
    )

    foreach ($it in $items) {
        $versDir = Join-Path $bin $it.VersDir
        if (-not (Test-Path -LiteralPath $versDir)) { continue }

        # 目标版本目录：优先按 current 指针，否则取名称最大的一个
        $target = $null
        $curFile = Join-Path $versDir 'current'
        if (Test-Path -LiteralPath $curFile) {
            $v = (Get-Content -LiteralPath $curFile -Raw).Trim()
            if ($v) { $target = Join-Path $versDir $v }
        }
        if (-not $target -or -not (Test-Path -LiteralPath $target)) {
            $cand = Get-ChildItem -LiteralPath $versDir -Directory | Sort-Object Name -Descending |
                    Select-Object -First 1
            if ($cand) { $target = $cand.FullName }
        }
        if (-not $target) { continue }

        if (Test-Path -LiteralPath (Join-Path $target $it.Probe)) { continue }   # 健康，不动

        # 断链：先摘掉再复制，避免往联接里写
        $item = Get-Item -LiteralPath $target -Force
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            try { [System.IO.Directory]::Delete($target, $false) } catch { }
        }

        $src = Join-Path $vendor $it.Src
        Write-Output ("REBUILD " + $target + "  <-  " + $src)
        robocopy $src $target /E /R:1 /W:1 /NFL /NDL /NP /NJH /NJS | Out-Null
        $changed++
    }
}

# ---------- 3) 工作区指向当前盘 ----------
$cfgDir = Join-Path $Root '.workbuddy\app'
$cfg    = Join-Path $cfgDir 'app-config.json'
$ws     = Join-Path $Root 'workspace'

if ((Test-Path -LiteralPath $cfg) -and (Test-Path -LiteralPath $ws)) {
    try {
        $json = [System.IO.File]::ReadAllText($cfg) | ConvertFrom-Json
        if ($json.defaultWorkspacePath -ne $ws) {
            $bak = "$cfg.bak"
            if (-not (Test-Path -LiteralPath $bak)) {
                Copy-Item -LiteralPath $cfg -Destination $bak -Force
            }
            $json | Add-Member -NotePropertyName defaultWorkspacePath -NotePropertyValue $ws -Force
            $out = $json | ConvertTo-Json -Depth 10
            [System.IO.File]::WriteAllText($cfg, $out, (New-Object System.Text.UTF8Encoding($false)))
            Write-Output ("WORKSPACE " + $ws)
        }
    } catch { }
}

# ---------- 4) 状态文件里写死的旧盘符 ----------
# 扩展/插件/技能记录会把安装时的绝对路径存下来。换盘符后这些路径指向旧盘，
# daemon 读到时可能直接 Fatal（例如：Extension release directory is outside the store）。
# 这里只替换 <盘符>:\WorkBuddy 这一段前缀，其余内容与转义格式原样保留。
$drive     = $Root.Substring(0, 1)
$stateDirs = @('.workbuddy\app', '.workbuddy\extensions', '.workbuddy\plugins',
               '.workbuddy\connectors', '.workbuddy\storage', '.workbuddy\skills') |
             ForEach-Object { Join-Path $Root $_ }

$targets = @()
# 顶层 json 只看一层，避免扫到 cache / workspace / binaries
$targets += Get-ChildItem -LiteralPath (Join-Path $Root '.workbuddy') -File -Filter *.json -Force -ErrorAction SilentlyContinue
foreach ($d in $stateDirs) {
    if (-not (Test-Path -LiteralPath $d)) { continue }
    $targets += Get-ChildItem -LiteralPath $d -Recurse -Depth 2 -File -Filter *.json -Force -ErrorAction SilentlyContinue
}
$targets = $targets | Where-Object {
    $_.Length -lt 1MB -and $_.Name -notlike '*.bak' -and $_.FullName -notmatch '\\cache\\'
} | Sort-Object FullName -Unique

# 保留原有反斜杠个数：JSON 里是双反斜杠，纯文本里是单反斜杠
$rx = [regex]'([A-Za-z]):(\\+)WorkBuddy'
$ev = [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $drive + ':' + $m.Groups[2].Value + 'WorkBuddy' }

foreach ($f in $targets) {
    try {
        $t = [System.IO.File]::ReadAllText($f.FullName)
        if ($t -notmatch '[A-Za-z]:\\+WorkBuddy') { continue }
        $n = $rx.Replace($t, $ev)
        if ($n -eq $t) { continue }
        Copy-Item -LiteralPath $f.FullName -Destination ($f.FullName + '.bak') -Force -ErrorAction SilentlyContinue
        [System.IO.File]::WriteAllText($f.FullName, $n, (New-Object System.Text.UTF8Encoding($false)))
        Write-Output ("REPATH  " + $f.FullName)
        $changed++
    } catch { }
}

# ---------- 5) 状态文件里写死的"别的配置根" ----------
# 从别的机器 / 别的安装位置带过来的配置，会把 C:\Users\<用户>\.workbuddy 这类
# 本机版配置根写进记录里。便携版读到会判定"在仓库之外"，harness 插件反复报错，
# 表现为：界面能开、模型不触发、发消息无响应。
# 这里把任意 <盘符>:\<路径>\.workbuddy 前缀统一归一到当前这个 .workbuddy 根。
$DS = '\'
$DD = '\' + '\'
# 必须是完整根目录，不能只取 Leaf。
# 2026-12-09 事故：程序搬进 app\ 后 Root=<根>\app，Leaf 变成 "app"，
# 拼出来的目标是 <盘>:\app\.workbuddy（少了 WorkBuddy\），45 条插件安装路径全被写坏，
# daemon 校验 "outside the store" 后退出，界面全白。每次启动都会重犯一次。
$rootPrefix = $Root

foreach ($f in $targets) {
    try {
        $t = [System.IO.File]::ReadAllText($f.FullName)

        # 按该文件实际使用的反斜杠风格选分隔符，避免把 JSON 转义改坏
        if ($t.Contains($DD + '.workbuddy')) { $sepStr = $DD } else { $sepStr = $DS }
        $sep = [regex]::Escape($sepStr)

        $rx5 = [regex]("(?<![A-Za-z0-9_])([A-Za-z]):" + $sep + "[^`"]*?" + $sep + "\.workbuddy")
        if (-not $rx5.IsMatch($t)) { continue }

        $rep5 = $Root.Replace('\', $sepStr) + $sepStr + '.workbuddy'
        # 注意：$Root 里是单反斜杠，目标风格可能是双反斜杠（JSON 转义）。
        # 直接拼 $Root 会得到 E:\WorkBuddy\app\\.workbuddy 这种非法混合转义，
        # 必须先把 $Root 的每个反斜杠换成同一种风格。
        $n = $rx5.Replace($t, $rep5)
        if ($n -eq $t) { continue }

        $bak = $f.FullName + '.bak'
        if (-not (Test-Path -LiteralPath $bak)) {
            Copy-Item -LiteralPath $f.FullName -Destination $bak -Force -ErrorAction SilentlyContinue
        }
        [System.IO.File]::WriteAllText($f.FullName, $n, (New-Object System.Text.UTF8Encoding($false)))
        Write-Output ("REROOT  " + $f.FullName)
        $changed++
    } catch { }
}

# ---------- 6) 设备身份纠正 ----------
# 应用默认会把 .workbuddy\device-id 直接改写成当前机器的 MachineGuid
# （HKLM\SOFTWARE\Microsoft\Cryptography\MachineGuid）。
# 换机器、或机房还原卡重建 MachineGuid 之后它就轮换一次，服务端视为新设备：
# 表现为「每次都要重新登录」+「历史会话不显示」（日志里 DEVICE_ID_RESET / migrated=0）。
# 启动器已用 WORKBUDDY_DEVICE_ID 钉死，这里做兜底：万一从别的入口启动过应用，
# 下次走启动器时把两个文件纠回「本盘自己的 ID」。
# 基准值就是 device-id 文件本身（首次由 init-portable.ps1 随机生成），
# 开源版代码里不出现任何人的固定 ID。
$devId = ''
$idRef = Join-Path $Root '.workbuddy\device-id'
if (Test-Path -LiteralPath $idRef) { try { $devId = ([System.IO.File]::ReadAllText($idRef)).Trim() } catch { } }
if (-not $devId) {
    $initScript = Join-Path $Root 'bin\init-portable.ps1'
    if (Test-Path -LiteralPath $initScript) { try { & $initScript -Root $Root -Identity -Quiet } catch { } }
    if (Test-Path -LiteralPath $idRef) { try { $devId = ([System.IO.File]::ReadAllText($idRef)).Trim() } catch { } }
}
$devFiles = @(
    (Join-Path $Root '.workbuddy\device-id'),
    (Join-Path $Root '.workbuddy\device-id.machine')
)

foreach ($f in $devFiles) {
    if (-not $devId) { break }
    try {
        $cur = ''
        if (Test-Path -LiteralPath $f) {
            $cur = ([System.IO.File]::ReadAllText($f)).Trim()
        }
        if ($cur -eq $devId) { continue }
        [System.IO.File]::WriteAllText($f, $devId, (New-Object System.Text.UTF8Encoding($false)))
        Write-Output ("DEVID   " + $f + "  '" + $cur + "' -> '" + $devId + "'")
        $changed++
    } catch { }
}

# ---------- 7) 换盘符后的路径归一（会话 cwd / 项目目录 / 快照 json） ----------
# workbuddy.db 的 sessions.cwd、workspaces.path、projects\<盘符键> 目录名、侧栏快照
# 里存的都是绝对路径。换机器后盘符一变（机房 F:、家里 E:），历史对话仍能读，
# 但 cwd 指向不存在的旧盘符目录，主进程解析成 "/"，发消息即报
# 「抱歉，发生未知错误暂无响应」——从此无法继续任何旧对话。
# 必须在应用启动前改：应用运行时数据库被占用，而且它会把旧值写回。
$fixer = Join-Path $Root 'bin\fix-drive-paths.py'
$py = $null
$pydir = Join-Path $Root '.workbuddy\binaries\python\versions'
if (Test-Path -LiteralPath $pydir) {
    $cand = @(Get-ChildItem -LiteralPath $pydir -Directory | Sort-Object Name -Descending |
              ForEach-Object { Join-Path $_.FullName 'python.exe' } |
              Where-Object { Test-Path -LiteralPath $_ })
    if ($cand.Count -gt 0) { $py = $cand[0] }
}

if ((Test-Path -LiteralPath $fixer) -and $py) {
    try {
        $out = & $py $fixer --root $Root 2>&1
        if ($out) {
            $out | Where-Object { $_ -match '^(DB|DIR|JSON|WARN|SKIP|DRIVEFIX)' } |
                   ForEach-Object { Write-Output $_ }
            $changed++
        }
    } catch { }
}

# ---------- 8) 根目录快捷方式：目标/工作目录/图标的盘符跟着当前盘走 ----------
# .lnk 里存的是绝对路径（LocalBasePath、WorkingDirectory、IconLocation）。
# 在机房做成快捷方式时是 F:，回家插上变 E: —— 快捷方式本身还能靠卷序列号找到目标，
# 但 IconLocation 指向的 .ico 找不到，Explorer 就显示成白纸/未知图标。
# .lnk 不能用 WScript.Shell 改（会被安全策略拦），这里直接按字节把盘符改掉：
# 长度不变，其余结构（含 LinkInfo / ExtraData 块）原样保留。
$driveLetter = $Root.Substring(0, 1)

# 要扫三处：程序根 app\、外层的 <盘>:\WorkBuddy、以及驱动器根。
# 2026-12-08 踩过的坑：U 盘根目录还放着另一个旧的 .lnk，它的
# IconLocation 里是别的盘符 + 已改名的图标，
# 而这里只扫 $Root，于是每次自愈都漏掉它，用户看到的永远是白纸图标。
# 2026-12-09 补充：$Root 是 app\，目录内的 lnk 在外层，必须单独加进来。
$lnkDirs = @($Root)
$outerRoot = Split-Path $Root -Parent
if ($outerRoot -and (Test-Path -LiteralPath $outerRoot)) { $lnkDirs += $outerRoot }
$driveRoot = $Root.Substring(0, 2) + '\'
foreach ($d in @($driveRoot)) {
    if ((Test-Path -LiteralPath $d) -and ($lnkDirs -notcontains $d.TrimEnd('\'))) {
        $lnkDirs += $d
    }
}
$lnkDirs = @($lnkDirs | Select-Object -Unique)

$lnkPad = @()
foreach ($d in $lnkDirs) {
    $lnkPad += @(Get-ChildItem -LiteralPath $d -File -Filter *.lnk -Force -ErrorAction SilentlyContinue)
}

# 旧图标名曾叫 workbuddy-mono.ico，后来为了绕开 Explorer 的路径级图标缓存
# 改成了 workbuddy-mono-bw.ico。这里只报告不改：变长改写 StringData 风险高，
# 真遇到了手工改一次即可。
$staleIcon = [System.Text.Encoding]::Unicode.GetBytes('workbuddy-mono.ico')
$staleIconA = [System.Text.Encoding]::ASCII.GetBytes('workbuddy-mono.ico')

# 2026-12-09 图标全白事故：IconLocation 被写成 'x.ico,0'。
# [MS-SHLLINK] 规定 IconLocation 只能是纯路径，图标序号属于 Header.IconIndex；
# 带逗号时 Windows 把整个串当文件名查 -> 找不到 -> 退化成默认白纸图标。
# 等长字节替换改不了长度，只能交给 Python 重建；下面先廉价探测再决定是否调用，
# 正常情况（无逗号）不产生任何开销。
$iconNameU = [System.Text.Encoding]::Unicode.GetBytes('workbuddy-mono-bw.ico')
$commaZero = [byte[]](0x2C, 0x00, 0x30, 0x00)   # UTF-16 ",0"
$iconBad = $false

function Find-Bytes([byte[]]$buf, [byte[]]$pat) {
    if ($pat.Length -eq 0 -or $buf.Length -lt $pat.Length) { return -1 }
    for ($i = 0; $i -le ($buf.Length - $pat.Length); $i++) {
        $hit = $true
        for ($k = 0; $k -lt $pat.Length; $k++) {
            if ($buf[$i + $k] -ne $pat[$k]) { $hit = $false; break }
        }
        if ($hit) { return $i }
    }
    return -1
}

function Update-LnkDrive([byte[]]$buf, [byte[]]$pat, [int]$step) {
    $n = 0
    $i = 0
    while ($i -le ($buf.Length - $pat.Length)) {
        $hit = $true
        for ($k = 0; $k -lt $pat.Length; $k++) {
            if ($buf[$i + $k] -ne $pat[$k]) { $hit = $false; break }
        }
        if ($hit) {
            $li = $i - $step
            if ($li -ge 0) {
                $c = $buf[$li]
                $isUpper = ($c -ge 0x41 -and $c -le 0x5A)
                $isLower = ($c -ge 0x61 -and $c -le 0x7A)
                if ($isUpper -or $isLower) {
                    if ($isUpper) { $new = [byte][char]$driveLetter.ToUpper() }
                    else { $new = [byte][char]$driveLetter.ToLower() }
                    if ($buf[$li] -ne $new) { $buf[$li] = $new; $n++ }
                }
            }
            $i += $pat.Length
        } else {
            $i++
        }
    }
    return $n
}

$ansiPat = [System.Text.Encoding]::ASCII.GetBytes(':\WorkBuddy')
$utf16Pat = [System.Text.Encoding]::Unicode.GetBytes(':\WorkBuddy')

foreach ($lnk in $lnkPad) {
    try {
        $buf = [System.IO.File]::ReadAllBytes($lnk.FullName)
        $n1 = Update-LnkDrive $buf $ansiPat 1
        $n2 = Update-LnkDrive $buf $utf16Pat 2
        if (($n1 + $n2) -gt 0) {
            # 备份放 app\data\temp\lnk-backup，根目录只留快捷方式 + app\
            $lnkBakDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'data\temp\lnk-backup'
            if (-not (Test-Path -LiteralPath $lnkBakDir)) {
                New-Item -ItemType Directory -Path $lnkBakDir -Force | Out-Null
            }
            $bak = Join-Path $lnkBakDir ($lnk.Name + '.bak')
            if (-not (Test-Path -LiteralPath $bak)) {
                Copy-Item -LiteralPath $lnk.FullName -Destination $bak -Force -ErrorAction SilentlyContinue
            }
            [System.IO.File]::WriteAllBytes($lnk.FullName, $buf)
            Write-Output ("LNK     " + $lnk.FullName + "  盘符 -> " + $driveLetter + ":  (" + ($n1 + $n2) + " 处)")
            $changed++
        }
        # 图标指向已废弃的文件名时给出提示（不改，避免变长改写把结构弄坏）
        if ((Find-Bytes $buf $staleIcon) -ge 0 -or (Find-Bytes $buf $staleIconA) -ge 0) {
            if (-not (Test-Path -LiteralPath (Join-Path $Root 'workbuddy-mono.ico'))) {
                Write-Output ("WARN    " + $lnk.FullName + "  图标仍指向已删除的 workbuddy-mono.ico")
            }
        }
        # 探测 IconLocation 是否被写成 'xxx.ico,0'
        $ip = Find-Bytes $buf $iconNameU
        if ($ip -ge 0) {
            $iq = $ip + $iconNameU.Length
            if (($iq + 4) -le $buf.Length) {
                $hitC = $true
                for ($k = 0; $k -lt 4; $k++) {
                    if ($buf[$iq + $k] -ne $commaZero[$k]) { $hitC = $false; break }
                }
                if ($hitC) { $iconBad = $true }
            }
        }
    } catch { }
}

# ---------- 8b) 图标路径带 ',N' 时用 Python 重建快捷方式 ----------
# 重建会改变 StringData 长度，PowerShell 的等长字节改写做不到，只能整体重写。
# 优先用本盘自带的 python（$py，第 7 段已解析），保证换台没装 Python 的机器也能修；
# 实在没有就跳过：上面的盘符替换已保证换盘后图标不至于完全失效。
if ($iconBad) {
    $pyForLnk = $py
    if (-not $pyForLnk) {
        $c = Get-Command python -ErrorAction SilentlyContinue
        if ($c -and $c.Source -notmatch 'WindowsApps') { $pyForLnk = $c.Source }
    }
    $lnkFixer = Join-Path $PSScriptRoot 'fix-lnk-icon.py'
    if ($pyForLnk -and (Test-Path -LiteralPath $lnkFixer)) {
        & $pyForLnk $lnkFixer --quiet
        if ($LASTEXITCODE -eq 0) {
            Write-Output ("LNK     图标路径已修正（去掉 ,N 后缀）")
        } else {
            Write-Output ("WARN    快捷方式图标重建失败，见 " + $lnkFixer)
        }
    } else {
        Write-Output ("WARN    快捷方式图标路径含 ',N'，但本机无可用 Python，无法重建")
    }
}

return
