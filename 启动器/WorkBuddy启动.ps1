param(
    [string]$Snapshot = '',
    [string]$SnapState = 'run',
    [switch]$NoLaunch,
    [switch]$NoFade
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ---------------------------------------------------------------- 定位
$SELF = $PSScriptRoot
$ROOT = Split-Path $SELF -Parent
$MARKER = Join-Path $ROOT '.workbuddy\.wb-portable.marker'
if (Test-Path -LiteralPath $MARKER) {
    $ROOT = (Get-Content -LiteralPath $MARKER -TotalCount 1).Trim()
}
$CMD = Join-Path $SELF '启动 WorkBuddy.cmd'
$ICO = Join-Path $SELF 'workbuddy-mono-bw.ico'
$TRACE = $env:WB_SPLASH_TRACE

# ---------------------------------------------------------------- 配色
$C_BG1   = [Drawing.Color]::FromArgb(255, 10, 12, 17)
$C_BG2   = [Drawing.Color]::FromArgb(255, 22, 27, 38)
$C_LINE  = [Drawing.Color]::FromArgb(28, 255, 255, 255)
$C_ACC1  = [Drawing.Color]::FromArgb(255, 78, 116, 255)
$C_ACC2  = [Drawing.Color]::FromArgb(255, 157, 92, 255)
$C_WHITE = [Drawing.Color]::FromArgb(255, 240, 243, 250)
$C_SUB   = [Drawing.Color]::FromArgb(255, 138, 147, 166)
$C_DIM   = [Drawing.Color]::FromArgb(255, 74, 82, 99)
$C_PALE  = [Drawing.Color]::FromArgb(255, 126, 135, 152)
$C_TXT   = [Drawing.Color]::FromArgb(255, 176, 185, 202)
$C_OK    = [Drawing.Color]::FromArgb(255, 52, 211, 153)
$C_BAD   = [Drawing.Color]::FromArgb(255, 248, 113, 113)

$W = 600
$H = 360
$PAD = 36

# 阶段数与启动器 cmd 里的 [UI] stage 编号一一对应（1..4）。
# 原来 6 段，其中「结束旧实例 / 运行时自愈 / 挂接数据目录 / cookie 密钥」
# 都已经合并进 cmd 的一次 boot-prep 调用（闸门命中时 0.4 秒跑完），
# 拆成三段只会让进度条卡在原地反复闪，所以并成一段。
$STAGES = @(
    '准备运行时',
    '资源预热',
    '拉起主程序',
    '等待界面就绪'
)

# ---------------------------------------------------------------- 高 DPI
# 本机 150% 缩放（AppliedDPI=144，Electron 也报 device-scale-factor=1.5）。
# powershell.exe 的清单没有声明 dpiAware，于是 Windows 把整个卡片窗口按 1.5 倍
# 做位图拉伸显示：字发虚，而且每次重绘系统都要重新插值合成 —— 视觉上就是
# 「窗口连同文字一直在抖」。SetProcessDPIAware() 只能在建窗之前调，只能靠 P/Invoke。
# 把这段调用编译成助手 DLL 缓存在盘上：首次 400~600ms，之后 LoadFrom 约 10ms。
# 编译失败（杀软拦截 / 目录只读）就整段退化：SC=1，窗口按原来的拉伸方式显示，不影响使用。
$script:SC = 1.0
$script:dpiOk = $false
$dpiBin = Join-Path $ROOT 'bin'
if (-not (Test-Path -LiteralPath $dpiBin)) { $dpiBin = $SELF }
$dpiDll = Join-Path $dpiBin 'wbui.dll'
$dpiSrc = @'
using System;
using System.Runtime.InteropServices;
public static class WbUi
{
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetProcessDPIAware();
    public static bool Enable()
    {
        try { return SetProcessDPIAware(); } catch { return false; }
    }
}
'@
if (-not (Test-Path -LiteralPath $dpiDll)) {
    $dpiTmp = $dpiDll + '.tmp'
    try {
        Add-Type -TypeDefinition $dpiSrc -OutputAssembly $dpiTmp -OutputType Library -ErrorAction Stop
        Move-Item -LiteralPath $dpiTmp -Destination $dpiDll -Force -ErrorAction Stop
    } catch {
        try { if (Test-Path -LiteralPath $dpiTmp) { Remove-Item -LiteralPath $dpiTmp -Force } } catch {}
    }
}
if (Test-Path -LiteralPath $dpiDll) {
    try {
        [void][Reflection.Assembly]::LoadFrom($dpiDll)
        if ([WbUi]::Enable()) {
            $script:dpiOk = $true
            $gDpi = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
            $dv = [single]$gDpi.DpiX
            $gDpi.Dispose()
            if ($dv -ge 96) { $script:SC = [Math]::Min(2.5, [Math]::Round($dv / 96.0, 2)) }
        }
    } catch { $script:dpiOk = $false }
}
# SW/SH = 窗口与离屏位图的物理像素尺寸；所有绘制仍用 600x360 逻辑坐标，
# 由 Graphics.ScaleTransform 放大到物理分辨率后矢量重绘（不是位图拉伸）。
$SW = [int][Math]::Round($W * $script:SC)
$SH = [int][Math]::Round($H * $script:SC)

# ---------------------------------------------------------------- 画笔工具
$script:fTitle = New-Object Drawing.Font('Microsoft YaHei UI', 20, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)
$script:fSub   = New-Object Drawing.Font('Microsoft YaHei UI', 14, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
$script:fStage = New-Object Drawing.Font('Microsoft YaHei UI', 13, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
$script:fStageB= New-Object Drawing.Font('Microsoft YaHei UI', 13, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)
$script:fTiny  = New-Object Drawing.Font('Consolas', 12, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
$script:fTinyY = New-Object Drawing.Font('Microsoft YaHei UI', 12, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
$script:fW     = New-Object Drawing.Font('Microsoft YaHei UI', 30, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)

function New-Round([single]$x, [single]$y, [single]$w, [single]$h, [single]$r) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    if ($d -gt $w) { $d = $w }
    if ($d -gt $h) { $d = $h }
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}

# ---------------------------------------------------------------- 分层绘制
# U 盘机器上，用 PowerShell 每帧重建「全幅线性渐变 + PathGradientBrush 柔光 +
# 抗锯齿圆角路径 + 图标块」要 100ms 以上，而 33ms 定时器根本追不上：
# 帧率在 3~20fps 之间乱跳，进度条的脉冲与流光一跳一跳 —— 用户看到的就是闪烁。
# 现在把这一整块只在 State 变化时画一次，存进 base 位图；每帧只做一次位图拷贝，
# 再叠动态文字与进度条。单帧从 100ms+ 降到 10ms 级别，帧率稳定，闪烁消失。
function Draw-Base([Drawing.Graphics]$g, [int]$W, [int]$H, [hashtable]$S) {

    $g.SmoothingMode = 'AntiAlias'
    $g.InterpolationMode = 'HighQualityBicubic'
    $g.PixelOffsetMode = 'HighQuality'
    # 逻辑坐标 600x360 -> 物理像素：整体矢量放大，文字跟着变清晰。
    # 缩放后的文本用 AntiAliasGridFit（ClearType 的子像素假设在世界变换下不成立，会有彩边）。
    if ($script:SC -ne 1) {
        $g.ScaleTransform($script:SC, $script:SC)
        $g.TextRenderingHint = 'AntiAliasGridFit'
    } else {
        $g.TextRenderingHint = 'ClearTypeGridFit'
    }

    $acc = $C_ACC1
    if ($S.State -eq 'ok')   { $acc = $C_OK }
    if ($S.State -eq 'fail') { $acc = $C_BAD }

    # ---- 窗体底
    $outer = New-Round 0 0 ($W - 1) ($H - 1) 16
    # 渐变向量必须覆盖整个画面，否则超出部分用末端纯色，会留一道硬边
    $lg = New-Object Drawing.Drawing2D.LinearGradientBrush(
        (New-Object Drawing.Point(0, 0)),
        (New-Object Drawing.Point(0, $H)),
        $C_BG1, $C_BG2)
    $g.FillPath($lg, $outer)
    $lg.Dispose()

    # ---- 顶部一抹强调色
    $g.SetClip($outer)
    $tg = New-Object Drawing.Drawing2D.LinearGradientBrush(
        (New-Object Drawing.Point(0, 0)),
        (New-Object Drawing.Point($W, 0)),
        [Drawing.Color]::FromArgb(200, $acc.R, $acc.G, $acc.B),
        [Drawing.Color]::FromArgb(0, $C_ACC2.R, $C_ACC2.G, $C_ACC2.B))
    $g.FillRectangle($tg, 0, 0, $W, 2)
    $tg.Dispose()

    # ---- 左上角柔光（整圆都在画面内，边缘渐隐，不留硬边）
    $glow = New-Object Drawing.Drawing2D.GraphicsPath
    $glow.AddEllipse(($PAD - 60), -30, 320, 260)
    $pgb = New-Object Drawing.Drawing2D.PathGradientBrush($glow)
    $pgb.CenterPoint = New-Object Drawing.PointF(120, 80)
    $pgb.CenterColor = [Drawing.Color]::FromArgb(52, $acc.R, $acc.G, $acc.B)
    $pgb.SurroundColors = @([Drawing.Color]::FromArgb(0, $acc.R, $acc.G, $acc.B))
    $g.FillPath($pgb, $glow)
    $pgb.Dispose(); $glow.Dispose()
    $g.ResetClip()

    # ---- 边框
    $penB = New-Object Drawing.Pen($C_LINE, 1)
    $g.DrawPath($penB, $outer)
    $penB.Dispose()

    # ---- 图标块（始终用品牌色，不随状态变色）
    $tile = New-Round $PAD 46 68 68 18
    $tlg = New-Object Drawing.Drawing2D.LinearGradientBrush(
        (New-Object Drawing.Point($PAD, 46)),
        (New-Object Drawing.Point(($PAD + 68), 114)),
        $C_ACC1, $C_ACC2)
    $g.FillPath($tlg, $tile)
    $tlg.Dispose()
    $sfC = New-Object Drawing.StringFormat
    $sfC.Alignment = 'Center'; $sfC.LineAlignment = 'Center'
    $g.DrawString('W', $script:fW, [Drawing.Brushes]::White, (New-Object Drawing.RectangleF($PAD, 44, 68, 68)), $sfC)

}

function Draw-Fore([Drawing.Graphics]$g, [int]$W, [int]$H, [hashtable]$S) {

    $g.SmoothingMode = 'AntiAlias'
    $g.InterpolationMode = 'HighQualityBicubic'
    $g.PixelOffsetMode = 'HighQuality'
    # 逻辑坐标 600x360 -> 物理像素：整体矢量放大，文字跟着变清晰。
    # 缩放后的文本用 AntiAliasGridFit（ClearType 的子像素假设在世界变换下不成立，会有彩边）。
    if ($script:SC -ne 1) {
        $g.ScaleTransform($script:SC, $script:SC)
        $g.TextRenderingHint = 'AntiAliasGridFit'
    } else {
        $g.TextRenderingHint = 'ClearTypeGridFit'
    }

    $acc = $C_ACC1
    if ($S.State -eq 'ok')   { $acc = $C_OK }
    if ($S.State -eq 'fail') { $acc = $C_BAD }

    # ---- 标题
    $g.DrawString('WorkBuddy', $script:fTitle, (New-Object Drawing.SolidBrush($C_WHITE)), ($PAD + 88), 52)
    $subText = $S.Sub
    $g.DrawString($subText, $script:fSub, (New-Object Drawing.SolidBrush($C_SUB)), ($PAD + 90), 86)

    # ---- 版本胶囊（右上）
    $vtxt = $S.Version
    if ($vtxt) {
        $vf = New-Object Drawing.Font('Consolas', 12, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
        $sz = $g.MeasureString($vtxt, $vf)
        $cw = [single]($sz.Width + 22)
        $cx = [single]($W - $PAD - $cw)
        $chip = New-Round $cx 52 $cw 26 13
        $cb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(26, 255, 255, 255))
        $g.FillPath($cb, $chip); $cb.Dispose()
        $cp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(30, 255, 255, 255), 1)
        $g.DrawPath($cp, $chip); $cp.Dispose()
        $g.DrawString($vtxt, $vf, (New-Object Drawing.SolidBrush($C_PALE)),
            [single]($cx + 11), [single](52 + (26 - $sz.Height) / 2))
        $vf.Dispose()
    }

    # ---- 阶段两列：按项数自动分行（4 项 = 2 行 2 列，6 项 = 3 行 2 列）
    $colW = 264
    $rowH = 46
    $y0 = 156
    $done = [int]$S.Done
    $phase = [single]$S.Phase
    for ($i = 0; $i -lt $STAGES.Count; $i++) {
        # 横着读：先填满一行两列，再换行（i=0,1 -> 第一行；2,3 -> 第二行）
        $c = $i % 2
        $r = [int][Math]::Floor($i / 2)
        $bx = [single]($PAD + $c * ($colW + 4))
        $by = [single]($y0 + $r * $rowH)
        $cx = $bx + 5
        $cy = $by + 7

        if ($i -lt $done) {
            $b = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(34, $C_OK.R, $C_OK.G, $C_OK.B))
            $g.FillEllipse($b, $cx - 4, $cy - 4, 17, 17); $b.Dispose()
            $pk = New-Object Drawing.Pen($C_OK, 1.7)
            $pk.StartCap = 'Round'; $pk.EndCap = 'Round'
            $g.DrawLines($pk, @(
                (New-Object Drawing.PointF(($cx + 0.5), ($cy + 4.5))),
                (New-Object Drawing.PointF(($cx + 3.2), ($cy + 7.2))),
                (New-Object Drawing.PointF(($cx + 8.2), ($cy + 1.4)))
            ))
            $pk.Dispose()
            $g.DrawString($STAGES[$i], $script:fStage, (New-Object Drawing.SolidBrush($C_PALE)), ($bx + 24), ($by + 1))
        }
        elseif ($i -eq $done) {
            $pulse = 0.35 + 0.65 * [Math]::Abs([Math]::Sin($phase * [Math]::PI))
            $ringA = [int](70 * (1 - $pulse) + 30)
            $rp = New-Object Drawing.Pen([Drawing.Color]::FromArgb($ringA, $acc.R, $acc.G, $acc.B), 1.6)
            $g.DrawEllipse($rp, $cx - 4, $cy - 4, 17, 17); $rp.Dispose()
            $b = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb([int](120 + 135 * $pulse), $acc.R, $acc.G, $acc.B))
            $g.FillEllipse($b, ($cx + 1.5), ($cy + 1.5), 6, 6); $b.Dispose()
            $g.DrawString($STAGES[$i], $script:fStageB, (New-Object Drawing.SolidBrush($C_WHITE)), ($bx + 24), ($by + 1))
        }
        else {
            $ep = New-Object Drawing.Pen([Drawing.Color]::FromArgb(255, 42, 48, 64), 1.4)
            $g.DrawEllipse($ep, $cx - 4, $cy - 4, 17, 17); $ep.Dispose()
            $g.DrawString($STAGES[$i], $script:fStage, (New-Object Drawing.SolidBrush($C_DIM)), ($bx + 24), ($by + 1))
        }
    }

    # ---- 进度条
    $bx0 = [single]$PAD
    $bw = [single]($W - $PAD * 2)
    $by0 = [single]280
    $bh = [single]5
    $track = New-Round $bx0 $by0 $bw $bh 3
    $tb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 34, 40, 58))
    $g.FillPath($tb, $track); $tb.Dispose()

    $frac = [single]$S.Frac
    if ($frac -gt 0.001) {
        $fw = [single]($bw * $frac)
        if ($fw -lt 10) { $fw = 10 }
        $fp = New-Round $bx0 $by0 $fw $bh 3
        $gradEnd = $C_ACC2
        if ($S.State -eq 'fail') { $gradEnd = [Drawing.Color]::FromArgb(255, 176, 58, 58) }
        $fg = New-Object Drawing.Drawing2D.LinearGradientBrush(
            (New-Object Drawing.Point($bx0, $by0)),
            (New-Object Drawing.Point(($bx0 + $fw), $by0)),
            $acc, $gradEnd)
        $g.FillPath($fg, $fp); $fg.Dispose()

        # 流光
        if ($S.State -eq 'run') {
            $sx = [single]($bx0 + ($S.Phase % 1) * ($bw * 1.25) - 40)
            $g.SetClip($fp)
            $shw = [single]70
            $sg = New-Object Drawing.Drawing2D.LinearGradientBrush(
                (New-Object Drawing.Point($sx, $by0)),
                (New-Object Drawing.Point(($sx + $shw), $by0)),
                [Drawing.Color]::FromArgb(0, 255, 255, 255),
                [Drawing.Color]::FromArgb(70, 255, 255, 255))
            $g.FillRectangle($sg, $sx, $by0, $shw, $bh)
            $sg.Dispose()
            $g.ResetClip()
        }
    }

    # ---- 底部
    $footY = 300
    $rootText = $S.Root
    if ($rootText) {
        $t = $rootText
        if ($t.Length -gt 34) { $t = '…' + $t.Substring($t.Length - 33) }
        $g.DrawString($t, $script:fTiny, (New-Object Drawing.SolidBrush($C_DIM)), $PAD, $footY)
    }
    $hint = $S.Hint
    $skipW = 34
    if ($hint) {
        $hb = New-Object Drawing.SolidBrush($C_PALE)
        $hs = $g.MeasureString($hint, $script:fTinyY)
        $hx = [single]($W - $PAD - $skipW - 18 - $hs.Width)
        if ($hx -lt ($PAD + 150)) { $hx = $PAD + 150 }
        $g.DrawString($hint, $script:fTinyY, $hb, $hx, $footY)
        $hb.Dispose()
    }
    if ($S.State -eq 'run' -or $S.State -eq 'fail') {
        $skipX = [single]($W - $PAD - $skipW)
        if ($S.SkipHover) {
            $hp = New-Round ($skipX - 10) ($footY - 5) ($skipW + 12) 22 6
            $hb2 = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(30, 255, 255, 255))
            $g.FillPath($hb2, $hp); $hb2.Dispose(); $hp.Dispose()
        }
        $label = '跳过'
        if ($S.State -eq 'fail') { $label = '关闭' }
        $sb = New-Object Drawing.SolidBrush($(if ($S.SkipHover) { $C_WHITE } else { $C_SUB }))
        $g.DrawString($label, $script:fTinyY, $sb, $skipX, $footY)
        $sb.Dispose()
    }
}

