param([switch]$NoPause)

# post-reboot-check.ps1
# Post-reboot self check: is the device identity locked?
# Read-only. All output in English to avoid PS5.1 + UTF-8-no-BOM mojibake on Chinese paths.
#
# Judgement is based on MachineGuid vs the two device-id files, NOT on log scanning,
# because log scanning self-contaminates (our own grep commands get written into logs).

$ErrorActionPreference = 'SilentlyContinue'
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
$DATA  = Join-Path $ROOT '.workbuddy'
# 本盘自己的设备 ID（首次运行由 init-portable.ps1 随机生成，不是写死的常量）
$FIXED = ''
$idRef = Join-Path $DATA 'device-id'
if (Test-Path -LiteralPath $idRef) { try { $FIXED = ([System.IO.File]::ReadAllText($idRef)).Trim() } catch { } }
# 报告放 logs\：程序根只允许 WorkBuddy.lnk 和 nul 两个文件。
$log   = Join-Path $ROOT 'logs\重启后自检.txt'
if (-not (Test-Path (Split-Path -Parent $log))) { New-Item -ItemType Directory -Path (Split-Path -Parent $log) -Force | Out-Null }
$lines = New-Object System.Collections.ArrayList

function A([string]$s) { [void]$lines.Add($s) }
function H([string]$s) { [void]$lines.Add(''); [void]$lines.Add('---- ' + $s + ' ----') }

