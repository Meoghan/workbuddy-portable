# finish-uninstall.ps1
# 用途：卸载机房本机版 WorkBuddy 之后，把便携版从 mode=env 恢复成 mode=link。
# 做的事：改名（不删）C 盘影子 .workbuddy -> 清 D 版空壳 -> 打印启动器模式判定。
# 输出用英文，避免 PowerShell 5.1 与 UTF-8 无 BOM 的中文乱码。
# 必须以 -ExecutionPolicy Bypass 运行。

param(
    [switch]$WhatIfOnly,
    [string]$ShellDir = ''
)

$ErrorActionPreference = 'Stop'
# 盘符漂移自适应：脚本位于 <程序根>\bin\，以 .wb-portable.marker 为准向上探测。
# 绝不硬编码盘符 —— U 盘在家是 E:，在机房可能是 F:。
$ROOT = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path (Join-Path $ROOT '.workbuddy\.wb-portable.marker'))) {
    $probe = $ROOT
    for ($k = 0; $k -lt 3; $k++) {
        $probe = Split-Path -Parent $probe
        if (-not $probe) { break }
        if (Test-Path (Join-Path $probe '.workbuddy\.wb-portable.marker')) { $ROOT = $probe; break }
    }
}
$DOT   = Join-Path $env:USERPROFILE '.workbuddy'
# 旧安装位置（本机版 / 机房 D 版空壳）不再写死：可用 -ShellDir 指定，否则按常见位置探测。
if (-not $ShellDir) {
    $cands = @()
    if ($env:LOCALAPPDATA) { $cands += (Join-Path $env:LOCALAPPDATA 'Programs\WorkBuddy') }
    if ($env:ProgramFiles) { $cands += (Join-Path $env:ProgramFiles 'WorkBuddy') }
    foreach ($c in $cands) {
        if (Test-Path -LiteralPath $c) { $ShellDir = $c; break }
    }
}
$SHELL_DIR = $ShellDir
$changed = 0

Write-Host ""
Write-Host "====== WorkBuddy portable: post-uninstall cleanup ======" -ForegroundColor Cyan
Write-Host ""

# ---------- Step 0: 便携版必须完全退出 ----------
$procs = Get-Process -Name 'WorkBuddy-app','WorkBuddy' -ErrorAction SilentlyContinue
if ($procs) {
    Write-Host "[STOP] WorkBuddy is still running:" -ForegroundColor Red
    $procs | Select-Object Id, ProcessName | Format-Table -AutoSize | Out-String | Write-Host
    Write-Host "Quit the tray icon first, then confirm no WorkBuddy-app.exe in Task Manager." -ForegroundColor Yellow
    Write-Host ""
    Read-Host "Press Enter to exit"
    exit 1
}
Write-Host "[OK] No WorkBuddy process running." -ForegroundColor Green

# ---------- Step 1: C 盘影子目录改名 ----------
Write-Host ""
Write-Host "-- Step 1: $DOT" -ForegroundColor Cyan
if (-not (Test-Path -LiteralPath $DOT)) {
    Write-Host "[SKIP] Not present. Launcher will create the junction on next start." -ForegroundColor Green
} else {
    $item = Get-Item -LiteralPath $DOT -Force
    if ($item.LinkType) {
        Write-Host "[SKIP] Already a link -> $($item.Target)" -ForegroundColor Green
    } else {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $bak = "$DOT.disabled-$stamp"
        if ($WhatIfOnly) {
            Write-Host "[DRY] Would rename to: $bak" -ForegroundColor Yellow
        } else {
            try {
                Rename-Item -LiteralPath $DOT -NewName (Split-Path $bak -Leaf) -ErrorAction Stop
                Write-Host "[OK] Renamed to: $bak" -ForegroundColor Green
                Write-Host "     (kept, not deleted - you can inspect or remove it later)" -ForegroundColor DarkGray
                $changed++
            } catch {
                Write-Host "[FAIL] Rename failed: $($_.Exception.Message)" -ForegroundColor Red
                Write-Host "       Close anything holding files under $DOT (Explorer, antivirus scan), retry." -ForegroundColor Yellow
            }
        }
    }
}

# ---------- Step 2: 清理 D 版空壳（仅当确认为空） ----------
Write-Host ""
Write-Host "-- Step 2: $SHELL_DIR" -ForegroundColor Cyan
if (-not (Test-Path -LiteralPath $SHELL_DIR)) {
    Write-Host "[SKIP] Already gone." -ForegroundColor Green
} else {
    $left = Get-ChildItem -LiteralPath $SHELL_DIR -Force -Recurse -ErrorAction SilentlyContinue
    if ($left -and $left.Count -gt 0) {
        Write-Host "[SKIP] Not empty ($($left.Count) items) - inspect manually." -ForegroundColor Yellow
    } elseif ($WhatIfOnly) {
        Write-Host "[DRY] Would delete empty dir: $SHELL_DIR" -ForegroundColor Yellow
    } else {
        try {
            Remove-Item -LiteralPath $SHELL_DIR -Force -Recurse -ErrorAction Stop
            Write-Host "[OK] Removed empty shell." -ForegroundColor Green
            $changed++
        } catch {
            Write-Host "[FAIL] $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

# ---------- Step 3: 让启动器重建联接 ----------
Write-Host ""
Write-Host "-- Step 3: rebuild junction + verify mode" -ForegroundColor Cyan
if (-not $WhatIfOnly) {
    $cmd = Join-Path $ROOT '启动器\启动 WorkBuddy.cmd'
    if (-not (Test-Path -LiteralPath $cmd)) { $cmd = Join-Path $ROOT '启动 WorkBuddy.cmd' }
    if (Test-Path -LiteralPath $cmd) {
        # --prepare 会建联接但不启动应用
        $out = & cmd.exe /c "`"$cmd`" --prepare" 2>&1
        # 再读模式
        $print = & cmd.exe /c "`"$cmd`" --print" 2>&1
        $mode = ($print | Select-String 'MODE=').ToString()
        $conf = ($print | Select-String 'CONFIG=').ToString()
        Write-Host "  $mode" -ForegroundColor White
        Write-Host "  $conf" -ForegroundColor White
        if ($mode -match 'MODE=link') {
            Write-Host "[OK] mode=link - portable state now follows the USB drive." -ForegroundColor Green
        } else {
            Write-Host "[WARN] Still mode=env. Check that $DOT is gone or is a junction." -ForegroundColor Yellow
        }
    } else {
        Write-Host "[FAIL] Launcher not found: $cmd" -ForegroundColor Red
    }
} else {
    Write-Host "[DRY] Skipped junction rebuild." -ForegroundColor Yellow
}

# ---------- 汇总 ----------
Write-Host ""
Write-Host "====== Done. changed=$changed ======" -ForegroundColor Cyan
Write-Host ""
Write-Host "Next: double-click  '启动 WorkBuddy.cmd'  and verify it starts + can send a message." -ForegroundColor White
Write-Host "Orphans kept for you to decide:" -ForegroundColor DarkGray
Write-Host "  $env:USERPROFILE\WorkBuddy\2026-12-07-15-28-55" -ForegroundColor DarkGray
Write-Host "  $env:USERPROFILE\WorkBuddy\Claw" -ForegroundColor DarkGray
Write-Host "  $DOT.disabled-*" -ForegroundColor DarkGray
Write-Host ""
if (-not $WhatIfOnly) { Read-Host "Press Enter to close" }