# 全量绘制（截图模式、异常兜底用）：静态层 + 动态层一次画完
function Draw-Ui([Drawing.Graphics]$g, [int]$W, [int]$H, [hashtable]$S) {
    Draw-Base $g $W $H $S
    Draw-Fore $g $W $H $S
}

# ---------------------------------------------------------------- 截图模式
if ($Snapshot) {
    $bmp = New-Object Drawing.Bitmap($SW, $SH)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $st = @{
        State = 'run'; Done = 2; Phase = 0.32; Frac = 0.51
        Sub = '便携版 · 正在预热运行时'
# 截图模式（-Snapshot）的占位值。正常运行时这两项由 cmd 的
# [UI] meta;<根>;<版本目录> 实时上报，不读这里。
        Version = ''
        Root = ''
        Hint = '首次冷启动 10 秒到 2 分钟，请勿拔盘'
        SkipHover = $false
    }
    if ($SnapState -eq 'ok') {
        $st.State = 'ok'; $st.Done = 4; $st.Frac = 1
        $st.Sub = '便携版 · 已就绪'; $st.Hint = '窗口即将出现'
    }
    elseif ($SnapState -eq 'fail') {
        $st.State = 'fail'; $st.Done = 2; $st.Frac = 0.5
        $st.Sub = '便携版 · 启动未完成'
        $st.Hint = '应用已退出（启动即退出，多半是别的实例抢了单实例锁）'
    }
    Draw-Ui $g $W $H $st
    New-Item -ItemType Directory -Force -Path (Split-Path $Snapshot -Parent) | Out-Null
    $bmp.Save($Snapshot, [Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Write-Output "snapshot: $Snapshot"
    exit 0
}

if ($NoLaunch) { exit 0 }

# ---------------------------------------------------------------- 单实例
$mutex = New-Object System.Threading.Mutex($false, 'Local\WorkBuddyLaunchSplash')
try { $owned = $mutex.WaitOne(0) } catch { $owned = $true }
if (-not $owned) { exit 0 }

# ---------------------------------------------------------------- 状态
$script:St = @{
    State = 'run'; Done = 0; Phase = 0; Frac = 0.04
    Sub = '便携版 · 正在启动'
    Version = ''; Root = $ROOT
    Hint = '首次冷启动 10 秒到 2 分钟，请勿拔盘'
    SkipHover = $false
}
$script:verdict = '运行中'
$script:finished = $false
$script:doneAt = $null
$script:fadeOut = $false
$script:closing = $false
$script:TICKTOTAL = 0
$queue = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))

