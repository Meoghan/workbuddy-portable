param(
    [string]$Root = '',
    [switch]$Remove,
    [switch]$Status
)
# ============================================================================
#  defender-exclusion.ps1 —— 给便携目录加/删 Defender 路径排除
#
#  为什么要它：U 盘冷读 25MB/s 是物理上限，但 Defender 的实时保护会在每次
#  打开 exe / asar / node_modules 时插一手，CPU 和句柄开销都实打实。排除之后
#  读盘路径更短，通常能拿到 10%-30% 的启动改善（不是数量级变化）。
#
#  安全边界：只增删 $Root 这一条路径，不碰进程排除、不关实时保护、不动任何
#  其它排除项。撤销就是同一条命令加 -Remove。
# ============================================================================
$ErrorActionPreference = 'SilentlyContinue'

if (-not $Root -or $Root.Trim() -eq '') { $Root = Split-Path $PSScriptRoot -Parent }
$Root = $Root.TrimEnd('\')

function Test-Admin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = New-Object Security.Principal.WindowsPrincipal($id)
        return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch { return $false }
}

function Say($m) { Write-Output $m }

if (-not (Get-Command Get-MpPreference -ErrorAction SilentlyContinue)) {
    Say '本机没有 Microsoft Defender 的 PowerShell 组件（可能装了第三方杀毒），无需排除。'
    return
}

if (-not (Test-Admin)) {
    Say '需要管理员权限，正在申请（会弹出系统授权框，请点「是」）...'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"",
                 '-Root', "`"$Root`"")
    if ($Remove) { $argList += '-Remove' }
    if ($Status) { $argList += '-Status' }
    try { Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Verb RunAs -Wait }
    catch { Say '已取消授权，未做任何修改。' }
    return
}

function Get-Exclusions {
    $v = @()
    try { $v = @((Get-MpPreference).ExclusionPath) } catch { }
    return @($v | Where-Object { $_ -and $_.ToString().Trim() -ne '' })
}

function In-List($list, $want) {
    foreach ($x in $list) {
        if ($x.TrimEnd('\') -ieq $want.TrimEnd('\')) { return $true }
    }
    return $false
}

$rt = 'unknown'
try { $rt = (Get-MpComputerStatus).RealTimeProtectionEnabled } catch { }

Say ('实时保护：{0}' -f $rt)
$before = Get-Exclusions
Say ('现有排除项：{0} 条' -f $before.Count)
foreach ($x in $before) { Say ('   {0}' -f $x) }

if ($Status) {
    $has = In-List $before $Root
    Say ''
    Say ('本目录是否已排除：{0}' -f $(if ($has) { '是' } else { '否' }))
    Say ('目录：{0}' -f $Root)
    return
}

if ($Remove) {
    if (In-List $before $Root) {
        Remove-MpPreference -ExclusionPath $Root -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 300
        if (In-List (Get-Exclusions) $Root) { Say '[失败] 删除排除未生效（可能被组策略锁定）' }
        else { Say ('[完成] 已移除排除：{0}' -f $Root) }
    }
    else { Say ('[跳过] 本来就没有这条排除：{0}' -f $Root) }
}
else {
    if (In-List $before $Root) {
        Say ('[跳过] 已存在排除：{0}' -f $Root)
    }
    else {
        Add-MpPreference -ExclusionPath $Root -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 300
        if (In-List (Get-Exclusions) $Root) { Say ('[完成] 已加入排除：{0}' -f $Root) }
        else { Say '[失败] 未生效：可能被组策略/安全中心锁定，需要手工在「病毒和威胁防护 - 排除项」里添加' }
    }
}

$after = Get-Exclusions
Say ('现在排除项：{0} 条' -f $after.Count)
foreach ($x in $after) { Say ('   {0}' -f $x) }

# 留一份记录，方便排查「为什么这台机器启动快/慢」
try {
    $rec = Join-Path $Root 'data\defender-exclusion.json'
    $obj = [ordered]@{
        root = $Root
        realtime = $rt
        removed = [bool]$Remove
        exclusions = @($after)
        at = (Get-Date).ToString('s')
    }
    ($obj | ConvertTo-Json -Depth 3) | Set-Content -LiteralPath $rec -Encoding UTF8
    Say ('记录：{0}' -f $rec)
}
catch { }
