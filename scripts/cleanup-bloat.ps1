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
    [switch]$DryRun,
    [int]$TimeoutSeconds = 90
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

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
    if (Test-IsExcluded $Name) { Write-Output "[KEEP] Service $Name (excluded)"; return }
    $svc = Get-Service -Name $Name
    if (-not $svc) { return }
    Invoke-Step "Stop & disable service: $Name" {
        Stop-Service -Name $Name -Force
        Set-Service -Name $Name -StartupType Disabled
        Write-Output "[SVC-OFF] $Name"
    }
}

function Invoke-UninstallerWithTimeout($Name, $File, $Arguments, $Sec = $TimeoutSeconds) {
    if ($File -ne 'msiexec.exe' -and -not (Test-Path $File)) { return }
    Invoke-Step "Uninstall $Name ($File $Arguments)" {
        Write-Output "[RUN]  $Name"
        $p = Start-Process -FilePath $File -ArgumentList $Arguments -PassThru -WindowStyle Hidden
        if (-not $p) { Write-Output "[ERR]  $Name (failed to start)"; return }
        if ($p.WaitForExit($Sec * 1000)) { Write-Output "[OK]   $Name (exit $($p.ExitCode))" }
        else { try { $p.Kill() } catch {}; Write-Output "[TIMEOUT] $Name (killed after ${Sec}s)" }
    }
}

function Set-RegDWord($Path, $Name, $Value) {
    Invoke-Step "Set $Path\$Name = $Value" {
        if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
        Set-ItemProperty -Path $Path -Name $Name -Type DWord -Value $Value
    }
}

function Test-IsExcluded($Name) {
    foreach ($ex in $Exclude) {
        if ($ex -and $Name -like "*$ex*") { return $true }
    }
    return $false
}

function Invoke-RegistryUninstalls($Pattern) {
    $regRoots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    $regRoots | ForEach-Object {
        Get-ItemProperty $_ | Where-Object { $_.DisplayName -match $Pattern } | ForEach-Object {
            if (Test-IsExcluded $_.DisplayName) {
                Write-Output "[KEEP] $($_.DisplayName) (excluded)"
                return
            }
            $u = if ($_.QuietUninstallString) { $_.QuietUninstallString } else { $_.UninstallString }
            if ($u -match '(?i)msiexec.*(\{[0-9A-Fa-f-]{36}\})') {
                Invoke-UninstallerWithTimeout $_.DisplayName 'msiexec.exe' "/X$($Matches[1]) /qn /norestart" 60
            } elseif (-not $u -and $_.PSChildName -match '^\{[0-9A-Fa-f-]{36}\}$') {
                Invoke-UninstallerWithTimeout $_.DisplayName 'msiexec.exe' "/X$($_.PSChildName) /qn /norestart" 60
            } elseif ($u -match '^"([^"]+)"\s*(.*)$') {
                $exe = $Matches[1]; $arg = $Matches[2]
                if ($arg -notmatch '/S|/s|/SILENT|/VERYSILENT|/silent|-uninstall|/quiet|/qn') { $arg = "$arg /S".Trim() }
                Invoke-UninstallerWithTimeout $_.DisplayName $exe $arg 90
            } elseif ($u -match '^(\S+\.exe)\s*(.*)$') {
                $exe = $Matches[1]; $arg = $Matches[2]
                if ($arg -notmatch '/S|/s|/SILENT|/VERYSILENT|/silent|-uninstall|/quiet|/qn') { $arg = "$arg /S".Trim() }
                Invoke-UninstallerWithTimeout $_.DisplayName $exe $arg 90
            }
        }
    }
}

function Remove-UwpList($Names) {
    $count = 0
    foreach ($app in $Names) {
        if (Test-IsExcluded $app) { Write-Output "[KEEP] UWP $app (excluded)"; continue }
        $pkg = Get-AppxPackage -Name $app
        if ($pkg) {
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
        Get-Process -Name 'RestoroProtection','RestoroApp','CCleaner_service','CCleaner','CCleanerBugReport','AvastBrowserUpdate' | Stop-Process -Force
        Get-ScheduledTask | Where-Object {
            $_.TaskPath -like '\Piriform*' -or $_.TaskPath -like '\AVAST*' -or
            $_.TaskName -match 'AvastUpdate|SweetLabs|Adobe Flash Player'
        } | Unregister-ScheduledTask -Confirm:$false
        Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'Restoro'
        Remove-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'Skype for Desktop'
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
        Get-ScheduledTask | Where-Object { $_.TaskPath -like '\Lenovo*' -or $_.TaskName -eq 'PDVDServ Task' } |
            Unregister-ScheduledTask -Confirm:$false
        Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'PhoneCompanion'
    }

    Invoke-RegistryUninstalls '^(Lenovo Vantage Service|Lenovo Solution Center|Lenovo PhoneCompanion|Lenovo Mobile Phone Wireless Import|Lenovo FusionEngine|Metric Collection SDK|CCSDK|UESDK|SHAREit|Dependency Package Update|User Manuals|Instrukcje użytkownika)'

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
        Get-Process -Name 'PhoneExperienceHost','CompatTelRunner','Cortana' | Stop-Process -Force
    }

    # Taskbar Feeds, Game Bar, Edge Boost, Start Bing Search, ContentDeliveryManager (silent app installs only)
    # NOTE: Do NOT set BackgroundAccessApplications\GlobalUserDisabled = 1 — it breaks Windows 10 Spotlight lock screen backgrounds.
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
        Get-Process -Name 'OneDrive','OneDrive.Sync.Service' | Stop-Process -Force
        Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'OneDrive'
        Get-ScheduledTask | Where-Object { $_.TaskName -like 'OneDrive*' } | Disable-ScheduledTask | Out-Null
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
    Invoke-Step "Stop wuauserv/BITS, clear SoftwareDistribution\Download, restart wuauserv" {
        Stop-Service -Name wuauserv,BITS -Force
        Get-ChildItem -Path 'C:\Windows\SoftwareDistribution\Download' -Force | Remove-Item -Recurse -Force
        Start-Service -Name wuauserv
    }
}

if ($ClearTemp) {
    Write-Output "`n=== CLEARING STALE %TEMP% FILES ==="
    Invoke-Step "Remove stale files in $env:TEMP" {
        Get-ChildItem -Path $env:TEMP -Force | Remove-Item -Recurse -Force
    }
}

Write-Output "`n=== CLEANUP_DONE (Reboot recommended) ==="