function Trace-Line([string]$s) {
    if ($TRACE) {
        try { Add-Content -LiteralPath $TRACE -Value $s -Encoding UTF8 } catch {}
    }
}

# 绘制异常固定落盘（不依赖 WB_SPLASH_TRACE），排查闪烁直接看 logs\启动器界面.txt
$script:UILOG = Join-Path $ROOT 'logs\启动器界面.txt'
$script:UILOGN = 0
function Write-UiLog([string]$s) {
    if ($script:UILOGN -gt 40) { return }
    $script:UILOGN++
    try {
        $d = Split-Path $script:UILOG -Parent
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
        $t = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss.fff')
        Add-Content -LiteralPath $script:UILOG -Value ("[$t] $s") -Encoding UTF8 -ErrorAction SilentlyContinue
    } catch {}
}

# ---------------------------------------------------------------- 与 cmd 通信
function Apply-Line([string]$line) {
    if (-not $line) { return }
    Trace-Line "OUT $line"
    if ($line -notmatch '^\[UI\]') { return }
    $parts = $line.Substring(4).Trim().Split(';')
    $kind = $parts[0]
    if ($kind -eq 'stage') {
        $n = 0
        [void][int]::TryParse($parts[1], [ref]$n)
        $txt = ''
        if ($parts.Count -gt 2) { $txt = [string]::Join(';', $parts[2..($parts.Count - 1)]) }
        $script:St.Done = [Math]::Min($n - 1, $STAGES.Count)
        if ($script:St.Done -lt 0) { $script:St.Done = 0 }
        if ($txt) { $script:St.Sub = '便携版 · ' + $txt }
        $script:St.Frac = [single](0.04 + 0.94 * ($script:St.Done / $STAGES.Count))
        # 主程序已拉起：不再置顶，免得长时间压在应用窗口上面
        if ($n -ge 3) { try { $script:form.TopMost = $false } catch {} }
        Trace-Line ("STAGE {0} {1} done={2}" -f $n, $txt, $script:St.Done)
    }
    elseif ($kind -eq 'meta') {
        if ($parts.Count -gt 1 -and $parts[1]) { $script:St.Root = $parts[1] }
        if ($parts.Count -gt 2 -and $parts[2]) {
            $v = Split-Path $parts[2] -Leaf
            $script:St.Version = 'v' + $v
        }
    }
    elseif ($kind -eq 'done') {
        $v = '就绪'
        if ($parts.Count -gt 1 -and $parts[1]) { $v = $parts[1] }
        $script:verdict = $v
        $script:finished = $true
        $script:doneAt = [DateTime]::Now
        if ($v -like '就绪*') {
            $script:St.State = 'ok'
            $script:St.Done = $STAGES.Count
            $script:St.Frac = 1
            $script:St.Sub = '便携版 · 已就绪'
            $script:St.Hint = '窗口即将出现'
        }
        else {
            $script:St.State = 'fail'
            if ($script:St.Frac -gt 0.98) { $script:St.Frac = 0.66 }
            $script:St.Sub = '便携版 · 启动未完成'
            $script:St.Hint = $v
        }
        Trace-Line ("DONE {0}" -f $v)
    }
}

