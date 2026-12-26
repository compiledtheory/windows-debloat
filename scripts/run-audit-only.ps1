#Requires -Version 5.1
<#
.SYNOPSIS
    Strict, read-only-by-construction Audit-Only orchestrator for Windows 10/11 PCs.
.DESCRIPTION
    Requires explicit -AuditOnly (never inferred from missing approval).
    Sets WINSPECT_AUDIT_ONLY=1 so no remediation/backup script can execute.
    Reuses existing read-only diagnostic scripts, writes a separate audit-only
    manifest (zero cleanup/backup steps), and generates a collision-safe standalone
    HTML report in Documents\winspect-reports\.
.EXAMPLE
    .\run-audit-only.ps1 -AuditOnly
.EXAMPLE
    .\run-audit-only.ps1 -AuditOnly -IncludeDiskSpace -IncludeDrivers -IncludeDiskDiag -CpuSampleSeconds 30 -DaysBack 30
#>
[CmdletBinding()]
param(
    [switch]$AuditOnly,
    [switch]$IncludeDiskSpace,
    [switch]$IncludeDrivers,
    [switch]$IncludeDiskDiag,
    [switch]$IncludeNetworkExposure,
    [switch]$IncludeSecurityConfig,
    [switch]$IncludePersistence,
    [switch]$IncludeAppHygiene,
    [switch]$IncludeSecurityEvents,
    [ValidateRange(5, 300)]
    [int]$CpuSampleSeconds = 60,
    [ValidateRange(1, 90)]
    [int]$DaysBack = 30,
    [string]$RunsDir,
    [string]$OutPath
)

if (-not $RunsDir) {
    $RunsDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'runs'
}

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'

# 1. Explicit mode enforcement (never inferred from missing approval)
if (-not $AuditOnly) {
    Write-Output '[ERROR] [MODE-REQUIRED] Specify -AuditOnly explicitly. Audit-only mode is never inferred from missing approval.'
    exit 2
}

# 2. Central execution guard: blocks all mutating/backup scripts in this process tree
$prevAuditEnv = $env:WINSPECT_AUDIT_ONLY
$env:WINSPECT_AUDIT_ONLY = '1'
$script:AuditOnlyActive = $true

