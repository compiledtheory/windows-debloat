#Requires -Version 5.1
<#
.SYNOPSIS
    Strict, read-only-by-construction Audit-Only orchestrator for Windows 10/11 PCs.
.DESCRIPTION
    Requires explicit -AuditOnly (never inferred from missing approval).
    Sets WINDEBLOAT_AUDIT_ONLY=1 so no remediation/backup script can execute.
    Reuses existing read-only diagnostic scripts, writes a separate audit-only
    manifest (zero cleanup/backup steps), and generates a collision-safe standalone
    HTML report in Documents\windows-debloat-reports\.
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
    [ValidateRange(5, 300)]
    [int]$CpuSampleSeconds = 30,
    [ValidateRange(1, 90)]
    [int]$DaysBack = 30,
    [string]$RunsDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'runs'),
    [string]$OutPath
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'

# 1. Explicit mode enforcement (never inferred from missing approval)
if (-not $AuditOnly) {
    Write-Output '[ERROR] [MODE-REQUIRED] Specify -AuditOnly explicitly. Audit-only mode is never inferred from missing approval.'
    exit 2
}

# 2. Central execution guard: blocks all mutating/backup scripts in this process tree
$prevAuditEnv = $env:WINDEBLOAT_AUDIT_ONLY
$env:WINDEBLOAT_AUDIT_ONLY = '1'
$script:AuditOnlyActive = $true