# ---------------------------------------------------------------- 启动 cmd
# 以前 cmd 在 ShowDialog 之前就启动，但窗口要等 PowerShell 把 WinForms 加载完、
# 表单对象建完才出现 —— 那时 cmd 已经在跑了，用户看到的却是「双击后一片空白」。
# 现在改由窗口的第一个 Timer tick 触发：先让人看见窗口，再干活。
$script:started   = $false
$script:bootArmed = $false
$script:proc      = $null

function Start-Boot {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $env:ComSpec
    $psi.Arguments = '/c call "' + $CMD + '"'
    $psi.WorkingDirectory = $SELF
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::GetEncoding(936)
    $psi.StandardErrorEncoding = [Text.Encoding]::GetEncoding(936)

    $script:proc = New-Object System.Diagnostics.Process
    $script:proc.StartInfo = $psi
    $env:WB_UI = '1'
    # 整段都在 try 里：以前 Register-ObjectEvent / BeginOutputReadLine 是在 try 外面，
    # 那里一旦抛异常，cmd 已经跑起来了、事件却没挂上 —— 界面永远收不到 [UI] done，
    # 于是卡片一直显示、每 50ms 重绘一次，CPU 烧到 20% 还停不下来（实测残留 30 分钟、
    # 烧掉 357 秒 CPU）。这就是「打开启动器后窗口一直闪」的真实成因。
    try {
        [void]$script:proc.Start()
        $script:started = $true
        Trace-Line 'BOOT-STARTED'
        $null = Register-ObjectEvent -InputObject $script:proc -EventName OutputDataReceived -SourceIdentifier 'wbOut' -MessageData $queue -Action {
            if ($EventArgs.Data) { $Event.MessageData.Enqueue($EventArgs.Data) }
        }
        $null = Register-ObjectEvent -InputObject $script:proc -EventName ErrorDataReceived -SourceIdentifier 'wbErr' -MessageData $queue -Action {
            if ($EventArgs.Data) { $Event.MessageData.Enqueue($EventArgs.Data) }
        }
        $script:proc.BeginOutputReadLine()
        $script:proc.BeginErrorReadLine()
    } catch {
        $script:started = $false
        $script:St.State = 'fail'
        $script:St.Sub = '便携版 · 无法启动'
        $script:St.Hint = $_.Exception.Message
        $script:verdict = '无法启动：' + $_.Exception.Message
        $script:finished = $true
        $script:doneAt = [DateTime]::Now
        Trace-Line ("ERR " + $_.Exception.Message)
        Write-UiLog ("BOOT-ERR " + $_.Exception.Message)
        return
    }
}

