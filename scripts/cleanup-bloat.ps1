#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Modular, safe Windows 10/11 debloat and HDD optimization script.
.DESCRIPTION
    Preserves personal files, hardware drivers, Windows Defender real-time protection,
    and essential Store apps. Uses per-uninstaller timeouts so non-interactive SSH
    sessions never hang on hidden GUI prompts.
.EXAMPLE
    .\cleanup-bloat.ps1 -Tier1PUPs -Tier2OEM -Tier3UWPAndTelemetry -ThrottleDefenderAndHDD -ClearTemp
.EXAMPLE
    .\cleanup-bloat.ps1 -All -DisableOneDriveStartup -DisableWSearch -DryRun
#>
[CmdletBinding()]
param(
    [switch]$All,
    [switch]$Tier1PUPs,
    [switch]$Tier2OEM,
    [switch]$Tier3UWPAndTelemetry,
    [switch]$ThrottleDefenderAndHDD,
    [switch]$RestoreDefenderDefaults,
    [switch]$DisableSysMain,
    [switch]$DisableOneDriveStartup,
    [switch]$DisableWSearch,
    [switch]$OptimizeVisualFX,
    [switch]$CleanUpdateCache,
    [switch]$ClearTemp,
    [string[]]$Exclude = @(),
    [string]$ExcludeFile,
    [string]$ManifestPath,
    [switch]$RequireApprovedPlan,
    [switch]$DryRun,
    [int]$TimeoutSeconds = 90
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'
if ($env:WINSPECT_AUDIT_ONLY -eq '1') {
    Write-Output "[ERROR] [AUDIT-ONLY-GUARD] cleanup-bloat.ps1 refused to run while AuditOnly mode is active."
    exit 2
}
$script:CleanupErrors = New-Object System.Collections.Generic.List[string]

if ($RequireApprovedPlan -or $ManifestPath) {
    if (-not $ManifestPath) {
        Write-Output "[ERROR] [APPROVAL-GATE] -RequireApprovedPlan requires -ManifestPath."
        exit 2
    }
    $mmScript = Join-Path $PSScriptRoot 'manage-manifest.ps1'
    if (-not (Test-Path -LiteralPath $mmScript)) {
        Write-Output "[ERROR] [APPROVAL-GATE] manage-manifest.ps1 not found at $mmScript"
        exit 3
    }
    try {
        $verifyOut = & $mmScript -Action verify -ManifestPath $ManifestPath
        if ($verifyOut -notmatch 'Approved=True') {
            Write-Output "[ERROR] [APPROVAL-GATE] Manifest plan is not approved: $ManifestPath"
            exit 2
        }
        Write-Output "=== APPROVAL GATE PASSED: $verifyOut ==="
    } catch {
        Write-Output "[ERROR] [APPROVAL-GATE] $($_.Exception.Message)"
        exit 2
    }
}

# ==============================================================================
# EXCLUSION NORMALIZATION & INTEGRITY VERIFICATION
# ==============================================================================
function Resolve-ExclusionList {
    param(
        [string[]]$RawValues = @(),
        [string]$FilePath
    )

    $combined = New-Object System.Collections.Generic.List[string]
    foreach ($val in @($RawValues)) {
        if ($null -ne $val) { [void]$combined.Add([string]$val) }
    }

    if ($FilePath) {
        $resolvedFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($FilePath)
        if (-not (Test-Path -LiteralPath $resolvedFile)) {
            throw "INVALID_EXCLUDE_INPUT: ExcludeFile not found: $resolvedFile"
        }
        try {
            $lines = [IO.File]::ReadAllLines($resolvedFile, [Text.Encoding]::UTF8)
        } catch {
            throw "INVALID_EXCLUDE_INPUT: Failed to read ExcludeFile '$resolvedFile': $($_.Exception.Message)"
        }
        foreach ($line in $lines) {
            if ($line -match '^\s*#') { continue }
            [void]$combined.Add($line)
        }
    }

    $stripOuterQuotes = {
        param([string]$Value)
        $s = $Value.Trim()
        while ($s.Length -ge 2 -and (
            ($s.StartsWith('"') -and $s.EndsWith('"')) -or
            ($s.StartsWith("'") -and $s.EndsWith("'"))
        )) {
            $s = $s.Substring(1, $s.Length - 2).Trim()
        }
        return $s
    }

    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $result = New-Object System.Collections.Generic.List[string]

    foreach ($entry in $combined) {
        if ($null -eq $entry) { continue }
        # Reject control characters (e.g. NUL, CR, LF inside a single token)
        if ($entry -match '[\x00-\x08\x0B\x0C\x0E-\x1F]') {
            throw "INVALID_EXCLUDE_INPUT: Exclusion entry contains invalid control characters."
        }
        # Strip matching surrounding quotes around an entire entry (e.g. "OneNote, Xbox") before splitting on commas
        $normalizedEntry = & $stripOuterQuotes $entry
        foreach ($part in ($normalizedEntry -split ',')) {
            $t = & $stripOuterQuotes $part
            if (-not $t) { continue }

            # Fail safely on unbalanced quotes or catch-all wildcards
            if ($t.StartsWith('"') -or $t.EndsWith('"') -or $t.StartsWith("'") -or $t.EndsWith("'")) {
                throw "INVALID_EXCLUDE_INPUT: Unbalanced quotes in exclusion token '$part'."
            }
            if ($t -match '^[\*\?\.\s]+$') {
                throw "INVALID_EXCLUDE_INPUT: Wildcard-only exclusion token '$t' is invalid."
            }

            if ($seen.Add($t)) {
                [void]$result.Add($t)
            }
        }
    }

    return ,$result.ToArray()
}

function Test-TokenMatchesExclusion {
    param(
        [string]$Value,
        [string]$Exclusion,
        [ValidateSet('Generic','UWP','Service','App')]
        [string]$Category = 'Generic'
    )
    if (-not $Value -or -not $Exclusion) { return $false }

    $v = $Value.Trim()
    $e = $Exclusion.Trim()

    # Exact case-insensitive match always wins
    if ($v -ieq $e) { return $true }

    switch ($Category) {
        'UWP' {
            # Strip trailing package family hash (_publisherId) if present
            $base = $v -replace '_[a-z0-9]{13}$', ''
            if ($base -ieq $e) { return $true }
            # Match exact dot-delimited segment (e.g., 'OneNote' matches 'Microsoft.Office.OneNote',
            # but 'One' or 'Note' or 'Xbox' do NOT match 'Microsoft.Office.OneNote' / 'Microsoft.XboxApp')
            $segments = $base -split '\.'
            if ($segments -icontains $e) { return $true }
            return $false
        }
        'Service' {
            return ($v -ieq $e)
        }
        'App' {
            # Allow exact DisplayName or exact PSChildName match only (no substring matching)
            return ($v -ieq $e)
        }
        default {
            return ($v -ieq $e)
        }
    }
}

function Test-IsExcluded {
    param(
        [string]$Name,
        [ValidateSet('Generic','UWP','Service','App')]
        [string]$Category = 'Generic'
    )
    if (-not $Name -or -not $script:NormalizedExclusions -or $script:NormalizedExclusions.Count -eq 0) {
        return $false
    }
    foreach ($ex in $script:NormalizedExclusions) {
        if (Test-TokenMatchesExclusion -Value $Name -Exclusion $ex -Category $Category) {
            return $true
        }
    }
    return $false
}

function Get-ExcludedInventory {
    param([string[]]$Exclusions)
    $inv = [ordered]@{
        UWP      = (New-Object System.Collections.Generic.List[object])
        Services = (New-Object System.Collections.Generic.List[object])
        Apps     = (New-Object System.Collections.Generic.List[object])
    }
    if (-not $Exclusions -or $Exclusions.Count -eq 0) { return $inv }

    # 1. UWP / Appx packages
    $allAppx = @(Get-AppxPackage -ErrorAction Stop)
    foreach ($pkg in $allAppx) {
        $matched = $false
        foreach ($ex in $Exclusions) {
            if ((Test-TokenMatchesExclusion -Value $pkg.Name -Exclusion $ex -Category 'UWP') -or
                (Test-TokenMatchesExclusion -Value $pkg.PackageFamilyName -Exclusion $ex -Category 'UWP')) {
                $matched = $true; break
            }
        }
        if ($matched) {
            [void]$inv.UWP.Add([PSCustomObject]@{
                Name              = $pkg.Name
                PackageFamilyName = $pkg.PackageFamilyName
                PackageFullName   = $pkg.PackageFullName
                InstallLocation   = $pkg.InstallLocation
            })
        }
    }

    # 2. Windows services
    $allSvcs = @(Get-Service -ErrorAction Stop)
    foreach ($svc in $allSvcs) {
        $matched = $false
        foreach ($ex in $Exclusions) {
            if ((Test-TokenMatchesExclusion -Value $svc.Name -Exclusion $ex -Category 'Service') -or
                (Test-TokenMatchesExclusion -Value $svc.DisplayName -Exclusion $ex -Category 'Service')) {
                $matched = $true; break
            }
        }
        if ($matched) {
            [void]$inv.Services.Add([PSCustomObject]@{
                Name        = $svc.Name
                DisplayName = $svc.DisplayName
                StartType   = [string]$svc.StartType
                Status      = [string]$svc.Status
            })
        }
    }

    # 3. Traditional installed applications (Uninstall registry keys)
    $regRoots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($root in $regRoots) {
        $items = @(Get-ItemProperty -Path $root -ErrorAction SilentlyContinue)
        foreach ($item in $items) {
            if (-not $item.DisplayName) { continue }
            $matched = $false
            foreach ($ex in $Exclusions) {
                if ((Test-TokenMatchesExclusion -Value $item.DisplayName -Exclusion $ex -Category 'App') -or
                    (Test-TokenMatchesExclusion -Value $item.PSChildName -Exclusion $ex -Category 'App')) {
                    $matched = $true; break
                }
            }
            if ($matched) {
                [void]$inv.Apps.Add([PSCustomObject]@{
                    DisplayName  = $item.DisplayName
                    PSChildName  = $item.PSChildName
                    RegistryPath = $item.PSPath
                })
            }
        }
    }

    return $inv
}

function Test-ExcludedInventory {
    param($Baseline)
    $violations = New-Object System.Collections.Generic.List[object]

    # Re-query UWP independently
    if ($Baseline.UWP.Count -gt 0) {
        $curAppx = @(Get-AppxPackage -ErrorAction Stop)
        foreach ($b in $Baseline.UWP) {
            $found = $curAppx | Where-Object { $_.PackageFamilyName -ieq $b.PackageFamilyName -or $_.Name -ieq $b.Name }
            if (-not $found) {
                [void]$violations.Add([PSCustomObject]@{ Category = 'UWP'; Identifier = $b.Name; Reason = 'Missing'; Baseline = $b })
            }
        }
    }

    # Re-query Services independently
    if ($Baseline.Services.Count -gt 0) {
        $curSvcs = @(Get-Service -ErrorAction Stop)
        foreach ($b in $Baseline.Services) {
            $found = $curSvcs | Where-Object { $_.Name -ieq $b.Name } | Select-Object -First 1
            if (-not $found) {
                [void]$violations.Add([PSCustomObject]@{ Category = 'Service'; Identifier = $b.Name; Reason = 'Missing'; Baseline = $b })
            } elseif ($b.StartType -ne 'Disabled' -and [string]$found.StartType -eq 'Disabled') {
                [void]$violations.Add([PSCustomObject]@{ Category = 'Service'; Identifier = $b.Name; Reason = "UnexpectedlyDisabled (was $($b.StartType))"; Baseline = $b })
            }
        }
    }

    # Re-query Uninstall registry entries independently
    if ($Baseline.Apps.Count -gt 0) {
        foreach ($b in $Baseline.Apps) {
            if (-not (Test-Path -LiteralPath $b.RegistryPath)) {
                [void]$violations.Add([PSCustomObject]@{ Category = 'App'; Identifier = $b.DisplayName; Reason = 'Missing'; Baseline = $b })
            }
        }
    }

    return $violations.ToArray()
}

function Restore-ExcludedViolations {
    param([object[]]$Violations)
    foreach ($v in $Violations) {
        if ($v.Category -eq 'UWP' -and $v.Baseline.InstallLocation) {
            $manifest = Join-Path $v.Baseline.InstallLocation 'AppxManifest.xml'
            if (Test-Path -LiteralPath $manifest) {
                Write-Output "[RESTORE] Re-registering excluded UWP package: $($v.Identifier)"
                try { Add-AppxPackage -Register $manifest -DisableDevelopmentMode -ErrorAction Stop } catch {
                    Write-Output "[ERROR] Failed to restore UWP $($v.Identifier): $($_.Exception.Message)"
                }
            } else {
                Write-Output "[ERROR] Cannot restore UWP $($v.Identifier): AppxManifest.xml not found at $manifest"
            }
        } elseif ($v.Category -eq 'Service' -and $v.Reason -like 'UnexpectedlyDisabled*') {
            Write-Output "[RESTORE] Restoring excluded service StartType: $($v.Identifier) -> $($v.Baseline.StartType)"
            try {
                Set-Service -Name $v.Identifier -StartupType $v.Baseline.StartType -ErrorAction Stop
                if ($v.Baseline.Status -eq 'Running') {
                    Start-Service -Name $v.Identifier -ErrorAction Stop
                }
            } catch {
                Write-Output "[ERROR] Failed to restore service $($v.Identifier): $($_.Exception.Message)"
            }
        } else {
            Write-Output "[ERROR] No safe automatic restore mechanism for $($v.Category) '$($v.Identifier)' ($($v.Reason)). Manual reinstall or System Restore required."
        }
    }
}

# Normalize exclusions centrally BEFORE any cleanup action; fail safely on malformed input
try {
    $script:NormalizedExclusions = Resolve-ExclusionList -RawValues $Exclude -FilePath $ExcludeFile
} catch {
    Write-Output "[ERROR] $($_.Exception.Message)"
    exit 2
}

if ($script:NormalizedExclusions.Count -gt 0) {
    Write-Output ("=== EXCLUSIONS ACTIVE ({0}): {1} ===" -f $script:NormalizedExclusions.Count, ($script:NormalizedExclusions -join ', '))
}

# Capture baseline state of existing excluded items before making any changes
$script:ExcludedBaseline = $null
if ($script:NormalizedExclusions.Count -gt 0) {
    try {
        $script:ExcludedBaseline = Get-ExcludedInventory -Exclusions $script:NormalizedExclusions
        Write-Output ("=== EXCLUSION BASELINE: UWP={0} | Services={1} | Apps={2} ===" -f `
            $script:ExcludedBaseline.UWP.Count, $script:ExcludedBaseline.Services.Count, $script:ExcludedBaseline.Apps.Count)
    } catch {
        Write-Output "[ERROR] [EXCLUSION-BASELINE-FAILED] Unable to snapshot excluded items before cleanup: $($_.Exception.Message)"
        exit 3
    }
}

if ($All) {
    $Tier1PUPs = $true
    $Tier2OEM = $true
    $Tier3UWPAndTelemetry = $true
    $ThrottleDefenderAndHDD = $true
    $ClearTemp = $true
}

function Invoke-Step($Label, [scriptblock]$Action) {
    if ($DryRun) { Write-Output "[DRYRUN] $Label"; return }
    & $Action
}

function Stop-AndDisableService($Name) {
    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (Test-IsExcluded -Name $Name -Category 'Service') {
        Write-Output "[KEEP] Service $Name (excluded)"; return
    }
    if ($svc -and (Test-IsExcluded -Name $svc.DisplayName -Category 'Service')) {
        Write-Output "[KEEP] Service $Name [$($svc.DisplayName)] (excluded)"; return
    }
    if (-not $svc) { return }
    Invoke-Step "Stop & disable service: $Name" {
        try {
            Stop-Service -Name $Name -Force -ErrorAction Stop
        } catch {
            if ($_.Exception.Message -notmatch 'has not been started|cannot stop') {
                $script:CleanupErrors.Add("Stop-Service $Name : $($_.Exception.Message)")
            }
        }
        try {
            Set-Service -Name $Name -StartupType Disabled -ErrorAction Stop
            Write-Output "[SVC-OFF] $Name"
        } catch {
            $script:CleanupErrors.Add("Set-Service $Name : $($_.Exception.Message)")
            Write-Output "[ERR]  Service $Name : $($_.Exception.Message)"
        }
    }
}

function Invoke-UninstallerWithTimeout($Name, $File, $Arguments, $Sec = $TimeoutSeconds) {
    if ($File -ne 'msiexec.exe' -and -not (Test-Path $File)) { return }
    Invoke-Step "Uninstall $Name ($File $Arguments)" {
        Write-Output "[RUN]  $Name"
        $p = Start-Process -FilePath $File -ArgumentList $Arguments -PassThru -WindowStyle Hidden
        if (-not $p) {
            $script:CleanupErrors.Add("Uninstaller failed to start: $Name")
            Write-Output "[ERR]  $Name (failed to start)"
            return
        }
        if ($p.WaitForExit($Sec * 1000)) {
            Write-Output "[OK]   $Name (exit $($p.ExitCode))"
            if ($p.ExitCode -notin @(0, 3010)) {
                $script:CleanupErrors.Add("Uninstaller non-zero exit: $Name (exit $($p.ExitCode))")
            }
        } else {
            try { $p.Kill() } catch {}
            $script:CleanupErrors.Add("Uninstaller timeout: $Name (killed after ${Sec}s)")
            Write-Output "[TIMEOUT] $Name (killed after ${Sec}s)"
        }
    }
}

function Set-RegDWord($Path, $Name, $Value) {
    Invoke-Step "Set $Path\$Name = $Value" {
        if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
        Set-ItemProperty -Path $Path -Name $Name -Type DWord -Value $Value
    }
}

function Invoke-RegistryUninstalls($Pattern) {
    $regRoots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    $regRoots | ForEach-Object {
        Get-ItemProperty $_ | Where-Object { $_.DisplayName -match $Pattern } | ForEach-Object {
            if ((Test-IsExcluded -Name $_.DisplayName -Category 'App') -or
                (Test-IsExcluded -Name $_.PSChildName -Category 'App')) {
                Write-Output "[KEEP] $($_.DisplayName) (excluded)"
                return
            }
            $u = if ($_.QuietUninstallString) { $_.QuietUninstallString } else { $_.UninstallString }
            if ($u -match '(?i)msiexec.*(\{[0-9A-Fa-f-]{36}\})') {
                Invoke-UninstallerWithTimeout $_.DisplayName 'msiexec.exe' "/X$($Matches[1]) /qn /norestart" 60
            } elseif (-not $u -and $_.PSChildName -match '^\{[0-9A-Fa-f-]{36}\}$') {
                Invoke-UninstallerWithTimeout $_.DisplayName 'msiexec.exe' "/X$($_.PSChildName) /qn /norestart" 60
            } elseif ($u -match '^(?:"([^"]+)"|(\S+\.exe))\s*(.*)$') {
                $exe = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
                $arg = $Matches[3]
                if ($arg -notmatch '/S|/s|/SILENT|/VERYSILENT|/silent|-uninstall|/quiet|/qn') { $arg = "$arg /S".Trim() }
                Invoke-UninstallerWithTimeout $_.DisplayName $exe $arg 90
            }
        }
    }
}

function Remove-UwpList($Names) {
    $count = 0
    foreach ($app in $Names) {
        if (Test-IsExcluded -Name $app -Category 'UWP') { Write-Output "[KEEP] UWP $app (excluded)"; continue }
        $pkg = Get-AppxPackage -Name $app -ErrorAction SilentlyContinue
        if ($pkg) {
            if (Test-IsExcluded -Name $pkg.PackageFamilyName -Category 'UWP') {
                Write-Output "[KEEP] UWP $($pkg.Name) [$($pkg.PackageFamilyName)] (excluded)"; continue
            }
            Invoke-Step "Remove UWP: $app" { $pkg | Remove-AppxPackage }
            $count++
        }
    }
    return $count
}

# ==============================================================================
# TIER 1: Common PUPs, Scareware, Leftover Updaters & EOL Apps
# ==============================================================================
if ($Tier1PUPs) {
    Write-Output "=== TIER 1: PUPs, Scareware & EOL Cleanup ==="
    @('RestoroActiveProtection','CCleaner7','AvastBrowserUpdate') | ForEach-Object { Stop-AndDisableService $_ }

    Invoke-Step "Kill PUP processes & remove Avast/Piriform/Pokki/Flash tasks" {
        Get-Process -Name 'RestoroProtection','RestoroApp','CCleaner_service','CCleaner','CCleanerBugReport','AvastBrowserUpdate' -ErrorAction SilentlyContinue | ForEach-Object {
            if (Test-IsExcluded -Name $_.Name -Category 'App') { Write-Output "[KEEP] Process $($_.Name) (excluded)" }
            else { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
        }
        Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
            $_.TaskPath -like '\Piriform*' -or $_.TaskPath -like '\AVAST*' -or
            $_.TaskName -match 'AvastUpdate|SweetLabs|Adobe Flash Player'
        } | ForEach-Object {
            if (Test-IsExcluded -Name $_.TaskName -Category 'App') { Write-Output "[KEEP] Task $($_.TaskName) (excluded)" }
            else { Unregister-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -Confirm:$false -ErrorAction SilentlyContinue }
        }
        if (-not (Test-IsExcluded -Name 'Restoro' -Category 'App')) {
            Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'Restoro' -ErrorAction SilentlyContinue
        }
        if (-not (Test-IsExcluded -Name 'Skype for Desktop' -Category 'App')) {
            Remove-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'Skype for Desktop' -ErrorAction SilentlyContinue
        }
    }

    Invoke-RegistryUninstalls '^(Restoro|CCleaner|Avast Update Helper|McAfee WebAdvisor|Host App Service|Adobe Flash Player|Adobe AIR|Skype |Amazon 1Button App)'
    [void](Remove-UwpList @('McAfeeInc.06.McAfeeSecurityAdvisorforLenovo','Amazon.com.Amazon','king.com.CandyCrushSaga','Microsoft.SkypeApp'))
}

# ==============================================================================
# TIER 2: Lenovo & Legacy OEM Bloat
# ==============================================================================
if ($Tier2OEM) {
    Write-Output "`n=== TIER 2: OEM Bloat Cleanup ==="
    @('LenovoVantageService','ImControllerService','CCSDK','LenovoWiFiHotspotSvr','PhoneCompanionPusher','RichVideo64') |
        ForEach-Object { Stop-AndDisableService $_ }

    Invoke-Step "Remove Lenovo scheduled tasks & OEM Run keys" {
        Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskPath -like '\Lenovo*' -or $_.TaskName -eq 'PDVDServ Task' } | ForEach-Object {
            if (Test-IsExcluded -Name $_.TaskName -Category 'App') { Write-Output "[KEEP] Task $($_.TaskName) (excluded)" }
            else { Unregister-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -Confirm:$false -ErrorAction SilentlyContinue }
        }
        if (-not (Test-IsExcluded -Name 'PhoneCompanion' -Category 'App')) {
            Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'PhoneCompanion' -ErrorAction SilentlyContinue
        }
    }

    Invoke-RegistryUninstalls '^(Lenovo Vantage Service|Lenovo Solution Center|Lenovo PhoneCompanion|Lenovo Mobile Phone Wireless Import|Lenovo FusionEngine|Metric Collection SDK|CCSDK|UESDK|SHAREit|Dependency Package Update|User Manuals|Instrukcje u\u017Cytkownika)'

    [void](Remove-UwpList @('E046963F.LenovoCompanion','E0469640.DeviceCollaboration','Weather.TheWeatherChannelforLenovo',
      'CyberLinkCorp.id.PowerDVDforLenovoIdea','AD2F1837.HPPrinterControl','Evernote.Evernote','DailymotionSA.Dailymotion',
      'Facebook.InstagramBeta','FilmOnLiveTVFree.FilmOnLiveTVFree',
      'TripAdvisorLLC.TripAdvisorHotelsFlightsRestaurants','ZinioLLC.Zinio'))
}

# ==============================================================================
# TIER 3: Microsoft UWP Bloat, Background Apps, Feeds, Edge & Telemetry
# ==============================================================================
if ($Tier3UWPAndTelemetry) {
    Write-Output "`n=== TIER 3: Microsoft Bloat, Background Apps & Telemetry ==="
    Invoke-Step "Stop PhoneExperienceHost, CompatTelRunner, Cortana" {
        Get-Process -Name 'PhoneExperienceHost','CompatTelRunner','Cortana' -ErrorAction SilentlyContinue | ForEach-Object {
            if (Test-IsExcluded -Name $_.Name -Category 'App') { Write-Output "[KEEP] Process $($_.Name) (excluded)" }
            else { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
        }
    }

    # Taskbar Feeds, Game Bar, Edge Boost, Start Bing Search, ContentDeliveryManager (silent app installs only)
    # NOTE: Do NOT set BackgroundAccessApplications\GlobalUserDisabled = 1 - it breaks Windows 10 Spotlight lock screen backgrounds.
    Set-RegDWord 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Feeds' 'ShellFeedsTaskbarViewMode' 2
    Set-RegDWord 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds' 'EnableFeeds' 0
    Set-RegDWord 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0
    Set-RegDWord 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0
    Set-RegDWord 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'StartupBoostEnabled' 0
    Set-RegDWord 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'BackgroundModeEnabled' 0
    Set-RegDWord 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled' 0
    Set-RegDWord 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1
    @('SilentInstalledAppsEnabled','SoftLandingEnabled','SystemPaneSuggestionsEnabled',
      'SubscribedContent-338388Enabled','SubscribedContent-338389Enabled') | ForEach-Object {
        Set-RegDWord 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' $_ 0
    }

    # Remove Edge AutoLaunch from HKCU Run
    Invoke-Step "Remove MicrosoftEdgeAutoLaunch from HKCU Run" {
        $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
        (Get-ItemProperty $runKey).PSObject.Properties | Where-Object { $_.Name -like 'MicrosoftEdgeAutoLaunch*' } | ForEach-Object {
            Remove-ItemProperty -Path $runKey -Name $_.Name
        }
    }

    # Disable unused Microsoft services
    @('MapsBroker','PhoneSvc','lfsvc','WerSvc','RetailDemo','Fax',
      'XblAuthManager','XblGameSave','XboxGipSvc','XboxNetApiSvc') | ForEach-Object { Stop-AndDisableService $_ }

    # Disable Compatibility Telemetry, CEIP, Feedback, Maps, WER tasks
    Invoke-Step "Disable MS Telemetry / Feedback / Maps / WER scheduled tasks" {
        @('\Microsoft\Windows\Application Experience\',
          '\Microsoft\Windows\Customer Experience Improvement Program\',
          '\Microsoft\Windows\Feedback\Siuf\',
          '\Microsoft\Windows\Maps\',
          '\Microsoft\Windows\Windows Error Reporting\',
          '\Microsoft\Windows\CloudExperienceHost\') | ForEach-Object {
            Get-ScheduledTask -TaskPath $_ | Disable-ScheduledTask | Out-Null
        }
    }

    # Remove unused Microsoft UWP bloat (keeps Store, Calculator, Photos, Paint, Snipping Tool, Camera, Sticky Notes, Codecs, Lang Packs)
    $msBloat = @(
        'Microsoft.YourPhone','Microsoft.549981C3F5F10','Microsoft.6365217CE6EB4',
        'Microsoft.BingFinance','Microsoft.BingFoodAndDrink','Microsoft.BingHealthAndFitness',
        'Microsoft.BingNews','Microsoft.BingSearch','Microsoft.BingSports',
        'Microsoft.BingTranslator','Microsoft.BingTravel','Microsoft.BingWeather',
        'Microsoft.MicrosoftSolitaireCollection','Microsoft.3DBuilder','Microsoft.Microsoft3DViewer',
        'Microsoft.MixedReality.Portal','Microsoft.Print3D','Microsoft.GetHelp','Microsoft.Getstarted',
        'Microsoft.People','Microsoft.Wallet','Microsoft.WindowsFeedbackHub','Microsoft.WindowsMaps',
        'Microsoft.WindowsReadingList','Microsoft.Office.Sway','Microsoft.Windows.DevHome',
        'Microsoft.XboxApp','Microsoft.XboxGameOverlay','Microsoft.XboxGamingOverlay',
        'Microsoft.XboxSpeechToTextOverlay','Microsoft.Xbox.TCUI','Microsoft.XboxIdentityProvider',
        'Microsoft.MicrosoftOfficeHub','Microsoft.ConnectivityStore','Microsoft.Appconnector',
        'Microsoft.Reader','Microsoft.OfficePushNotificationUtility',
        'Microsoft.OutlookForWindows','Microsoft.Office.OneNote'
    )
    $removed = Remove-UwpList $msBloat
    Write-Output "Removed MS UWP bloat packages: $removed"
}

# ==============================================================================
# DEFENDER THROTTLING & TELEMETRY (HDD-aware; SysMain opt-in on SSDs)
# ==============================================================================
if ($ThrottleDefenderAndHDD) {
    Write-Output "`n=== DEFENDER THROTTLING & TELEMETRY ==="
    Invoke-Step "Throttle Defender background scans (15% CPU, idle-only, no catch-up scans)" {
        $before = Get-MpPreference
        Set-MpPreference -ScanAvgCPULoadFactor 15 -ScanOnlyIfIdleEnabled $true -DisableCatchupQuickScan $true -DisableCatchupFullScan $true
        $after = Get-MpPreference
        Write-Output ("Defender ScanAvgCPULoadFactor: {0} -> {1} | ScanOnlyIfIdle: {2} -> {3}" -f `
            $before.ScanAvgCPULoadFactor, $after.ScanAvgCPULoadFactor, `
            $before.ScanOnlyIfIdleEnabled, $after.ScanOnlyIfIdleEnabled)
        if ($after.ScanAvgCPULoadFactor -ne 15 -or -not $after.ScanOnlyIfIdleEnabled) {
            Write-Output "[WARN] One or more Defender preferences did not apply (may be managed by Group Policy or Tamper Protection)."
        }
    }
    Stop-AndDisableService 'DiagTrack'
    Set-RegDWord 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 0

    # SysMain is workload/hardware-dependent: only auto-disable when a rotational HDD is detected
    $hasHdd = [bool](Get-PhysicalDisk | Where-Object { $_.MediaType -eq 'HDD' })
    if ($hasHdd) {
        Stop-AndDisableService 'SysMain'
    } else {
        Write-Output "[KEEP] SysMain preserved (SSD detected; pass -DisableSysMain to override)"
    }
}

if ($DisableSysMain) {
    Write-Output "`n=== DISABLING SYSMAIN (WORKLOAD-DEPENDENT OPT-IN) ==="
    Stop-AndDisableService 'SysMain'
}

if ($RestoreDefenderDefaults) {
    Write-Output "`n=== RESTORING DEFENDER SCAN DEFAULTS ==="
    Invoke-Step "Restore Defender scan defaults (50% CPU, idle-only OFF, catch-up scans ON)" {
        Set-MpPreference -ScanAvgCPULoadFactor 50 -ScanOnlyIfIdleEnabled $false -DisableCatchupQuickScan $false -DisableCatchupFullScan $false
        $after = Get-MpPreference
        Write-Output ("Defender restored: ScanAvgCPULoadFactor={0} | ScanOnlyIfIdle={1}" -f $after.ScanAvgCPULoadFactor, $after.ScanOnlyIfIdleEnabled)
    }
}

if ($DisableOneDriveStartup) {
    Write-Output "`n=== DISABLING ONEDRIVE AUTO-START (FILES PRESERVED) ==="
    Invoke-Step "Stop OneDrive & disable Run key + scheduled tasks" {
        if ((Test-IsExcluded -Name 'OneDrive' -Category 'App') -or (Test-IsExcluded -Name 'Microsoft.OneDrive' -Category 'App')) {
            Write-Output "[KEEP] OneDrive (excluded)"
            return
        }
        Get-Process -Name 'OneDrive','OneDrive.Sync.Service' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'OneDrive' -ErrorAction SilentlyContinue
        Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'OneDrive*' } | Disable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null
    }
}

if ($DisableWSearch) {
    Write-Output "`n=== DISABLING WINDOWS SEARCH INDEXER (WSearch) ==="
    Stop-AndDisableService 'WSearch'
}

if ($OptimizeVisualFX) {
    Write-Output "`n=== OPTIMIZING VISUAL EFFECTS (KEEPING SMOOTH FONTS) ==="
    Set-RegDWord 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 3
    Set-RegDWord 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' 0
    Set-RegDWord 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations' 0
    Set-RegDWord 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ListviewAlphaSelect' 0
    Set-RegDWord 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ListviewShadow' 0
    Invoke-Step "Keep FontSmoothing=2 & DragFullWindows=1" {
        Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name 'FontSmoothing' -Value '2'
        Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name 'DragFullWindows' -Value '1'
    }
}

if ($CleanUpdateCache) {
    Write-Output "`n=== CLEARING WINDOWS UPDATE DOWNLOAD CACHE ==="
    Invoke-Step "Stop wuauserv/BITS, clear SoftwareDistribution\Download, restart wuauserv/BITS" {
        $bitsWasRunning = (Get-Service -Name BITS -ErrorAction SilentlyContinue).Status -eq 'Running'
        Stop-Service -Name wuauserv,BITS -Force -ErrorAction SilentlyContinue
        Get-ChildItem -LiteralPath 'C:\Windows\SoftwareDistribution\Download' -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        Start-Service -Name wuauserv -ErrorAction SilentlyContinue
        if ($bitsWasRunning) { Start-Service -Name BITS -ErrorAction SilentlyContinue }
    }
}

if ($ClearTemp) {
    Write-Output "`n=== CLEARING STALE %TEMP% FILES ==="
    Invoke-Step "Remove stale files in $env:TEMP" {
        Get-ChildItem -Path $env:TEMP -Force | Remove-Item -Recurse -Force
    }
}

# ==============================================================================
# POST-CLEANUP INDEPENDENT EXCLUSION VERIFICATION GATE
# ==============================================================================
if ($script:NormalizedExclusions.Count -gt 0 -and -not $DryRun) {
    Write-Output "`n=== VERIFYING EXCLUSIONS ==="
    try {
        $violations = @(Test-ExcludedInventory -Baseline $script:ExcludedBaseline)
    } catch {
        Write-Output "[ERROR] [EXCLUSION-VERIFY-FAILED] Independent exclusion verification failed: $($_.Exception.Message)"
        exit 3
    }

    if ($violations.Count -gt 0) {
        Write-Output "[ERROR] [EXCLUSION-VIOLATION] $($violations.Count) excluded item(s) missing or altered after cleanup:"
        foreach ($v in $violations) {
            Write-Output ("  - [{0}] {1} ({2})" -f $v.Category, $v.Identifier, $v.Reason)
        }
        Restore-ExcludedViolations -Violations $violations
        try {
            $remaining = @(Test-ExcludedInventory -Baseline $script:ExcludedBaseline)
        } catch {
            Write-Output "[ERROR] [EXCLUSION-VERIFY-FAILED] Post-restore re-verification failed: $($_.Exception.Message)"
            exit 3
        }
        if ($remaining.Count -gt 0) {
            Write-Output "[ERROR] [EXCLUSION-VIOLATION-UNRESOLVED] $($remaining.Count) exclusion violation(s) remain unresolved:"
            foreach ($r in $remaining) {
                Write-Output ("  - [{0}] {1} ({2})" -f $r.Category, $r.Identifier, $r.Reason)
            }
            exit 1
        }
        Write-Output "[OK] All excluded items were restored and re-verified."
    } else {
        Write-Output "[OK] All previously existing excluded items verified intact."
    }
}

if ($script:CleanupErrors.Count -gt 0 -and -not $DryRun) {
    Write-Output "`n=== CLEANUP_COMPLETED_WITH_ERRORS ($($script:CleanupErrors.Count)) ==="
    foreach ($e in $script:CleanupErrors) { Write-Output "  - $e" }
    exit 1
}

Write-Output "`n=== CLEANUP_DONE (Reboot recommended) ==="
