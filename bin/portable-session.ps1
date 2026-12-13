# portable-session.ps1 - keep Chromium cookie master key on the USB drive,
# so login survives machine restore / machine change.
#
# Why: Local State -> os_crypt.encrypted_key = "DPAPI" + DPAPI blob(32-byte AES key).
#      DPAPI is bound to the current machine's user master key. Restore cards rebuild it,
#      so the key cannot be decrypted -> all cookies become unreadable -> login required again.
# How: store the raw 32-byte key on the USB drive, and re-protect it with the current
#      machine's DPAPI before every launch.
param(
    [switch]$Export,   # dump the currently decryptable key to the USB drive
    [switch]$Check,    # detect only, no write
    [switch]$Quiet
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security

$ROOT = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if (-not (Test-Path (Join-Path $ROOT '.workbuddy\.wb-portable.marker'))) {{
    $probe = $ROOT
    for ($k = 0; $k -lt 3; $k++) {{
        $probe = Split-Path -Parent $probe
        if (-not $probe) {{ break }}
        if (Test-Path (Join-Path $probe '.workbuddy\.wb-portable.marker')) {{ $ROOT = $probe; break }}
    }}
}}
$SESSION = Join-Path $ROOT '.workbuddy\app\session'
$LS      = Join-Path $SESSION 'Local State'
$KEYFILE = Join-Path $SESSION '.portable-cookie-key'
$BAK     = Join-Path $SESSION 'Local State.bak'
$COOK    = Join-Path $SESSION 'Network\Cookies'
$BKD     = Join-Path $ROOT 'data\backup'
$COOKBK  = Join-Path $BKD 'Cookies.latest'
$COOKPV  = Join-Path $BKD 'Cookies.prev'

function Say($m) { if (-not $Quiet) { Write-Output $m } }

# ---- cookie db guard: keep a copy, restore it if the app wiped it on a bad key ----
# Runs before the app starts, so the file is not locked here.
function Protect-CookieDb {
    if (-not (Test-Path $BKD)) {
        try { New-Item -ItemType Directory -Path $BKD -Force | Out-Null } catch { return }
    }
    $goodBk = $false
    if ((Test-Path $COOKBK) -and ((Get-Item $COOKBK).Length -gt 4096)) { $goodBk = $true }

    if (Test-Path $COOK) {
        # A wiped SQLite db is still ~20 KB, so size is not a valid signal.
        # Look for the login domain string in host_key column instead (stored in plaintext).
        $hasCookie = $false
        $len = 0
        try {
            $len = (Get-Item $COOK).Length
            $bytes = [System.IO.File]::ReadAllBytes($COOK)
            $txt = [System.Text.Encoding]::ASCII.GetString($bytes)
            if ($txt.Contains('workbuddy.cn')) { $hasCookie = $true }
        } catch {
            Say 'COOKBK  skip (locked by running app)'
            return
        }
        if ($hasCookie) {
            try {
                if (Test-Path $COOKBK) { Copy-Item $COOKBK $COOKPV -Force -ErrorAction SilentlyContinue }
                Copy-Item $COOK $COOKBK -Force
                Say ('COOKBK  saved ' + $len + ' bytes (contains login domain)')
            } catch { Say ('COOKBK  save failed: ' + $_.Exception.Message) }
        } elseif ($goodBk) {
            try {
                Copy-Item $COOKBK $COOK -Force
                Say ('COOKBK  current db has no login cookie -> restored from backup (' + (Get-Item $COOKBK).Length + ' bytes)')
            } catch { Say ('COOKBK  restore failed: ' + $_.Exception.Message) }
        } else {
            Say 'COOKBK  current db has no login cookie and no good backup -> nothing to do'
        }
    } elseif ($goodBk) {
        try {
            Copy-Item $COOKBK $COOK -Force
            Say 'COOKBK  db missing, restored from backup'
        } catch { Say ('COOKBK  restore failed: ' + $_.Exception.Message) }
    }
}

Protect-CookieDb

if (-not (Test-Path $LS)) { Say ('SKIP  Local State not found: ' + $LS); return }

$txt = [System.IO.File]::ReadAllText($LS)
$m = [regex]::Match($txt, '"encrypted_key"\s*:\s*"([^"]*)"')
if (-not $m.Success) { Say 'SKIP  no os_crypt.encrypted_key in Local State'; return }
$curB64 = $m.Groups[1].Value
$curRaw = [Convert]::FromBase64String($curB64)

$curPlain = $null
if ($curRaw.Length -gt 5) {
    $blob = New-Object byte[] ($curRaw.Length - 5)
    [Array]::Copy($curRaw, 5, $blob, 0, $blob.Length)
    try {
        $curPlain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $blob, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
    } catch { $curPlain = $null }
}

$diskPlain = $null
if (Test-Path $KEYFILE) { $diskPlain = [System.IO.File]::ReadAllBytes($KEYFILE) }

$cl = 0; if ($curPlain) { $cl = $curPlain.Length }
$dl = 0; if ($diskPlain) { $dl = $diskPlain.Length }
Say ('STATE current_decryptable=' + [bool]$curPlain + '  disk_key=' + [bool]$diskPlain + '  current_len=' + $cl + '  disk_len=' + $dl)

if ($Export) {
    if (-not $curPlain) { Say 'EXPORT FAIL  current machine cannot decrypt (one login needed first)'; return }
    [System.IO.File]::WriteAllBytes($KEYFILE, $curPlain)
    Say ('EXPORT OK  key saved, ' + $curPlain.Length + ' bytes -> ' + $KEYFILE)
    return
}

if (-not $diskPlain -and $curPlain) {
    [System.IO.File]::WriteAllBytes($KEYFILE, $curPlain)
    $diskPlain = $curPlain
    Say 'SEED  no disk key, exported from current machine'
}

if ($Check) { return }

if (-not $diskPlain) {
    Say 'WARN  no portable key and current machine cannot decrypt -> app will require login once'
    return
}
if ($diskPlain.Length -ne 32 -and $diskPlain.Length -ne 16) {
    Say ('WARN  unexpected key length ' + $diskPlain.Length + ', skip write'); return
}

if ($curPlain -and [Convert]::ToBase64String($curPlain) -eq [Convert]::ToBase64String($diskPlain)) {
    Say 'OK   already valid on this machine, nothing to rewrite'
    return
}

$newBlob = [System.Security.Cryptography.ProtectedData]::Protect(
    $diskPlain, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
$full = New-Object byte[] (5 + $newBlob.Length)
[Text.Encoding]::ASCII.GetBytes('DPAPI').CopyTo($full, 0)
$newBlob.CopyTo($full, 5)
$newB64 = [Convert]::ToBase64String($full)

try { [System.IO.File]::Copy($LS, $BAK, $true) } catch {}

$newTxt = [regex]::Replace($txt, '("encrypted_key"\s*:\s*")[^"]*(")', {
    param($mm) $mm.Groups[1].Value + $newB64 + $mm.Groups[2].Value
})
[System.IO.File]::WriteAllText($LS, $newTxt, (New-Object System.Text.UTF8Encoding($false)))
Say 'REWRAP OK  encrypted_key re-protected for this machine'

$verifyTxt = [System.IO.File]::ReadAllText($LS)
$vm = [regex]::Match($verifyTxt, '"encrypted_key"\s*:\s*"([^"]*)"')
$vr = [Convert]::FromBase64String($vm.Groups[1].Value)
$vb = New-Object byte[] ($vr.Length - 5)
[Array]::Copy($vr, 5, $vb, 0, $vb.Length)
try {
    $vp = [System.Security.Cryptography.ProtectedData]::Unprotect($vb, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
    if ([Convert]::ToBase64String($vp) -eq [Convert]::ToBase64String($diskPlain)) {
        Say 'VERIFY PASS  key round-trip matches disk key'
    } else { Say 'VERIFY FAIL  key mismatch after rewrite' }
} catch { Say ('VERIFY FAIL  cannot decrypt after rewrite: ' + $_.Exception.Message) }
return