# ---------------------------------------------------------------- 窗口
$form = New-Object Windows.Forms.Form
$form.Text = 'WorkBuddy'
$form.FormBorderStyle = 'None'
$form.StartPosition = 'CenterScreen'
$form.TopMost = $true
$form.ShowInTaskbar = $false
# 本机 150% 缩放（AppliedDPI=144 / Electron device-scale-factor=1.5）。WinForms 默认
# AutoScaleMode=Font，会按字体比例把窗体再放大一遍，而离屏位图与圆角 Region 都是
# 600x360 物理像素 —— 两套尺度不一致，每帧重绘都在两套坐标之间校正，窗口就抖。
# 关掉自动缩放，让 600x360 严格等于物理像素；字体本来就用 Pixel 单位，不受 DPI 影响。
$form.AutoScaleMode = [Windows.Forms.AutoScaleMode]::None
$form.Width = $SW
$form.Height = $SH
$form.BackColor = $C_BG1
$form.KeyPreview = $true
# 真双缓冲：DoubleBuffered 是 protected，这里用反射开。
# 少了这步，每次 Invalidate 会先 ERASEBKGND 用 BackColor 刷一遍全窗再画，
# 慢机上两帧之间能看见底色 —— 这是「窗口频繁闪烁」最直接的来源。
# AllPaintingInWmPaint 把擦背景并入绘制消息，OptimizedDoubleBuffer 走后备缓冲。
try {
    $style = [Windows.Forms.ControlStyles]'AllPaintingInWmPaint, OptimizedDoubleBuffer, UserPaint, ResizeRedraw'
    $mi = [Windows.Forms.Control].GetMethod('SetStyle', [Reflection.BindingFlags]'Instance,NonPublic')
    $mi.Invoke($form, @($style, $true))
} catch {}
$form.Region = New-Object Drawing.Region (New-Round 0 0 ($SW - 1) ($SH - 1) ([single](16 * $script:SC)))