function Resolve-FsPath([string]$Path) {
    if (-not $Path) { return $Path }
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

. (Join-Path (Join-Path $PSScriptRoot 'lib') 'common.ps1')

Write-Output '========================================================================'
Write-Output 'MODE: AUDIT-ONLY (READ-ONLY BY CONSTRUCTION - NO SYSTEM CHANGES ALLOWED)'
Write-Output 'No restore points, backups, service/registry edits, uninstalls,'
Write-Output 'cache deletions, driver installs, repairs, or reboots will be performed.'
Write-Output '========================================================================'

try {
    $runId = "audit_$(Get-Date -Format 'yyyyMMdd_HHmmss')"
    $safeTarget = ($env:COMPUTERNAME -replace '[^a-zA-Z0-9._-]', '_')
    if (-not (Test-Path -LiteralPath $RunsDir)) {
        New-Item -Path $RunsDir -ItemType Directory -Force | Out-Null
    }
    $manifestPath = Join-Path $RunsDir "${safeTarget}_${runId}.json"

    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
    $cs = Get-CimInstance -ClassName Win32_ComputerSystemProduct -ErrorAction SilentlyContinue
    $cpuObj = Get-CimInstance -ClassName Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
    $diskC = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='C:'" -ErrorAction SilentlyContinue
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

    $osCaption = if ($os) { "$($os.Caption) ($($os.Version))" } else { 'Unknown Windows' }
    $cpuName = if ($cpuObj) { $cpuObj.Name } else { 'Unknown CPU' }
    $totalRamGb = if ($os) { [math]::Round($os.TotalVisibleMemorySize / 1MB, 2) } else { $null }
    $freeRamMb = if ($os) { [math]::Round($os.FreePhysicalMemory / 1024, 0) } else { $null }
    $cFreeGb = if ($diskC) { [math]::Round($diskC.FreeSpace / 1GB, 2) } else { $null }
    $cTotalGb = if ($diskC) { [math]::Round($diskC.Size / 1GB, 2) } else { $null }
    $cFreePct = if ($diskC -and $diskC.Size -gt 0) { [math]::Round(($diskC.FreeSpace / $diskC.Size) * 100, 1) } else { $null }

    # Separate audit-only manifest: zero cleanup/backup/remediation steps
    $steps = [ordered]@{
        audit_system           = 'pending'
        audit_extended         = 'pending'
        audit_health_metrics   = 'pending'
        audit_network_diag     = 'pending'
        audit_storage          = 'pending'
        audit_disk_space     = if ($IncludeDiskSpace) { 'pending' } else { 'skipped' }
        audit_drivers          = if ($IncludeDrivers)         { 'pending' } else { 'skipped' }
        diagnose_disk          = if ($IncludeDiskDiag)        { 'pending' } else { 'skipped' }
        audit_network_exposure = if ($IncludeNetworkExposure) { 'pending' } else { 'skipped' }
        audit_security_config  = if ($IncludeSecurityConfig)  { 'pending' } else { 'skipped' }
        audit_persistence      = if ($IncludePersistence)     { 'pending' } else { 'skipped' }
        audit_app_hygiene      = if ($IncludeAppHygiene)      { 'pending' } else { 'skipped' }
        audit_security_events  = if ($IncludeSecurityEvents)  { 'pending' } else { 'skipped' }
    }
    $stepDetails = [ordered]@{}
    $failedChecks = New-Object System.Collections.Generic.List[object]

    function Set-CheckFailed([string]$StepName, [string]$Started, [string]$ErrMsg) {
        $steps[$StepName] = 'failed'
        $stepDetails[$StepName] = [PSCustomObject]@{ status = 'failed'; started_at = $Started; finished_at = (Get-Date).ToString('o'); error = $ErrMsg }
        [void]$failedChecks.Add([PSCustomObject]@{ check = $StepName; error = $ErrMsg })
        Write-Output "[CHECK-FAIL] $StepName : $ErrMsg"
    }

    function Invoke-ReadOnlyCheck([string]$StepName, [string]$ScriptFile, [hashtable]$ArgsMap = @{}) {
        $fullPath = Join-Path $PSScriptRoot $ScriptFile
        $started = (Get-Date).ToString('o')
        if (-not (Test-Path -LiteralPath $fullPath)) {
            Set-CheckFailed -StepName $StepName -Started $started -ErrMsg "Script not found: $fullPath"
            return $null
        }
        try {
            Write-Output "[CHECK-RUN]  $StepName ($ScriptFile)"
            $global:LASTEXITCODE = 0
            $out = & $fullPath @ArgsMap 2>&1
            $exitCode = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
            if ($exitCode -ne 0) {
                $tail = (($out | Select-Object -Last 3) -join ' | ').Trim()
                $errMsg = "Exited with code $exitCode" + $(if ($tail) { ": $tail" } else { '' })
                Set-CheckFailed -StepName $StepName -Started $started -ErrMsg $errMsg
                return ($out | Out-String)
            }
            $steps[$StepName] = 'done'
            $stepDetails[$StepName] = [PSCustomObject]@{ status = 'done'; started_at = $started; finished_at = (Get-Date).ToString('o'); error = $null }
            Write-Output "[CHECK-OK]   $StepName"
            return ($out | Out-String)
        } catch {
            Set-CheckFailed -StepName $StepName -Started $started -ErrMsg $_.Exception.Message
            return $null
        }
    }

    function Invoke-JsonAuditCheck([string]$StepName, [string]$ScriptFile, [string]$TempPrefix, [hashtable]$ExtraArgs = @{}) {
        $tmpJson = Join-Path ([IO.Path]::GetTempPath()) "${TempPrefix}_${runId}.json"
        $argsMap = @{}
        foreach ($k in $ExtraArgs.Keys) { $argsMap[$k] = $ExtraArgs[$k] }
        $argsMap['JsonOut'] = $tmpJson
        try {
            $null = Invoke-ReadOnlyCheck -StepName $StepName -ScriptFile $ScriptFile -ArgsMap $argsMap
            if (Test-Path -LiteralPath $tmpJson) {
                $raw = [IO.File]::ReadAllText($tmpJson, [Text.Encoding]::UTF8)
                if ($raw -and $raw.Trim().Length -gt 0) {
                    return ($raw | ConvertFrom-Json)
                }
            }
            return $null
        } finally {
            if (Test-Path -LiteralPath $tmpJson) {
                Remove-Item -LiteralPath $tmpJson -Force -ErrorAction SilentlyContinue
            }
        }
    }

    $null = Invoke-ReadOnlyCheck -StepName 'audit_system' -ScriptFile 'audit-system.ps1'
    $null = Invoke-ReadOnlyCheck -StepName 'audit_extended' -ScriptFile 'audit-extended.ps1'
    $hmObj      = Invoke-JsonAuditCheck -StepName 'audit_health_metrics' -ScriptFile 'audit-health-metrics.ps1' -TempPrefix 'winspect_hm' -ExtraArgs @{ CpuSampleSeconds = $CpuSampleSeconds; DaysBack = $DaysBack }
    $netDiagObj = Invoke-JsonAuditCheck -StepName 'audit_network_diag'   -ScriptFile 'audit-network-diag.ps1'   -TempPrefix 'winspect_netdiag'
    $storageObj = Invoke-JsonAuditCheck -StepName 'audit_storage'        -ScriptFile 'audit-storage.ps1'        -TempPrefix 'winspect_storage' -ExtraArgs @{ DaysBack = $DaysBack }

    if ($IncludeDiskSpace) { $null = Invoke-ReadOnlyCheck -StepName 'audit_disk_space' -ScriptFile 'audit-disk-space.ps1' }
    if ($IncludeDrivers)   { $null = Invoke-ReadOnlyCheck -StepName 'audit_drivers' -ScriptFile 'audit-drivers.ps1' }
    if ($IncludeDiskDiag)  { $null = Invoke-ReadOnlyCheck -StepName 'diagnose_disk' -ScriptFile 'diagnose-disk.ps1' }

    $netExpObj  = if ($IncludeNetworkExposure) { Invoke-JsonAuditCheck -StepName 'audit_network_exposure' -ScriptFile 'audit-network-exposure.ps1' -TempPrefix 'winspect_netexp' } else { $null }
    $secCfgObj  = if ($IncludeSecurityConfig)  { Invoke-JsonAuditCheck -StepName 'audit_security_config'  -ScriptFile 'audit-security-config.ps1'  -TempPrefix 'winspect_seccfg' } else { $null }
    $persistObj = if ($IncludePersistence)     { Invoke-JsonAuditCheck -StepName 'audit_persistence'      -ScriptFile 'audit-persistence.ps1'      -TempPrefix 'winspect_persist' } else { $null }
    $appHygObj  = if ($IncludeAppHygiene)      { Invoke-JsonAuditCheck -StepName 'audit_app_hygiene'      -ScriptFile 'audit-app-hygiene.ps1'      -TempPrefix 'winspect_apphyg' } else { $null }
    $secEvtObj  = if ($IncludeSecurityEvents)  { Invoke-JsonAuditCheck -StepName 'audit_security_events'  -ScriptFile 'audit-security-events.ps1'  -TempPrefix 'winspect_secevt' -ExtraArgs @{ DaysBack = $DaysBack } } else { $null }

    # Structured findings + transparent score deductions + audit coverage
    $findings = New-Object System.Collections.Generic.List[object]
    $bottlenecks = New-Object System.Collections.Generic.List[string]
    $warnings = New-Object System.Collections.Generic.List[string]
    $scoreDeductions = New-Object System.Collections.Generic.List[object]
    $unavailableMetrics = New-Object System.Collections.Generic.List[string]

    function Add-Finding([string]$Category, [string]$Severity, [string]$Title, [string]$Evidence, [string]$Recommendation, [string]$Temporal = 'current') {
        [void]$findings.Add([PSCustomObject]@{
            category       = $Category
            severity       = $Severity
            title          = $Title
            evidence       = $Evidence
            recommendation = $Recommendation
            temporal       = $Temporal
        })
    }

    function Add-Deduction([string]$Category, [int]$Points, [string]$Severity, [string]$Reason, [string]$Temporal = 'current') {
        [void]$scoreDeductions.Add([PSCustomObject]@{
            category = $Category
            points   = -$Points
            severity = $Severity
            reason   = $Reason
            temporal = $Temporal
        })
    }

    $score = 100

    # Storage & physical disk findings
    $physDisks = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
    $hasHdd = [bool]($physDisks | Where-Object { $_.MediaType -eq 'HDD' })
    foreach ($pd in $physDisks) {
        if ($pd.HealthStatus -and $pd.HealthStatus -ne 'Healthy') {
            $score -= 15
            Add-Deduction 'Storage' 15 'high' "Physical disk unhealthy: $($pd.FriendlyName)" 'current'
            Add-Finding 'Storage' 'high' "Physical disk unhealthy: $($pd.FriendlyName)" "HealthStatus=$($pd.HealthStatus), OperationalStatus=$($pd.OperationalStatus)" 'Back up important data immediately and inspect SMART health.' 'current'
            [void]$warnings.Add("Physical disk $($pd.FriendlyName) reports HealthStatus=$($pd.HealthStatus).")
        }
    }
    if ($null -ne $cFreePct -and $cFreePct -lt 15) {
        $score -= 12
        Add-Deduction 'Storage' 12 'medium' "C: free space below 15% ($cFreePct%)" 'current'
        Add-Finding 'Storage' 'medium' 'Low C: free-space headroom' "C: has $cFreeGb GB free of $cTotalGb GB ($cFreePct%)" 'Review stale temp files, caches, or unused large apps/games before considering cleanup.' 'current'
        [void]$bottlenecks.Add("C: free space is $cFreePct% (below recommended 15-20% headroom).")
    } elseif ($null -ne $cFreePct -and $cFreePct -lt 20) {
        $score -= 5
        Add-Deduction 'Storage' 5 'low' "C: free space below 20% ($cFreePct%)" 'current'
        Add-Finding 'Storage' 'low' 'Moderate C: free-space headroom' "C: has $cFreeGb GB free of $cTotalGb GB ($cFreePct%)" 'Keep at least 15-20% free for Windows updates and SSD wear-leveling.' 'current'
    }
    if ($hasHdd) {
        [void]$bottlenecks.Add('Rotational HDD detected (consider SSD upgrade for major responsiveness gains).')
    }

    # Security / Defender posture
    try {
        $def = Get-MpComputerStatus -ErrorAction Stop
        if ($def -and -not $def.RealTimeProtectionEnabled) {
            $score -= 15
            Add-Deduction 'Security' 15 'high' 'Windows Defender Real-Time Protection is OFF' 'current'
            Add-Finding 'Security' 'high' 'Windows Defender Real-Time Protection is OFF' 'RealTimeProtectionEnabled=False' 'Verify whether a trusted third-party antivirus is active; otherwise enable Real-Time Protection.' 'current'
            [void]$warnings.Add('Windows Defender Real-Time Protection is disabled.')
        }
    } catch {
        [void]$unavailableMetrics.Add('Windows Defender Status (query failed or requires elevation)')
    }

    # Common PUP / unwanted services (reported, never changed)
    $pupSvcs = @('RestoroActiveProtection','CCleaner7','AvastBrowserUpdate','LenovoVantageService','gupdate')
    foreach ($sn in $pupSvcs) {
        $svc = Get-Service -Name $sn -ErrorAction SilentlyContinue
        if ($svc -and $svc.StartType -ne 'Disabled') {
            $score -= 3
            Add-Deduction 'Services' 3 'medium' "Flagged service enabled: $($svc.Name)" 'current'
            Add-Finding 'Services' 'medium' "Flagged service enabled: $($svc.Name)" "Status=$($svc.Status), StartType=$($svc.StartType), DisplayName=$($svc.DisplayName)" 'Review whether this service is needed before disabling.'
        }
    }

    # Startup Run keys count
    $runCount = 0
    foreach ($rk in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run','HKLM:\Software\Microsoft\Windows\CurrentVersion\Run','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run')) {
        if (Test-Path -LiteralPath $rk) {
            $props = (Get-ItemProperty -LiteralPath $rk -ErrorAction SilentlyContinue).PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' }
            $runCount += @($props).Count
        }
    }
    if ($runCount -ge 10) {
        $score -= 8
        Add-Deduction 'Startup' 8 'medium' "High startup Run-key count ($runCount entries)" 'current'
        Add-Finding 'Startup' 'medium' 'High startup Run-key count' "$runCount auto-start entries across HKCU/HKLM/WOW6432Node Run keys" 'Review startup apps and consider disabling unused auto-launches.'
        [void]$bottlenecks.Add("$runCount auto-start Run-key entries may slow login.")
    } elseif ($runCount -ge 6) {
        $score -= 4
        Add-Deduction 'Startup' 4 'low' "Moderate startup Run-key count ($runCount entries)" 'current'
        Add-Finding 'Startup' 'low' 'Moderate startup Run-key count' "$runCount auto-start entries across Run keys" 'Verify all auto-start entries are still needed.'
    }

    # Errored PnP devices (distinguish driver/service errors from hardware failure)
    $pnpErr = @(Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode != 0' -ErrorAction SilentlyContinue)
    if ($pnpErr.Count -gt 0) {
        $ded = [math]::Min(10, $pnpErr.Count * 4)
        $score -= $ded
        Add-Deduction 'Drivers' $ded 'medium' "$($pnpErr.Count) PnP device(s) reporting non-zero ConfigManagerErrorCode" 'current'
        foreach ($d in $pnpErr) {
            $code = [int]$d.ConfigManagerErrorCode
            $ctx = switch ($code) {
                32 { 'Driver/service disabled (Code 32) - indicates Windows cannot load the driver because another driver or service may be disabling it; does NOT establish hardware failure.' }
                22 { 'Device is manually disabled in Device Manager (Code 22) - not a hardware failure.' }
                28 { 'Drivers are not installed for this device (Code 28) - software/driver gap, not established hardware failure.' }
                10 { 'Device cannot start (Code 10) - often a driver mismatch or firmware state.' }
                43 { 'Driver reported a problem and Windows stopped the device (Code 43) - can be driver, power, or hardware related.' }
                default { "ConfigManagerErrorCode=$code - inspect driver status before assuming hardware failure." }
            }
            Add-Finding 'Drivers' 'medium' "PnP driver error: $($d.Name)" "Code $code. $ctx" 'Inspect device properties and driver events in Device Manager before changing drivers.' 'current'
        }
    }

    # NTFS / storage events (last 7 days)
    $ntfsErr = @()
    $ntfsCheckFailed = $false
    try {
        $ntfsErr = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Ntfs','Microsoft-Windows-Ntfs'; Id = 55; StartTime = (Get-Date).AddDays(-7) } -ErrorAction Stop)
    } catch {
        if ($_.Exception.Message -notmatch 'No events were found|Nie znaleziono') {
            $ntfsCheckFailed = $true
            [void]$unavailableMetrics.Add('NTFS Event ID 55 log query (access denied or Event Log unavailable)')
        }
    }
    if ($ntfsErr.Count -gt 0) {
        $score -= 10
        Add-Deduction 'Storage' 10 'high' "NTFS Event ID 55 logged ($($ntfsErr.Count)x in last 7 days)" 'historical'
        Add-Finding 'Storage' 'high' 'Recent NTFS corruption event (Event ID 55)' "$($ntfsErr.Count) event(s) in last 7 days; latest=$($ntfsErr[0].TimeCreated)" 'Run read-only "chkdsk C: /scan" to assess before considering any offline repair.' 'historical'
        [void]$warnings.Add("NTFS Event ID 55 logged in last 7 days (latest: $($ntfsErr[0].TimeCreated)).")
    }

    # Deep health metric findings + unavailable metrics tracking
    if ($hmObj) {
        if ($null -ne $hmObj.memory.commit_pct -and $hmObj.memory.commit_pct -ge 85) {
            $score -= 10
            Add-Deduction 'Memory' 10 'high' "High memory commit pressure ($($hmObj.memory.commit_pct)%)" 'current'
            Add-Finding 'Memory' 'high' 'High memory commit pressure' "Committed $($hmObj.memory.committed_mb) / $($hmObj.memory.commit_limit_mb) MB ($($hmObj.memory.commit_pct)%)" 'Close heavy background apps or consider upgrading RAM.' 'current'
            [void]$bottlenecks.Add("Memory commit utilization is $($hmObj.memory.commit_pct)%.")
        }
        if ($hmObj.reliability.application_crashes -ge 10) {
            $score -= 5
            Add-Deduction 'Reliability' 5 'medium' "$($hmObj.reliability.application_crashes) historical app crashes in last $($hmObj.reliability.days_back) days" 'historical'
            Add-Finding 'Reliability' 'medium' 'Frequent application crashes (historical baseline)' "$($hmObj.reliability.application_crashes) crashes in last $($hmObj.reliability.days_back) days" 'Inspect the Crash Breakdown table in Performance & Graphs for recurring executables.' 'historical'
        }
        if ($hmObj.reliability.windows_crashes -gt 0) {
            $score -= 8
            Add-Deduction 'Reliability' 8 'high' "$($hmObj.reliability.windows_crashes) Windows crash event(s) in last $($hmObj.reliability.days_back) days" 'historical'
            Add-Finding 'Reliability' 'high' 'Recent Windows crash / bugcheck (historical baseline)' "$($hmObj.reliability.windows_crashes) bugcheck event(s) in last $($hmObj.reliability.days_back) days" 'Review crash dump / WER events for faulty drivers or hardware.' 'historical'
            [void]$warnings.Add("$($hmObj.reliability.windows_crashes) Windows crash event(s) in last $($hmObj.reliability.days_back) days.")
        }
        if ($hmObj.battery.present) {
            if ($null -eq $hmObj.battery.design_capacity_mwh) { [void]$unavailableMetrics.Add('Battery Design Capacity / Wear % (not exposed by WMI firmware)') }
            if ($null -eq $hmObj.battery.cycle_count)         { [void]$unavailableMetrics.Add('Battery Cycle Count (not exposed by WMI firmware)') }
        }
        if ($hmObj.boot -and $hmObj.boot.events_found -eq 0) {
            [void]$unavailableMetrics.Add('Boot Time History (Diagnostics-Performance Event ID 100 unavailable or requires elevation)')
        }
        if ($hmObj.thermals) {
            if ($null -eq $hmObj.thermals.cpu_temp_c) { [void]$unavailableMetrics.Add('CPU Temperature (no ACPI/LibreHardwareMonitor sensor exposed)') }
            if ($null -eq $hmObj.thermals.gpu_temp_c) { [void]$unavailableMetrics.Add('GPU Temperature (nvidia-smi or LibreHardwareMonitor not available)') }
            if ($null -ne $hmObj.thermals.cpu_temp_c -and [double]$hmObj.thermals.cpu_temp_c -ge 90) {
                Add-Finding 'Thermals' 'medium' 'High CPU temperature' "Measured $($hmObj.thermals.cpu_temp_c) C via $($hmObj.thermals.cpu_source)" 'Check cooling fans, dust buildup, and background CPU load.' 'current'
                [void]$warnings.Add("High CPU temperature detected: $($hmObj.thermals.cpu_temp_c) C.")
            }
            if ($null -ne $hmObj.thermals.gpu_temp_c -and [double]$hmObj.thermals.gpu_temp_c -ge 85) {
                Add-Finding 'Thermals' 'medium' 'High GPU temperature' "Measured $($hmObj.thermals.gpu_temp_c) C on $($hmObj.thermals.gpu_name) via $($hmObj.thermals.gpu_source)" 'Check GPU airflow, fan curve, and active 3D workloads.' 'current'
                [void]$warnings.Add("High GPU temperature detected: $($hmObj.thermals.gpu_temp_c) C.")
            }
        }
    }

    # Build 5-state Audit Coverage table
    $coverage = New-Object System.Collections.Generic.List[object]
    function Add-Coverage([string]$Name, [string]$State, [string]$Detail) {
        [void]$coverage.Add([PSCustomObject]@{ check = $Name; status = $State; detail = $Detail })
    }
    Add-Coverage 'System Inventory' $(if ($steps['audit_system'] -eq 'done') { 'Passed' } else { 'Failed' }) 'Hardware, OS, processes, startup, services, tasks, UWP & Win32 apps'
    Add-Coverage 'Extended Audit' $(if ($steps['audit_extended'] -eq 'done') { 'Passed' } else { 'Failed' }) 'Browser extensions, proxy/DNS/hosts, power plan, Visual FX, RAM slots'
    Add-Coverage 'Memory & CPU Metrics' $(if ($steps['audit_health_metrics'] -ne 'done') { 'Failed' } elseif ($hmObj -and $hmObj.idle_cpu.workload_warning) { 'Warning' } else { 'Passed' }) $(if ($hmObj -and $hmObj.idle_cpu.workload_warning) { $hmObj.idle_cpu.workload_warning } else { "Sampled $($CpuSampleSeconds)s window" })
    Add-Coverage 'Thermals (CPU & GPU)' $(if (-not $hmObj -or -not $hmObj.thermals -or (-not $hmObj.thermals.available)) { 'Unsupported' } elseif (($null -ne $hmObj.thermals.cpu_temp_c -and [double]$hmObj.thermals.cpu_temp_c -ge 90) -or ($null -ne $hmObj.thermals.gpu_temp_c -and [double]$hmObj.thermals.gpu_temp_c -ge 85)) { 'Warning' } else { 'Passed' }) $(if ($hmObj -and $hmObj.thermals -and $hmObj.thermals.available) { "CPU=$(if($null -ne $hmObj.thermals.cpu_temp_c){"$($hmObj.thermals.cpu_temp_c) C"}else{'N/A'}), GPU=$(if($null -ne $hmObj.thermals.gpu_temp_c){"$($hmObj.thermals.gpu_temp_c) C"}else{'N/A'})" } else { 'No readable temperature sensors exposed' })
    Add-Coverage 'Boot Time History' $(if (-not $hmObj -or -not $hmObj.boot -or $hmObj.boot.events_found -eq 0) { 'Unsupported' } else { 'Passed' }) $(if ($hmObj -and $hmObj.boot -and $hmObj.boot.events_found -gt 0) { "$($hmObj.boot.events_found) Diagnostics-Performance event(s)" } else { 'Requires elevation or enabled Diagnostics-Performance log' })
    Add-Coverage 'Battery Wear / Cycles' $(if (-not $hmObj -or -not $hmObj.battery.present) { 'Skipped' } elseif ($null -eq $hmObj.battery.design_capacity_mwh -or $null -eq $hmObj.battery.cycle_count) { 'Unsupported' } else { 'Passed' }) $(if ($hmObj -and $hmObj.battery.present) { 'Partial WMI exposure on this hardware' } else { 'No battery present' })
    Add-Coverage 'NTFS / PnP Device Errors' $(if ($ntfsCheckFailed) { 'Unsupported' } elseif ($ntfsErr.Count -gt 0 -or $pnpErr.Count -gt 0) { 'Warning' } else { 'Passed' }) $(if ($ntfsCheckFailed) { "NTFS log unavailable, Errored PnP=$($pnpErr.Count)" } else { "NTFS 55=$($ntfsErr.Count), Errored PnP=$($pnpErr.Count)" })
    Add-Coverage 'Network Diagnostics' $(if ($steps['audit_network_diag'] -eq 'done') { 'Passed' } else { 'Failed' }) 'Default gateway, external ping, DNS latency, Wi-Fi, proxy'
    Add-Coverage 'Storage Diagnostics' $(if ($steps['audit_storage'] -eq 'done') { 'Passed' } else { 'Failed' }) 'Default SMART/SSD life, latency, throughput, NTFS events'
    Add-Coverage 'Disk-Space Analysis' $(if ($steps['audit_disk_space'] -eq 'skipped') { 'Skipped' } elseif ($steps['audit_disk_space'] -eq 'done') { 'Passed' } else { 'Failed' }) 'Optional targeted directory scan'
    Add-Coverage 'Driver Age Audit' $(if ($steps['audit_drivers'] -eq 'skipped') { 'Skipped' } elseif ($steps['audit_drivers'] -eq 'done') { 'Passed' } else { 'Failed' }) 'Optional driver health/age inspection'
    Add-Coverage 'Live Disk Diagnostic' $(if ($steps['diagnose_disk'] -eq 'skipped') { 'Skipped' } elseif ($steps['diagnose_disk'] -eq 'done') { 'Passed' } else { 'Failed' }) 'Optional 100% disk/CPU I/O probe'
    Add-Coverage 'Network Exposure (Security)' $(if ($steps['audit_network_exposure'] -eq 'skipped') { 'Skipped' } elseif ($steps['audit_network_exposure'] -eq 'done') { 'Passed' } else { 'Failed' }) 'Optional listening TCP/UDP & inbound FW rules'
    Add-Coverage 'Security Config (Security)' $(if ($steps['audit_security_config'] -eq 'skipped') { 'Skipped' } elseif ($steps['audit_security_config'] -eq 'done') { 'Passed' } else { 'Failed' }) 'Optional Defender, FW, UAC, Secure Boot, BitLocker, SMBv1, RDP'
    Add-Coverage 'Persistence (Security)' $(if ($steps['audit_persistence'] -eq 'skipped') { 'Skipped' } elseif ($steps['audit_persistence'] -eq 'done') { 'Passed' } else { 'Failed' }) 'Optional Run/Startup/Tasks/Services/WMI/Winlogon & signatures'
    Add-Coverage 'App Hygiene (Security)' $(if ($steps['audit_app_hygiene'] -eq 'skipped') { 'Skipped' } elseif ($steps['audit_app_hygiene'] -eq 'done') { 'Passed' } else { 'Failed' }) 'Optional software, PUPs, remote access, offline risk & extensions'
    Add-Coverage 'Security Events (Security)' $(if ($steps['audit_security_events'] -eq 'skipped') { 'Skipped' } elseif ($steps['audit_security_events'] -eq 'done') { 'Passed' } else { 'Failed' }) "Optional event-based security monitoring (last $DaysBack days)"

    if ($failedChecks.Count -gt 0) {
        foreach ($fc in $failedChecks) {
            [void]$warnings.Add("Diagnostic check failed: $($fc.check) - $($fc.error)")
        }
    }

    $score = [math]::Max(0, [math]::Min(100, $score))
    $now = (Get-Date).ToString('o')
    $manifestStatus = if ($failedChecks.Count -gt 0) { 'completed_with_warnings' } else { 'audit_completed' }

    # Write separate audit-only manifest (atomic)
    $manifest = [ordered]@{
        run_id       = $runId
        mode         = 'audit-only'
        target       = $env:COMPUTERNAME
        machine_id   = [ordered]@{
            hostname  = $env:COMPUTERNAME
            bios_uuid = if ($cs) { $cs.UUID } else { $null }
            user_sid  = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
        }
        os_version   = $osCaption
        cpu          = $cpuName
        is_admin     = $isAdmin
        status       = $manifestStatus
        created_at   = $now
        updated_at   = $now
        remediation_performed = $false
        steps        = $steps
        step_details = $stepDetails
        metrics      = [ordered]@{
            health_score = $score
            total_ram_gb = $totalRamGb
            free_ram_mb  = $freeRamMb
            c_free_gb    = $cFreeGb
            c_total_gb   = $cTotalGb
            c_free_pct   = $cFreePct
            run_key_count = $runCount
        }
        notes        = @('READ-ONLY AUDIT: No remediation, backups, uninstalls, driver installs, cache deletions, or filesystem repairs were performed.')
    }

    Write-AtomicJson -Path $manifestPath -InputObject $manifest -Depth 6 | Out-Null
    Write-Output "AUDIT_MANIFEST: $manifestPath"

    # Save audit payload JSON alongside manifest so HTML reports can be regenerated instantly
    $payloadPath = Join-Path $RunsDir "${safeTarget}_${runId}_payload.json"
    $payload = [ordered]@{
        hostname          = $env:COMPUTERNAME
        os_version        = $osCaption
        cpu               = $cpuName
        total_ram_gb      = $totalRamGb
        free_ram_mb       = $freeRamMb
        c_free_gb         = $cFreeGb
        c_total_gb        = $cTotalGb
        c_free_pct        = $cFreePct
        is_admin          = $isAdmin
        run_id            = $runId
        timestamp         = $now
        mode              = 'audit-only'
        health_score        = $score
        score_deductions    = $scoreDeductions
        unavailable_metrics = $unavailableMetrics
        coverage            = $coverage
        findings            = $findings
        bottlenecks       = $bottlenecks
        warnings          = $warnings
        failed_checks     = $failedChecks
        steps             = $steps
        health_metrics    = $hmObj
        network_diag      = $netDiagObj
        storage_diag      = $storageObj
        network_exposure  = $netExpObj
        security_config   = $secCfgObj
        persistence       = $persistObj
        app_hygiene       = $appHygObj
        security_events   = $secEvtObj
        manifest_path     = $manifestPath
        no_remediation    = $true
    }
    Write-AtomicJson -Path $payloadPath -InputObject $payload -Depth 7 | Out-Null

    $historyScript = Join-Path $PSScriptRoot 'manage-history.ps1'
    $historyPath = Join-Path $RunsDir "history_${safeTarget}.json"
    $uuidVal = if ($cs) { $cs.UUID } else { $null }
    if (Test-Path -LiteralPath $historyScript) {
        try {
            $histOut = & $historyScript -Action add -Kind 'audit-only' -AuditPayloadPath $payloadPath -RunsDir $RunsDir -HistoryPath $historyPath -MachineUuid $uuidVal -CaptureSystemState
            Write-Output $histOut
        } catch {
            Write-Output "[WARN] Failed to record history snapshot: $($_.Exception.Message)"
        }
    }

    $genArgs = @{ AuditOnly = $true; AuditPayloadPath = $payloadPath }
    if ($uuidVal) { $genArgs['MachineUuid'] = $uuidVal }
    if (Test-Path -LiteralPath $historyPath) { $genArgs['HistoryPath'] = $historyPath }
    if ($OutPath) { $genArgs['OutPath'] = $OutPath }
    $genOut = & (Join-Path $PSScriptRoot 'generate-report.ps1') @genArgs
    Write-Output $genOut
    $reportLine = @($genOut | Where-Object { $_ -match '^REPORT_GENERATED:' }) | Select-Object -First 1
    if ($reportLine -and (Test-Path -LiteralPath $historyScript)) {
        $generatedReportPath = ($reportLine -replace '^REPORT_GENERATED:\s*', '').Trim()
        try {
            $null = & $historyScript -Action add -Kind 'audit-only' -AuditPayloadPath $payloadPath -RunsDir $RunsDir -HistoryPath $historyPath -MachineUuid $uuidVal -CaptureSystemState -ReportPath $generatedReportPath
        } catch {
            Write-Output "[WARN] Failed to attach report_path to history snapshot: $($_.Exception.Message)"
        }
    }
    Write-Output "AUDIT_PAYLOAD: $payloadPath"

    Write-Output ("=== AUDIT_ONLY_DONE | Score={0}/100 | Findings={1} | FailedChecks={2} | No changes made ===" -f $score, $findings.Count, $failedChecks.Count)
} finally {
    $env:WINSPECT_AUDIT_ONLY = $prevAuditEnv
}