function Assert-NotAuditOnly([string]$Operation) {
    if ($script:AuditOnlyActive -or $env:WINDEBLOAT_AUDIT_ONLY -eq '1') {
        throw "AUDIT_ONLY_GUARD: Refused mutating operation '$Operation' while -AuditOnly mode is active."
    }
}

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
        audit_system         = 'pending'
        audit_extended       = 'pending'
        audit_health_metrics = 'pending'
        audit_disk_space     = if ($IncludeDiskSpace) { 'pending' } else { 'skipped' }
        audit_drivers        = if ($IncludeDrivers)   { 'pending' } else { 'skipped' }
        diagnose_disk        = if ($IncludeDiskDiag)  { 'pending' } else { 'skipped' }
    }
    $stepDetails = [ordered]@{}
    $failedChecks = New-Object System.Collections.Generic.List[object]

    function Invoke-ReadOnlyCheck([string]$StepName, [string]$ScriptFile, [hashtable]$ArgsMap = @{}) {
        $fullPath = Join-Path $PSScriptRoot $ScriptFile
        $started = (Get-Date).ToString('o')
        if (-not (Test-Path -LiteralPath $fullPath)) {
            $steps[$StepName] = 'failed'
            $errMsg = "Script not found: $fullPath"
            $stepDetails[$StepName] = [ordered]@{ status = 'failed'; started_at = $started; finished_at = (Get-Date).ToString('o'); error = $errMsg }
            [void]$failedChecks.Add([PSCustomObject]@{ check = $StepName; error = $errMsg })
            Write-Output "[CHECK-FAIL] $StepName : $errMsg"
            return $null
        }
        try {
            Write-Output "[CHECK-RUN]  $StepName ($ScriptFile)"
            $out = & $fullPath @ArgsMap 2>&1
            $steps[$StepName] = 'done'
            $stepDetails[$StepName] = [ordered]@{ status = 'done'; started_at = $started; finished_at = (Get-Date).ToString('o'); error = $null }
            Write-Output "[CHECK-OK]   $StepName"
            return ($out | Out-String)
        } catch {
            $errMsg = $_.Exception.Message
            $steps[$StepName] = 'failed'
            $stepDetails[$StepName] = [ordered]@{ status = 'failed'; started_at = $started; finished_at = (Get-Date).ToString('o'); error = $errMsg }
            [void]$failedChecks.Add([PSCustomObject]@{ check = $StepName; error = $errMsg })
            Write-Output "[CHECK-FAIL] $StepName : $errMsg"
            return $null
        }
    }

    $hmJsonPath = Join-Path ([IO.Path]::GetTempPath()) "windebloat_hm_${runId}.json"
    $null = Invoke-ReadOnlyCheck -StepName 'audit_system' -ScriptFile 'audit-system.ps1'
    $null = Invoke-ReadOnlyCheck -StepName 'audit_extended' -ScriptFile 'audit-extended.ps1'
    $null = Invoke-ReadOnlyCheck -StepName 'audit_health_metrics' -ScriptFile 'audit-health-metrics.ps1' -ArgsMap @{ CpuSampleSeconds = $CpuSampleSeconds; DaysBack = $DaysBack; JsonOut = $hmJsonPath }

    $hmObj = $null
    if (Test-Path -LiteralPath $hmJsonPath) {
        $hmObj = [IO.File]::ReadAllText($hmJsonPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        Remove-Item -LiteralPath $hmJsonPath -Force -ErrorAction SilentlyContinue
    }

    if ($IncludeDiskSpace) { $null = Invoke-ReadOnlyCheck -StepName 'audit_disk_space' -ScriptFile 'audit-disk-space.ps1' }
    if ($IncludeDrivers)   { $null = Invoke-ReadOnlyCheck -StepName 'audit_drivers' -ScriptFile 'audit-drivers.ps1' }
    if ($IncludeDiskDiag)  { $null = Invoke-ReadOnlyCheck -StepName 'diagnose_disk' -ScriptFile 'diagnose-disk.ps1' }

    # Structured findings (strictly read-only detection + recommendations without executing)
    $findings = New-Object System.Collections.Generic.List[object]
    $bottlenecks = New-Object System.Collections.Generic.List[string]
    $warnings = New-Object System.Collections.Generic.List[string]

    function Add-Finding([string]$Category, [string]$Severity, [string]$Title, [string]$Evidence, [string]$Recommendation) {
        [void]$findings.Add([PSCustomObject]@{
            category       = $Category
            severity       = $Severity
            title          = $Title
            evidence       = $Evidence
            recommendation = $Recommendation
        })
    }

    $score = 100

    # Storage & physical disk findings
    $physDisks = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
    $hasHdd = [bool]($physDisks | Where-Object { $_.MediaType -eq 'HDD' })
    foreach ($pd in $physDisks) {
        if ($pd.HealthStatus -and $pd.HealthStatus -ne 'Healthy') {
            $score -= 15
            Add-Finding 'Storage' 'high' "Physical disk unhealthy: $($pd.FriendlyName)" "HealthStatus=$($pd.HealthStatus), OperationalStatus=$($pd.OperationalStatus)" 'Back up important data immediately and inspect SMART health.'
            [void]$warnings.Add("Physical disk $($pd.FriendlyName) reports HealthStatus=$($pd.HealthStatus).")
        }
    }
    if ($null -ne $cFreePct -and $cFreePct -lt 15) {
        $score -= 12
        Add-Finding 'Storage' 'medium' 'Low C: free-space headroom' "C: has $cFreeGb GB free of $cTotalGb GB ($cFreePct%)" 'Review stale temp files, caches, or unused large apps/games before considering cleanup.'
        [void]$bottlenecks.Add("C: free space is $cFreePct% (below recommended 15-20% headroom).")
    } elseif ($null -ne $cFreePct -and $cFreePct -lt 20) {
        $score -= 5
        Add-Finding 'Storage' 'low' 'Moderate C: free-space headroom' "C: has $cFreeGb GB free of $cTotalGb GB ($cFreePct%)" 'Keep at least 15-20% free for Windows updates and SSD wear-leveling.'
    }
    if ($hasHdd) {
        [void]$bottlenecks.Add('Rotational HDD detected (consider SSD upgrade for major responsiveness gains).')
    }

    # Security / Defender posture
    $def = Get-MpComputerStatus -ErrorAction SilentlyContinue
    if ($def) {
        if (-not $def.RealTimeProtectionEnabled) {
            $score -= 15
            Add-Finding 'Security' 'high' 'Windows Defender Real-Time Protection is OFF' 'RealTimeProtectionEnabled=False' 'Verify whether a trusted third-party antivirus is active; otherwise enable Real-Time Protection.'
            [void]$warnings.Add('Windows Defender Real-Time Protection is disabled.')
        }
    }

    # Common PUP / unwanted services (reported, never changed)
    $pupSvcs = @('RestoroActiveProtection','CCleaner7','AvastBrowserUpdate','LenovoVantageService','gupdate')
    foreach ($sn in $pupSvcs) {
        $svc = Get-Service -Name $sn -ErrorAction SilentlyContinue
        if ($svc -and $svc.StartType -ne 'Disabled') {
            $score -= 3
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
        Add-Finding 'Startup' 'medium' 'High startup Run-key count' "$runCount auto-start entries across HKCU/HKLM/WOW6432Node Run keys" 'Review startup apps and consider disabling unused auto-launches.'
        [void]$bottlenecks.Add("$runCount auto-start Run-key entries may slow login.")
    } elseif ($runCount -ge 6) {
        $score -= 4
        Add-Finding 'Startup' 'low' 'Moderate startup Run-key count' "$runCount auto-start entries across Run keys" 'Verify all auto-start entries are still needed.'
    }

    # Errored PnP devices
    $pnpErr = @(Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode != 0' -ErrorAction SilentlyContinue)
    if ($pnpErr.Count -gt 0) {
        $score -= [math]::Min(10, $pnpErr.Count * 4)
        foreach ($d in $pnpErr) {
            Add-Finding 'Drivers' 'medium' "Errored PnP device: $($d.Name)" "ConfigManagerErrorCode=$($d.ConfigManagerErrorCode)" 'Inspect device status in Device Manager; do not auto-uninstall working drivers.'
        }
    }

    # NTFS / storage events (last 7 days)
    $ntfsErr = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Ntfs','Microsoft-Windows-Ntfs'; Id = 55; StartTime = (Get-Date).AddDays(-7) } -ErrorAction SilentlyContinue)
    if ($ntfsErr.Count -gt 0) {
        $score -= 10
        Add-Finding 'Storage' 'high' 'Recent NTFS corruption event (Event ID 55)' "$($ntfsErr.Count) event(s) in last 7 days; latest=$($ntfsErr[0].TimeCreated)" 'Run read-only "chkdsk C: /scan" to assess before considering any offline repair.'
        [void]$warnings.Add("NTFS Event ID 55 logged in last 7 days (latest: $($ntfsErr[0].TimeCreated)).")
    }

    # Deep health metric findings
    if ($hmObj) {
        if ($null -ne $hmObj.memory.commit_pct -and $hmObj.memory.commit_pct -ge 85) {
            $score -= 10
            Add-Finding 'Memory' 'high' 'High memory commit pressure' "Committed $($hmObj.memory.committed_mb) / $($hmObj.memory.commit_limit_mb) MB ($($hmObj.memory.commit_pct)%)" 'Close heavy background apps or consider upgrading RAM.'
            [void]$bottlenecks.Add("Memory commit utilization is $($hmObj.memory.commit_pct)%.")
        }
        if ($hmObj.reliability.application_crashes -ge 10) {
            $score -= 5
            Add-Finding 'Reliability' 'medium' 'Frequent application crashes (historical baseline)' "$($hmObj.reliability.application_crashes) crashes in last $($hmObj.reliability.days_back) days" 'Inspect Reliability Monitor / Event Viewer for recurring crashing executables.'
        }
        if ($hmObj.reliability.windows_crashes -gt 0) {
            $score -= 8
            Add-Finding 'Reliability' 'high' 'Recent Windows crash / bugcheck (historical baseline)' "$($hmObj.reliability.windows_crashes) bugcheck event(s) in last $($hmObj.reliability.days_back) days" 'Review crash dump / WER events for faulty drivers or hardware.'
            [void]$warnings.Add("$($hmObj.reliability.windows_crashes) Windows crash event(s) in last $($hmObj.reliability.days_back) days.")
        }
        if ($hmObj.battery.present -and $null -ne $hmObj.battery.wear_pct -and $hmObj.battery.wear_pct -ge 30) {
            Add-Finding 'Battery' 'low' 'Elevated battery wear' "Wear=$($hmObj.battery.wear_pct)% ($($hmObj.battery.full_charge_mwh) / $($hmObj.battery.design_capacity_mwh) mWh)" 'Hardware wear is unaffected by debloating; replace battery if runtime is poor.'
        }
    }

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

    $mTmp = "$manifestPath.tmp.$PID"
    [IO.File]::WriteAllText($mTmp, ($manifest | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
    [IO.File]::Move($mTmp, $manifestPath)
    Write-Output "AUDIT_MANIFEST: $manifestPath"

    # Build audit payload JSON for generate-report.ps1 (temporary, cleaned up after HTML generation)
    $payloadPath = Join-Path ([IO.Path]::GetTempPath()) "windebloat_payload_${runId}.json"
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
        health_score      = $score
        findings          = $findings
        bottlenecks       = $bottlenecks
        warnings          = $warnings
        failed_checks     = $failedChecks
        steps             = $steps
        health_metrics    = $hmObj
        manifest_path     = $manifestPath
        no_remediation    = $true
    }
    [IO.File]::WriteAllText($payloadPath, ($payload | ConvertTo-Json -Depth 7), (New-Object Text.UTF8Encoding($false)))

    $genArgs = @{ AuditOnly = $true; AuditPayloadPath = $payloadPath }
    if ($OutPath) { $genArgs['OutPath'] = $OutPath }
    $genOut = & (Join-Path $PSScriptRoot 'generate-report.ps1') @genArgs
    Write-Output $genOut
    Remove-Item -LiteralPath $payloadPath -Force -ErrorAction SilentlyContinue

    Write-Output ("=== AUDIT_ONLY_DONE | Score={0}/100 | Findings={1} | FailedChecks={2} | No changes made ===" -f $score, $findings.Count, $failedChecks.Count)
} finally {
    $env:WINDEBLOAT_AUDIT_ONLY = $prevAuditEnv
}