# 两级离屏：base = 静态层（渐变/柔光/边框/图标），buf = 最终合成帧
$script:buf = New-Object Drawing.Bitmap($SW, $SH)
$script:base = New-Object Drawing.Bitmap($SW, $SH)
$script:baseDirty = $true
$script:lastState = 'run'

$script:drag = $false
$script:skipped = $false
$script:dx = 0
$script:dy = 0

$form.Add_Paint({
    param($s, $e)
    # 静态层只在首帧与状态切换时重建；其余帧只做一次位图拷贝。
    try {
        if ($script:baseDirty) {
            $gb = [Drawing.Graphics]::FromImage($script:base)
            Draw-Base $gb $W $H $script:St
            $gb.Dispose()
            $script:baseDirty = $false
        }
    } catch {
        # 静态层画失败也不能让窗口变成一块底色 —— 记日志并保持上一帧内容
        Trace-Line ('BASE-ERR ' + $_.Exception.Message)
        Write-UiLog ('BASE-ERR ' + $_.Exception.Message)
    }
    try {
        $g2 = [Drawing.Graphics]::FromImage($script:buf)
        $g2.DrawImageUnscaled($script:base, 0, 0)
        Draw-Fore $g2 $W $H $script:St
        $g2.Dispose()
        $e.Graphics.DrawImageUnscaled($script:buf, 0, 0)
    }
    catch {
        # 动态层抛异常时把静态层整幅贴上去，避免出现「一帧有内容一帧没有」的忽明忽暗
        Trace-Line ('PAINT-ERR ' + $_.Exception.Message)
        Write-UiLog ('PAINT-ERR ' + $_.Exception.Message)
        try { $e.Graphics.DrawImageUnscaled($script:base, 0, 0) } catch {}
    }
})
$form.Add_MouseDown({
    param($s, $e)
    if ($e.Button -eq 'Left') {
        $skipRect = New-Object Drawing.Rectangle([single](($W - 36 - 40) * $script:SC), [single](292 * $script:SC), [single](60 * $script:SC), [single](26 * $script:SC))
        if ($skipRect.Contains($e.X, $e.Y)) { $script:Skip = $true }
        else {
            $script:drag = $true
            $script:dx = [Windows.Forms.Cursor]::Position.X - $form.Left
            $script:dy = [Windows.Forms.Cursor]::Position.Y - $form.Top
        }
    }
})
$form.Add_MouseMove({
    param($s, $e)
    if ($script:drag) {
        $form.Left = [Windows.Forms.Cursor]::Position.X - $script:dx
        $form.Top = [Windows.Forms.Cursor]::Position.Y - $script:dy
    }
    $skipRect = New-Object Drawing.Rectangle([single](($W - 36 - 40) * $script:SC), [single](292 * $script:SC), [single](60 * $script:SC), [single](26 * $script:SC))
    $h = $skipRect.Contains($e.X, $e.Y)
    if ($h -ne $script:St.SkipHover) { $script:St.SkipHover = $h; $form.Invalidate() }
})
$form.Add_MouseUp({
    param($s, $e)
    if ($script:Skip) {
        $script:Skip = $false
        # 只隐藏窗口，不退出进程：cmd 的输出管道必须保持有人读，否则它会在 echo 时断管中断
        $script:skipped = $true
        $form.Hide()
        return
    }
    $script:drag = $false
})
$form.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq 'Escape') { $script:skipped = $true; $form.Hide() }
})