A ('WorkBuddy portable - post-reboot self check')
A ('time: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))

# ---------- 1) MachineGuid ----------
H '1) Current MachineGuid'
$mg = $null
try {
    $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\Cryptography')
    if ($k) { $mg = [string]$k.GetValue('MachineGuid') }
} catch { }
if ($mg) {
    A ('  value  : ' + $mg)
    if ($FIXED -and $mg -eq $FIXED) {
        A '  state  : SAME as the locked id'
        A '           (the locked value happens to equal this machine fingerprint)'
    } else {
        A '  state  : differs from the locked USB id - this is EXPECTED'
        A '           the lock value is USB-dedicated, never derived from any machine.'
    }
} else {
    A '  cannot read MachineGuid (blocked by policy)'
}

# ---------- 2) device id files ----------
H '2) Device id files on USB'
$devVal = ''
$machVal = ''
foreach ($name in @('device-id','device-id.machine')) {
    $p = Join-Path $DATA $name
    if (Test-Path -LiteralPath $p) {
        $v = ([System.IO.File]::ReadAllText($p)).Trim()
        if ($name -eq 'device-id') { $devVal = $v } else { $machVal = $v }
        if ($FIXED -and $v -eq $FIXED) { A ('  [PASS] ' + $name + ' = ' + $v) }
        else               { A ('  [FAIL] ' + $name + ' = ' + $v) }
    } else {
        A ('  [FAIL] ' + $name + ' is missing')
    }
}

# ---------- 3) real DEVICE_ID_RESET records ----------
H '3) DEVICE_ID_RESET records in today log (exact pattern)'
$today = Get-Date -Format 'yyyy-MM-dd'
$dir = Join-Path $DATA ('logs\' + $today)
$real = @()
if (Test-Path -LiteralPath $dir) {
    # exact pattern: "DEVICE_ID_RESET] reason=" - avoids matching command echo lines
    $real = @(Get-ChildItem -LiteralPath $dir -Filter '*.log' |
              Select-String -Pattern 'DEVICE_ID_RESET\] reason=' )
}
A ('  count today: ' + $real.Count)
if ($real.Count -gt 0) {
    $last = $real[$real.Count - 1].Line
    if ($last.Length -gt 200) { $last = $last.Substring(0,200) + '...' }
    A ('  latest     : ' + $last)
    A '  note       : records before your last launch are history, not a new drift.'
}

# ---------- 4) processes ----------
H '4) Running processes'
$proc = Get-Process -Name 'WorkBuddy-app' -ErrorAction SilentlyContinue
if ($proc) {
    $proc | Group-Object { $_.Path.Substring(0,1) } | ForEach-Object {
        A ('  drive ' + $_.Name + ': ' + $_.Count + ' process(es)')
    }
    $first = $proc | Sort-Object StartTime | Select-Object -First 1
    A ('  earliest start: ' + $first.StartTime.ToString('yyyy-MM-dd HH:mm:ss'))
} else {
    A '  not running (start it from the launcher first, then re-run this check)'
}

# ---------- 4.5) cookie master key layer (decides whether login survives) ----------
H '4.5) Cookie master key (login persistence)'
Add-Type -AssemblyName System.Security
$SESS = Join-Path $DATA 'app\session'
$LS   = Join-Path $SESS 'Local State'
$KEYF = Join-Path $SESS '.portable-cookie-key'
$curKey   = $null
$diskKey  = $null
$lsExists = Test-Path -LiteralPath $LS
if (Test-Path -LiteralPath $KEYF) { $diskKey = [System.IO.File]::ReadAllBytes($KEYF) }
if ($lsExists) {
    $ltxt = [System.IO.File]::ReadAllText($LS)
    $mm = [regex]::Match($ltxt, '"encrypted_key"\s*:\s*"([^"]*)"')
    if ($mm.Success) {
        $raw = [Convert]::FromBase64String($mm.Groups[1].Value)
        if ($raw.Length -gt 5) {
            $bl = New-Object byte[] ($raw.Length - 5)
            [Array]::Copy($raw, 5, $bl, 0, $bl.Length)
            try {
                $curKey = [System.Security.Cryptography.ProtectedData]::Unprotect(
                    $bl, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
            } catch { $curKey = $null }
        }
    } else { A '  [FAIL] no encrypted_key in Local State' }
} else {
    A '  [WARN] Local State missing (app never started on this drive?)'
}
$curLen  = 0; if ($curKey)  { $curLen  = $curKey.Length }
$diskLen = 0; if ($diskKey) { $diskLen = $diskKey.Length }
A ('  portable key   : ' + $(if ($diskKey) { "present, $diskLen bytes" } else { 'MISSING' }))
A ('  current key    : ' + $(if ($curKey)  { "decryptable, $curLen bytes" } else { 'NOT decryptable by this machine' }))
if ($curKey -and $diskKey -and [Convert]::ToBase64String($curKey) -eq [Convert]::ToBase64String($diskKey)) {
    A '  [PASS] current cookie key == portable key -> existing cookies are usable, no re-login needed'
} elseif ($curKey -and -not $diskKey) {
    A '  [WARN] no portable key yet -> run: bin\portable-session.ps1 -Export'
} elseif ($diskKey -and -not $curKey) {
    A '  [FAIL] portable key exists but Local State still cannot be decrypted'
    A '         -> launcher did not run the rewrap step before the app started'
} else {
    A '  [WARN] neither side available -> one manual login is required'
}

# what did the launcher do this launch?
$rw = Join-Path $ROOT 'data\session-rewrap.log'
if (Test-Path -LiteralPath $rw) {
    $rwTxt = (Get-Content -LiteralPath $rw -Raw)
    if ($rwTxt) {
        $rwTxt = $rwTxt -replace "`r`n", ' | '
        A ('  launcher rewrap: ' + $rwTxt.Trim())
    }
} else {
    A '  launcher rewrap: no log (launcher not used, or step not reached)'
}

# ---------- 5) C drive dir ----------
H '5) C drive .workbuddy (must stay untouched)'
$dot = Join-Path $env:USERPROFILE '.workbuddy'
if (Test-Path -LiteralPath $dot) {
    $i = Get-Item -LiteralPath $dot -Force
    if ($i.LinkType) {
        A ('  [WARN] it is a link -> ' + $i.Target)
        A '         should not happen: launcher no longer creates junctions.'
    } else {
        $n = 0
        $n = @(Get-ChildItem -LiteralPath $dot -Recurse -File -Force).Count
        A ('  real folder, files = ' + $n + '  (expected small: logs only)')
    }
} else {
    A '  not present (clean)'
}

# ---------- VERDICT ----------
H 'VERDICT'

# A) login persistence (cookie key layer) - decisive, can be judged right now
$keyOk = ($curKey -and $diskKey -and [Convert]::ToBase64String($curKey) -eq [Convert]::ToBase64String($diskKey))
if ($keyOk) {
    A '  [PASS] LOGIN  : cookie key is valid on this machine and matches the USB key.'
    A '         Existing cookies remain readable, so the app should skip the login screen.'
} elseif ($diskKey) {
    A '  [FAIL] LOGIN  : portable key present but Local State still undecryptable.'
    A '         Run bin\portable-session.ps1 manually, then start via the launcher again.'
} else {
    A '  [WARN] LOGIN  : no portable key. Log in once, then run portable-session.ps1 -Export.'
}

# B) device identity lock (device-id layer)
if (-not $mg) {
    A '  [UNKNOWN] DEVICE : cannot read MachineGuid.'
} elseif ($FIXED -and $mg -eq $FIXED) {
    A '  [INFO]  DEVICE : MachineGuid equals the locked id on this machine.'
    A '         Both device-id files are still on the locked value, so identity is stable.'
    A '         (This machine never exercises the change branch; verify on the host PC.)'
    if ($FIXED -and $devVal -eq $FIXED -and $machVal -eq $FIXED) {
        A '         device-id files: PASS'
    } else {
        A '         device-id files: FAIL (a file drifted away from the locked value)'
    }
} elseif ($FIXED -and $devVal -eq $FIXED -and $machVal -eq $FIXED) {
    A '  [PASS]  DEVICE : MachineGuid changed, both device-id files stayed locked.'
    A '         -> the override env var was inherited, identity no longer follows the machine.'
} else {
    A '  [FAIL]  DEVICE : MachineGuid changed and device-id drifted with it.'
    A '         -> env var not inherited. Quit WorkBuddy and start via 启动 WorkBuddy.cmd only.'
}

if ($real.Count -gt 0) {
    A ('  note: DEVICE_ID_RESET lines in today log = ' + $real.Count + ' (history before this launch)')
}

$text = $lines -join "`r`n"
Write-Host $text
try { [System.IO.File]::WriteAllText($log, $text, (New-Object System.Text.UTF8Encoding($true))) } catch { }
Write-Host ''
Write-Host ('saved to: ' + $log)
Write-Host ''
if (-not $NoPause) { Read-Host 'Press Enter to close' }
