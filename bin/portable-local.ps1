param(
    [string]$Root = "",
    [string]$LinkRoot = "",
    [switch]$Force,
    [switch]$DryRun
)

# ---------------------------------------------------------------------------
# Portable product-data relocation (the real fix for "login lost every boot")
#
# The desktop login session is NOT stored in cookies and NOT in
# Electron safeStorage/DPAPI. It is a JSON envelope file at:
#   %LOCALAPPDATA%\CodeBuddyExtension\Data\Public\auth\workbuddy-desktop.info
# Fields are sealed as {$wbEncrypted:1, envelope:...} with the keyId of the
# keyblob static-v1 slot, i.e. the secret in <root>\.workbuddy\keyblob which
# is compiled into the build (machine independent, portable).
# Only the default file location is on C:, and a restore card wipes C: on boot.
#
# FIX: make %LOCALAPPDATA%\CodeBuddyExtension a junction into the USB drive.
# The USB copy is authoritative; a local copy never overwrites it.
# ---------------------------------------------------------------------------

$ErrorActionPreference = 'SilentlyContinue'

if (-not $Root -or $Root.Trim() -eq '') {
    $Root = Split-Path -Parent $PSScriptRoot
}
$Root = $Root.TrimEnd('\')

$dataDir = Join-Path $Root 'data'
$backupDir = Join-Path $dataDir 'backup'
if (-not (Test-Path $dataDir)) { New-Item -ItemType Directory -Path $dataDir -Force | Out-Null }
if (-not (Test-Path $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
$logFile = Join-Path $dataDir 'portable-local.log'

function WriteLog([string]$msg) {
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
    if (-not $DryRun) { Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8 }
    Write-Host $line
}

function Test-AppRunning {
    return ($null -ne (Get-Process -Name 'WorkBuddy-app' -ErrorAction SilentlyContinue))
}

function Test-IsReparse([string]$path) {
    $i = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if ($null -eq $i) { return $false }
    return [bool]($i.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}

function Get-JunctionTarget([string]$path) {
    $parent = Split-Path -Parent $path
    $leaf = Split-Path -Leaf $path
    $pat = [regex]::Escape($leaf) + '\s*\[(.+?)\]'
    $out = & "$env:SystemRoot\System32\cmd.exe" /c dir /al "$parent" 2>$null
    foreach ($line in $out) {
        if ($line -match $pat) { return $Matches[1] }
    }
    return ''
}

function New-Junction([string]$link, [string]$target) {
    if (-not (Test-Path $target)) { New-Item -ItemType Directory -Path $target -Force | Out-Null }
    $parent = Split-Path -Parent $link
    if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    & "$env:SystemRoot\System32\cmd.exe" /c mklink /J "$link" "$target" 2>&1 | Out-Null
    WriteLog ('mklink /J rc=' + $LASTEXITCODE)
    return ($LASTEXITCODE -eq 0)
}

function Remove-Junction([string]$link) {
    # non recursive delete of a reparse point: removes the link only
    try { [System.IO.Directory]::Delete($link, $false) } catch { Remove-Item -LiteralPath $link -Force }
    return (-not (Test-Path $link))
}

function Remove-RealDir([string]$path) {
    for ($i = 1; $i -le 3; $i++) {
        try { [System.IO.Directory]::Delete($path, $true) } catch { try { Remove-Item -LiteralPath $path -Recurse -Force } catch {} }
        if (-not (Test-Path $path)) { return $true }
        Start-Sleep -Milliseconds 800
    }
    return $false
}

function Copy-Tree([string]$src, [string]$dst) {
    if (-not (Test-Path $dst)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }
    & "$env:SystemRoot\System32\robocopy.exe" "$src" "$dst" /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
    $code = $LASTEXITCODE
    if ($code -ge 8) { return ('robocopy-failed code=' + $code) }
    $s = @(Get-ChildItem -LiteralPath $src -Recurse -File -Force -ErrorAction SilentlyContinue)
    $d = @(Get-ChildItem -LiteralPath $dst -Recurse -File -Force -ErrorAction SilentlyContinue)
    if ($s.Count -ne $d.Count) { return ('count-mismatch src=' + $s.Count + ' dst=' + $d.Count) }
    $sumS = ($s | Measure-Object -Property Length -Sum).Sum
    $sumD = ($d | Measure-Object -Property Length -Sum).Sum
    if ($sumS -ne $sumD) { return ('size-mismatch src=' + $sumS + ' dst=' + $sumD) }
    return 'ok'
}

# ---------------------------------------------------------------------------
$target = Join-Path $Root 'localdata\CodeBuddyExtension'
$links = @()
if ($LinkRoot -and $LinkRoot.Trim() -ne '') {
    $links += (Join-Path $LinkRoot 'CodeBuddyExtension')
} else {
    if ($env:LOCALAPPDATA) { $links += (Join-Path $env:LOCALAPPDATA 'CodeBuddyExtension') }
    if ($env:USERPROFILE) {
        $alt = Join-Path $env:USERPROFILE 'AppData\Local\CodeBuddyExtension'
        if ($links -notcontains $alt) { $links += $alt }
    }
}

WriteLog ('ROOT=' + $Root)
WriteLog ('TARGET=' + $target)
WriteLog ('DRYRUN=' + [bool]$DryRun)

$busy = (Test-AppRunning) -and (-not $Force)
if ($busy) { WriteLog 'WorkBuddy is running: swap deferred' }

foreach ($link in $links) {
    WriteLog ('--- LINK ' + $link)
    if ($DryRun) {
        WriteLog ('exists=' + (Test-Path $link) + ' reparse=' + (Test-IsReparse $link) + ' target=' + (Get-JunctionTarget $link))
        continue
    }

    if (-not (Test-Path $link)) {
        if (New-Junction $link $target) { WriteLog 'junction created (fresh profile)'; continue }
        WriteLog 'junction unavailable -> fallback copy'
        New-Item -ItemType Directory -Path (Join-Path $link 'Data\Public\auth') -Force | Out-Null
        $srcAuth0 = Join-Path $target 'Data\Public\auth\workbuddy-desktop.info'
        if (Test-Path $srcAuth0) {
            Copy-Item -LiteralPath $srcAuth0 -Destination (Join-Path $link 'Data\Public\auth\workbuddy-desktop.info') -Force
            WriteLog 'fallback: session copied into local profile (read only for this run)'
        }
        continue
    }

    if (Test-IsReparse $link) {
        $cur = Get-JunctionTarget $link
        WriteLog ('current target=' + $cur)
        if ($cur -eq $target) { WriteLog 'junction OK'; continue }
        if ($busy) { WriteLog 'junction stale but app running: deferred'; continue }
        if (Remove-Junction $link) {
            if (New-Junction $link $target) { WriteLog 'junction re-pointed' } else { WriteLog 'FAILED to re-point junction' }
        } else {
            WriteLog 'FAILED to remove stale junction'
        }
        continue
    }

    # --- a real directory is in the way -------------------------------------
    $srcAuth = Join-Path $link 'Data\Public\auth\workbuddy-desktop.info'
    $dstAuth = Join-Path $target 'Data\Public\auth\workbuddy-desktop.info'
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

    if ((Test-Path $dstAuth) -and (Test-Path $srcAuth)) {
        $tc = (Get-Item -LiteralPath $srcAuth -Force).LastWriteTimeUtc
        $tu = (Get-Item -LiteralPath $dstAuth -Force).LastWriteTimeUtc
        Copy-Item -LiteralPath $srcAuth -Destination (Join-Path $backupDir ('auth-local-' + $stamp + '.info')) -Force
        if ($tc -gt $tu) {
            $res = Copy-Tree $link $target
            WriteLog ('local session is newer, copied to usb: ' + $res)
        } else {
            $res = 'usb-authoritative'
            WriteLog 'usb session is newer or equal: kept'
        }
    } elseif (Test-Path $srcAuth) {
        Copy-Item -LiteralPath $srcAuth -Destination (Join-Path $backupDir ('auth-local-' + $stamp + '.info')) -Force
        $res = Copy-Tree $link $target
        WriteLog ('copy local session -> usb: ' + $res)
    } else {
        $res = 'nothing-to-copy'
        WriteLog 'no session on either side'
    }

    if ($res -ne 'ok' -and $res -ne 'usb-authoritative' -and $res -ne 'nothing-to-copy') {
        WriteLog 'MIGRATION ABORTED (source kept intact)'
        continue
    }

    if ($busy) { WriteLog 'real directory but app running: deferred to next launch'; continue }

    if (-not (Remove-RealDir $link)) { WriteLog 'FAILED to remove local directory (file in use)'; continue }
    WriteLog 'local directory removed'

    if (New-Junction $link $target) {
        WriteLog 'junction created after migration'
    } else {
        WriteLog 'FAILED to create junction -> restoring plain directory'
        New-Item -ItemType Directory -Path $link -Force | Out-Null
        Copy-Tree $target $link | Out-Null
    }
}

# ---------------------------------------------------------------------------
# secondary: connector key fallback store (~/.workbuddy-key-fallback)
# 32 byte raw keys, not DPAPI blobs, so they are portable as well. Keeping them
# on the stick prevents "connectors need to be re-authorized" on a fresh host.
# ---------------------------------------------------------------------------
if (-not $LinkRoot -and $env:USERPROFILE) {
    $pairLink = Join-Path $env:USERPROFILE '.workbuddy-key-fallback'
    $pairTarget = Join-Path $Root 'localdata\.workbuddy-key-fallback'
    WriteLog ('--- AUX ' + $pairLink)
    if ($DryRun) {
        WriteLog ('exists=' + (Test-Path $pairLink) + ' reparse=' + (Test-IsReparse $pairLink) + ' target=' + (Get-JunctionTarget $pairLink))
    } elseif (-not (Test-Path $pairLink)) {
        if (New-Junction $pairLink $pairTarget) { WriteLog 'aux junction created' } else { WriteLog 'aux junction failed' }
    } elseif (Test-IsReparse $pairLink) {
        if ((Get-JunctionTarget $pairLink) -eq $pairTarget) {
            WriteLog 'aux junction OK'
        } elseif (-not $busy -and (Remove-Junction $pairLink)) {
            if (New-Junction $pairLink $pairTarget) { WriteLog 'aux junction re-pointed' }
        }
    } elseif ($busy) {
        WriteLog 'aux real dir, app running: deferred'
    } else {
        $hasTarget = @(Get-ChildItem -LiteralPath $pairTarget -Recurse -File -Force -ErrorAction SilentlyContinue)
        if ($hasTarget.Count -eq 0) {
            $res = Copy-Tree $pairLink $pairTarget
            WriteLog ('aux copy local -> usb: ' + $res)
        } else {
            $res = 'usb-authoritative'
            WriteLog 'aux usb copy present: kept'
        }
        if ($res -eq 'ok' -or $res -eq 'usb-authoritative') {
            if (Remove-RealDir $pairLink) {
                if (New-Junction $pairLink $pairTarget) { WriteLog 'aux junction created after migration' }
            } else {
                WriteLog 'aux FAILED to remove local dir'
            }
        }
    }
}

# ---------------------------------------------------------------------------
# keyblob safety net: the auth ciphertext cannot be opened without it
# ---------------------------------------------------------------------------
$kb = Join-Path $Root '.workbuddy\keyblob'
$kbBak = Join-Path $backupDir 'keyblob.bak'
if ($DryRun) {
    WriteLog ('keyblob exists=' + (Test-Path $kb) + ' backup=' + (Test-Path $kbBak))
} elseif (Test-Path $kb) {
    if (-not (Test-Path $kbBak)) {
        Copy-Item -LiteralPath $kb -Destination $kbBak -Force
        WriteLog 'keyblob backed up'
    } else {
        $h1 = (Get-FileHash -LiteralPath $kb -Algorithm SHA256).Hash
        $h2 = (Get-FileHash -LiteralPath $kbBak -Algorithm SHA256).Hash
        if ($h1 -ne $h2) {
            $alt = Join-Path $backupDir ('keyblob.' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.bak')
            Copy-Item -LiteralPath $kb -Destination $alt -Force
            Copy-Item -LiteralPath $kb -Destination $kbBak -Force
            WriteLog ('keyblob changed, archived previous copy -> ' + $alt)
        } else {
            WriteLog 'keyblob matches backup'
        }
    }
} elseif (Test-Path $kbBak) {
    Copy-Item -LiteralPath $kbBak -Destination $kb -Force
    WriteLog 'RESTORED keyblob from backup (session depends on it)'
} else {
    WriteLog 'keyblob missing and no backup'
}

# ---------------------------------------------------------------------------
$finalAuth = Join-Path $target 'Data\Public\auth\workbuddy-desktop.info'
$state = 'missing'
if (Test-Path $finalAuth) {
    $state = 'present bytes=' + (Get-Item -LiteralPath $finalAuth -Force).Length
}
WriteLog ('PORTABLE-LOCAL result: auth-on-usb ' + $state)
if (-not $DryRun) { WriteLog 'done' }