# 以前这里是 Opacity 0.35 -> 1 的逐帧淡入，关闭时再逐帧淡出。Opacity < 1 会让窗口
# 变成 layered window，而窗体又设了圆角 Region，两者在 DWM 里每帧重新合成一次，
# 表现就是「窗口一出现闪几下、关的时候再闪几下」。现在完全不碰 Opacity，
# 窗口一次成型，出现与消失都干净。$NoFade 参数保留兼容，不再生效。

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 50
$timer.Add_Tick({
  try {
    # 第一帧只做一件事：把 cmd 拉起来。窗口此时已经画出来了。
    if (-not $script:bootArmed) {
        $script:bootArmed = $true
        Start-Boot
        $form.Invalidate()
        return
    }

    # 排空输出（跳过模式下也要继续排，否则管道写满会把 cmd 卡死）
    $guard = 0
    while ($queue.Count -gt 0 -and $guard -lt 400) {
        Apply-Line ([string]$queue.Dequeue())
        $guard++
    }

    # cmd 已退出但没给 done：兜底判失败，不让界面永远转圈
    if (-not $script:finished -and $script:started) {
        $alive = $true
        try { $alive = -not $script:proc.HasExited } catch { $alive = $false }
        if (-not $alive) {
            $script:finished = $true
            $script:doneAt = [DateTime]::Now
            $code = '?'
            try { $code = $script:proc.ExitCode } catch {}
            $script:verdict = ('启动器异常退出（代码 {0}）' -f $code)
            $script:St.State = 'fail'
            if ($script:St.Frac -gt 0.98) { $script:St.Frac = 0.66 }
            $script:St.Sub = '便携版 · 启动未完成'
            $script:St.Hint = $script:verdict
            Trace-Line ('EXITED-NO-DONE code=' + $code)
        }
    }

    # 跳过/隐藏模式：窗口看不见了，但队列还必须继续排空 —— cmd 的输出管道
    # 一断，它在下次 echo 时就会写失败中断。同时不能因此永久驻留：
    # cmd 一退出、或超过硬时限，立刻收尾退出进程。
    if ($script:skipped) {
        if ($script:finished) { $script:closing = $true; $form.Close() }
        elseif ($script:started) {
            $gone = $false
            try { $gone = [bool]$script:proc.HasExited } catch { $gone = $true }
            if ($gone -or ($script:TICKTOTAL -gt 18000)) {
                Write-UiLog ('HIDDEN-EXIT at tick ' + $script:TICKTOTAL)
                $script:finished = $true
                $script:closing = $true
                $form.Close()
            }
        }
        return
    }

    # 状态切换（run/ok/fail）才重建静态层，其余帧零开销
    if ($script:lastState -ne $script:St.State) {
        $script:lastState = $script:St.State
        $script:baseDirty = $true
    }
    # 50ms 一帧，步长比原来 33ms 时的 0.045 放大 1.5 倍，流光速度保持一致
    $script:St.Phase = ($script:St.Phase + 0.068) % 1
    if ($script:finished -and -not $script:fadeOut) {
        $elapsed = ([DateTime]::Now - $script:doneAt).TotalMilliseconds
        if ($script:St.State -eq 'ok' -and $elapsed -gt 850) { $script:fadeOut = $true }
        if ($script:St.State -eq 'fail' -and $elapsed -gt 15000) { $script:fadeOut = $true }
    }
    if ($script:fadeOut) { $script:closing = $true; $form.Close(); return }
    # 硬保险：一张启动卡最多显示 12 分钟（14400 帧 x 50ms）。超时只隐藏窗口，
    # 不退进程（管道要有人读），随后的隐藏分支会等 cmd 退出才真正结束。
    $script:TICKTOTAL++
    if ($script:TICKTOTAL -gt 14400) {
        Write-UiLog ('HARD-TIMEOUT hide at tick ' + $script:TICKTOTAL)
        $script:skipped = $true
        $form.Hide()
        return
    }
    $form.Invalidate()
  }
  catch { Trace-Line ('TICK-ERR ' + $_.Exception.Message) }
})
$timer.Start()
[void]$form.ShowDialog()
$timer.Stop()

# 兜底：万一表单/消息循环没能正常跑起来（窗口建不起来、Timer 一次都没 tick），
# 主程序仍然必须被拉起来 —— 不能因为界面出不来就变成「双击没反应」。
if (-not $script:bootArmed) {
    $script:bootArmed = $true
    Trace-Line 'FALLBACK-BOOT'
    Start-Boot
}

if ($script:finished -eq $false -and $script:started) {
    Trace-Line 'USER-CLOSED'
}
if ($TRACE) { Trace-Line ("EXIT closing={0} finished={1} verdict={2}" -f $script:closing, $script:finished, $script:verdict) }
