param(
    [string]$Root = "",
    [switch]$All,
    [switch]$DryRun
)

# 只结束「本盘上」的 WorkBuddy 实例，主机版（装在别的目录）一律不动，允许双开。
# 判定依据：进程的 ExecutablePath 是否以 <Root>\ 开头（不靠进程名，因为两套同名）。
#   -All     还原旧行为：按进程名全清（排查单实例锁 / 端口冲突时才用）
#   -DryRun  只列出会结束谁、会保留谁，不实际动手

$ErrorActionPreference = 'SilentlyContinue'

if (-not $Root -or $Root.Trim() -eq '') { $Root = Split-Path $PSScriptRoot -Parent }
$Root = $Root.TrimEnd('\')
$prefix = $Root + '\'

$mainNames = @('WorkBuddy-app', 'WorkBuddy', 'WorkBuddyUpdateService', 'RepairApp')

$allProcs = @(Get-Process -ErrorAction SilentlyContinue)

$own = @()
$keep = @()
foreach ($p in $allProcs) {
    $path = [string]$p.Path
    $isMain = ($mainNames -contains $p.ProcessName)
    $underRoot = ($path -and $path.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase))

    if ($All -and $isMain) {
        $own += $p                 # 全清模式：按名清，含主机版
    }
    elseif ($underRoot) {
        $own += $p                 # 本盘上的任何进程（应用主体、daemon 的 node/python 等）
    }
    elseif ($isMain) {
        $keep += $p                # 别的路径上的同名主体：主机版，保留
    }
}

foreach ($p in $keep) {
    Write-Host ("KEEP   pid {0,-6} {1}   (其它位置，保留)" -f $p.Id, $p.Path)
}

if ($own.Count -eq 0) {
    if ($keep.Count -eq 0) { Write-Host "OK     没有正在运行的 WorkBuddy" }
    else { Write-Host "OK     本盘没有运行中的实例" }
    return
}

foreach ($p in $own) {
    Write-Host ("KILL   pid {0,-6} {1}" -f $p.Id, $p.Path)
    if (-not $DryRun) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
}

if ($DryRun) { return }

# 等进程真正退出、端口释放，避免新实例撞上旧监听
$ids = @($own | ForEach-Object { $_.Id })
$deadline = (Get-Date).AddSeconds(10)
while ((Get-Date) -lt $deadline) {
    $alive = @(Get-Process -Id $ids -ErrorAction SilentlyContinue)
    if ($alive.Count -eq 0) { break }
    Start-Sleep -Milliseconds 200
}
$left = @(Get-Process -Id $ids -ErrorAction SilentlyContinue)
if ($left.Count -gt 0) {
    Write-Host ("WARN   {0} 个进程未退出" -f $left.Count)
}
return
