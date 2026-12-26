#Requires -Version 5.1
<#
.SYNOPSIS
    Opt-in, read-only application, browser extension, PUP, and vulnerability hygiene audit.
.DESCRIPTION
    Collects installed software from Registry Uninstall keys (never Win32_Product),
    flags remote access software, PUPs, EOL/known-vulnerable legacy versions (offline
    heuristic - not a full live CVE database scan), checks Authenticode signatures of
    executables in sensitive top-level directories (%TEMP%, Downloads, Public), inventories
    Chromium browser extensions, and optionally checks outdated apps via winget when
    -CheckUpdates is explicitly passed.
.EXAMPLE
    .\audit-app-hygiene.ps1
.EXAMPLE
    .\audit-app-hygiene.ps1 -CheckUpdates -JsonOut .\app_hygiene.json
#>
[CmdletBinding()]
param(
    [string]$JsonOut,
    [switch]$CheckUpdates,
    [ValidateRange(5, 80)]
    [int]$MaxSignatureChecks = 30
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

$note = 'Vulnerability checks use an offline EOL/legacy version heuristic and are NOT a complete live CVE database scan. Pass -CheckUpdates to query winget for available upgrades.'

# --- 1. Installed Software Inventory (Registry only, never Win32_Product) ---
$uninstallPaths = @(
    @{ Scope = 'HKLM64'; Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' }
    @{ Scope = 'HKLM32'; Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' }
    @{ Scope = 'HKCU';   Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' }
)

$apps = New-Object System.Collections.Generic.List[object]
$seen = @{}
foreach ($up in $uninstallPaths) {
    Get-ItemProperty -Path $up.Path -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -and $_.SystemComponent -ne 1 } |
        ForEach-Object {
            $nm  = ([string]$_.DisplayName).Trim()
            $ver = ([string]$_.DisplayVersion).Trim()
            $pub = ([string]$_.Publisher).Trim()
            $dt  = ([string]$_.InstallDate).Trim()
            $key = "$nm|$ver".ToLowerInvariant()
            if (-not $seen.ContainsKey($key)) {
                $seen[$key] = $true
                [void]$apps.Add([PSCustomObject]@{
                    scope     = $up.Scope
                    name      = $nm
                    version   = $ver
                    publisher = $pub
                    date      = $dt
                })
            }
        }
}
$sortedApps = @($apps.ToArray() | Sort-Object name)

# --- 2. Remote Access Tools, PUPs & Offline EOL/Legacy Risk Heuristics ---
$remotePattern = '(?i)\b(AnyDesk|TeamViewer|RustDesk|RealVNC|TightVNC|UltraVNC|VNC Server|VNC Viewer|Splashtop|ScreenConnect|ConnectWise|Chrome Remote Desktop|Parsec|LogMeIn|GoToMyPC|Ammyy|Supremo|NoMachine|ZeroTier|Tailscale|OpenSSH)\b'
$pupPattern    = '(?i)\b(Restoro|CCleaner|Avast|AVG |McAfee WebAdvisor|Pokki|SweetLabs|Driver Booster|Driver Easy|Advanced SystemCare|Reimage|PC Speed Maximizer|OneBrowser|WebDiscover|Conduit|Ask Toolbar|ByteFence|Segurazo|SAntivirus|Freemake)\b'

$remoteApps = New-Object System.Collections.Generic.List[object]
$pupApps    = New-Object System.Collections.Generic.List[object]
$riskApps   = New-Object System.Collections.Generic.List[object]

foreach ($a in $sortedApps) {
    $n = $a.name
    $v = $a.version

    if ($n -match $remotePattern) {
        [void]$remoteApps.Add([PSCustomObject]@{ category = 'RemoteAccess'; name = $n; version = $v; publisher = $a.publisher; reason = 'Remote access / VPN / SSH software installed' })
    }
    if ($n -match $pupPattern) {
        [void]$pupApps.Add([PSCustomObject]@{ category = 'PUP'; name = $n; version = $v; publisher = $a.publisher; reason = 'Matches PUP / adware / optimizer list' })
    }

    # Offline EOL / legacy known-risk checks
    if ($n -match '(?i)Adobe Flash|Adobe AIR|Microsoft Silverlight|Internet Explorer 9|Internet Explorer 10') {
        [void]$riskApps.Add([PSCustomObject]@{ category = 'EOL'; name = $n; version = $v; publisher = $a.publisher; reason = 'End-of-life software (no security patches)' })
    } elseif ($n -match '(?i)^Java Auto Updater$' -and $v -match '^2\.') {
        [void]$riskApps.Add([PSCustomObject]@{ category = 'LegacyRisk'; name = $n; version = $v; publisher = $a.publisher; reason = 'Legacy Java updater; verify JRE version/necessity' })
    } elseif ($n -match '(?i)WinRAR' -and $v -match '^(?:[1-5]\.|6\.(?:0|1|2[0-2])(?:$|\.))') {
        [void]$riskApps.Add([PSCustomObject]@{ category = 'KnownCVE'; name = $n; version = $v; publisher = $a.publisher; reason = 'WinRAR < 6.23 (CVE-2023-38831 class risk)' })
    } elseif ($n -match '(?i)7-Zip' -and $v -match '^(?:[1-9]|1[0-9]|2[0-3])\.') {
        [void]$riskApps.Add([PSCustomObject]@{ category = 'KnownCVE'; name = $n; version = $v; publisher = $a.publisher; reason = '7-Zip < 24.x (update recommended for CVE fixes)' })
    } elseif ($n -match '(?i)Python 3\.([0-9]|1[0-1])\.' -or $n -match '(?i)OpenSSL 1\.0\.') {
        [void]$riskApps.Add([PSCustomObject]@{ category = 'LegacyRisk'; name = $n; version = $v; publisher = $a.publisher; reason = 'Older runtime branch; review security support status' })
    }
}

# --- 3. Optional Outdated Apps Check (winget, only with -CheckUpdates) ---
$outdatedStatus = 'Skipped (pass -CheckUpdates to query winget)'
$outdatedList = New-Object System.Collections.Generic.List[object]
if ($CheckUpdates) {
    $wg = Get-Command winget -ErrorAction SilentlyContinue
    if ($wg) {
        try {
            $wgOut = winget upgrade --accept-source-agreements --disable-interactivity 2>$null
            $global:LASTEXITCODE = 0
            $lines = @($wgOut | Where-Object { $_ -and $_ -notmatch '^[-\s]+$' -and $_ -notmatch 'upgrades available|Name\s+Id\s+Version' })
            foreach ($ln in $lines | Select-Object -First 40) {
                $t = $ln.Trim()
                if ($t.Length -gt 3 -and $t -notmatch '^(The following|No installed)') {
                    [void]$outdatedList.Add([PSCustomObject]@{ raw = $t })
                }
            }
            $outdatedStatus = "$($outdatedList.Count) upgrade line(s) returned by winget"
        } catch {
            $outdatedStatus = "winget error: $($_.Exception.Message.Trim())"
        }
    } else {
        $outdatedStatus = 'Unavailable (winget not installed)'
    }
}

# --- 4. Unsigned Executables in Sensitive Locations (top-level only) ---
$unsignedList = New-Object System.Collections.Generic.List[object]
$sensitiveDirs = @(
    @{ Label = 'UserTemp';  Path = $env:TEMP }
    @{ Label = 'Downloads'; Path = (Join-Path $env:USERPROFILE 'Downloads') }
    @{ Label = 'Public';    Path = 'C:\Users\Public' }
)
$sigCount = 0
:outerSig foreach ($sd in $sensitiveDirs) {
    if ($sd.Path -and (Test-Path -LiteralPath $sd.Path)) {
        $files = @(Get-ChildItem -LiteralPath $sd.Path -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension.ToLowerInvariant() -in @('.exe', '.dll', '.msi', '.ps1') })
        foreach ($f in $files) {
            if ($sigCount -ge $MaxSignatureChecks) { break outerSig }
            $sigCount++
            try {
                $sig = Get-AuthenticodeSignature -LiteralPath $f.FullName -ErrorAction Stop
                if ($sig.Status -ne 'Valid') {
                    [void]$unsignedList.Add([PSCustomObject]@{
                        location  = $sd.Label
                        name      = $f.Name
                        path      = $f.FullName
                        signature = [string]$sig.Status
                        size_mb   = [math]::Round($f.Length / 1MB, 2)
                    })
                }
            } catch { }
        }
    }
}

# --- 5. Browser Extensions (Chromium profiles) ---
$extList = New-Object System.Collections.Generic.List[object]
$browsers = @(
    @{ Name = 'Chrome';  Root = "$env:LOCALAPPDATA\Google\Chrome\User Data" }
    @{ Name = 'Edge';    Root = "$env:LOCALAPPDATA\Microsoft\Edge\User Data" }
    @{ Name = 'Brave';   Root = "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data" }
    @{ Name = 'Vivaldi'; Root = "$env:LOCALAPPDATA\Vivaldi\User Data" }
    @{ Name = 'Opera';   Root = "$env:APPDATA\Opera Software\Opera Stable" }
    @{ Name = 'OperaGX'; Root = "$env:APPDATA\Opera Software\Opera GX Stable" }
)
foreach ($b in $browsers) {
    if (-not (Test-Path -LiteralPath $b.Root)) { continue }
    $profiles = @(Get-ChildItem -LiteralPath $b.Root -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' })
    # Opera / Opera GX store Extensions directly in the root profile folder
    if ($b.Name -like 'Opera*' -and (Test-Path -LiteralPath (Join-Path $b.Root 'Extensions'))) {
        $profiles += Get-Item -LiteralPath $b.Root
    }
    foreach ($pr in $profiles) {
        $extDir = Join-Path $pr.FullName 'Extensions'
        if (-not (Test-Path -LiteralPath $extDir)) { continue }
        Get-ChildItem -LiteralPath $extDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $eid = $_.Name
            $verDir = Get-ChildItem -LiteralPath $_.FullName -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
            if ($verDir) {
                $mfPath = Join-Path $verDir.FullName 'manifest.json'
                $ename = $eid
                if (Test-Path -LiteralPath $mfPath) {
                    try {
                        $mf = [IO.File]::ReadAllText($mfPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
                        if ($mf.name -and $mf.name -notlike '__MSG_*') { $ename = [string]$mf.name }
                    } catch { }
                }
                [void]$extList.Add([PSCustomObject]@{
                    browser = $b.Name
                    profile = $pr.Name
                    id      = $eid
                    version = $verDir.Name
                    name    = $ename
                })
            }
        }
    }
}

$result = [PSCustomObject]@{
    timestamp       = (Get-Date).ToString('o')
    hostname        = $env:COMPUTERNAME
    note            = $note
    outdated_status = $outdatedStatus
    summary         = [PSCustomObject]@{
        installed_count    = $sortedApps.Count
        remote_access      = $remoteApps.Count
        pup_count          = $pupApps.Count
        risk_count         = $riskApps.Count
        unsigned_sensitive = $unsignedList.Count
        extensions_count   = $extList.Count
        outdated_count     = $outdatedList.Count
    }
    remote_access      = $remoteApps.ToArray()
    pups               = $pupApps.ToArray()
    known_risks        = $riskApps.ToArray()
    unsigned_sensitive = $unsignedList.ToArray()
    extensions         = $extList.ToArray()
    outdated           = $outdatedList.ToArray()
    installed_apps     = $sortedApps
}

Write-Output '=== APPLICATION & VULNERABILITY HYGIENE AUDIT (READ-ONLY) ==='
Write-Output "Note: $note"
Write-Output ("Apps: {0} | RemoteAccess: {1} | PUPs: {2} | EOL/KnownRisk: {3} | UnsignedSensitive: {4} | Extensions: {5} | Outdated: {6}" -f `
    $sortedApps.Count, $remoteApps.Count, $pupApps.Count, $riskApps.Count, $unsignedList.Count, $extList.Count, $outdatedStatus)

if ($JsonOut) {
    $resolvedOut = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonOut)
    $parent = Split-Path -Parent $resolvedOut
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $jsonText = $result | ConvertTo-Json -Depth 7 -ErrorAction Stop
    [System.IO.File]::WriteAllText($resolvedOut, [string]$jsonText, (New-Object System.Text.UTF8Encoding($false)))
    Write-Output "[OK] App hygiene JSON saved to: $resolvedOut"
}

Write-Output '=== APP_HYGIENE_AUDIT_DONE ==='
