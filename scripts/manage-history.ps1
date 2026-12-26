#Requires -Version 5.1
<#
.SYNOPSIS
    Manages comparable per-machine metric, state, and finding snapshots across runs.
.DESCRIPTION
    Stores normalized snapshots in runs/history_<hostname>.json using atomic writes.
    Every snapshot records:
    - Comparable metrics (RAM, commit %, idle CPU, disk free, boot time, crashes, battery, score)
    - System state (enabled Run-key startup items, Automatic services, errored PnP devices)
    - Findings (for tracking recurring issues across multiple audits)
    - Retained HTML report path (for quick access from the Compare tab)
.EXAMPLE
    .\manage-history.ps1 -Action add -Kind debloat-before -RunId 20261226_120000 -HealthMetricsPath .\hm_before.json -HealthScore 60 -CFreeGb 48.7 -CFreePct 12.3 -CaptureSystemState
.EXAMPLE
    .\manage-history.ps1 -Action add -Kind audit-only -AuditPayloadPath .\runs\MYPC_audit_20261226_120000_payload.json -ReportPath .\report.html -CaptureSystemState
.EXAMPLE
    .\manage-history.ps1 -Action list -Target MYPC
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('add', 'list', 'show')]
    [string]$Action,

    [ValidateSet('audit-only', 'debloat-before', 'debloat-after')]
    [string]$Kind = 'audit-only',

    [string]$RunId,
    [string]$Label,
    [string]$Target = $env:COMPUTERNAME,
    [string]$Hostname,
    [string]$MachineUuid,
    [string]$RunsDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'runs'),
    [string]$HistoryPath,

    [string]$AuditPayloadPath,
    [string]$HealthMetricsPath,
    [string]$ManifestPath,
    [string]$ReportPath,

    [switch]$CaptureSystemState,

    [Nullable[int]]$HealthScore,
    [Nullable[int]]$FreeRamMb,
    [Nullable[double]]$TotalRamGb,
    [Nullable[double]]$CFreeGb,
    [Nullable[double]]$CFreePct,
    [Nullable[double]]$BootTimeS,
    [string]$Timestamp
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

function Resolve-FsPath([string]$Path) {
    if (-not $Path) { return $Path }
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Get-SafeName([string]$Name) {
    if (-not $Name) { return 'UNKNOWN' }
    return ($Name -replace '[^a-zA-Z0-9._-]', '_')
}

function Read-JsonFile([string]$Path) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $null }
    return ([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json)
}

function Write-AtomicJson([string]$Path, $Object) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $tmp = "$Path.tmp.$PID"
    $bak = "$Path.bak"
    try {
        $json = $Object | ConvertTo-Json -Depth 9
        [IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $Path) {
            [IO.File]::Replace($tmp, $Path, $bak, $true)
            if (Test-Path -LiteralPath $bak) { Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue }
        } else {
            [IO.File]::Move($tmp, $Path)
        }
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        throw
    }
}

function Get-Prop($Obj, [string]$Name) {
    if ($null -eq $Obj) { return $null }
    $p = $Obj.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}

function Get-LiveSystemState {
    $startupItems = New-Object System.Collections.Generic.List[string]
    $runKeys = @(
        @{ Hive = 'HKCU'; Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' }
        @{ Hive = 'HKLM'; Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run' }
        @{ Hive = 'HKLM32'; Path = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run' }
    )
    foreach ($rk in $runKeys) {
        if (Test-Path -LiteralPath $rk.Path) {
            $props = Get-ItemProperty -LiteralPath $rk.Path -ErrorAction SilentlyContinue
            if ($props) {
                foreach ($p in $props.PSObject.Properties) {
                    if ($p.Name -notlike 'PS*') {
                        [void]$startupItems.Add("$($rk.Hive):$($p.Name)")
                    }
                }
            }
        }
    }

    $autoServices = @(Get-Service -ErrorAction SilentlyContinue |
        Where-Object { $_.StartType -eq 'Automatic' } |
        Select-Object -ExpandProperty Name |
        Sort-Object -Unique)

    $errorDevices = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter 'ConfigManagerErrorCode != 0' -ErrorAction SilentlyContinue |
        ForEach-Object {
            $nm = if ($_.Name) { $_.Name } else { $_.DeviceID }
            "$nm (Code $($_.ConfigManagerErrorCode))"
        } | Sort-Object -Unique)

    return [ordered]@{
        startup_items = @($startupItems | Sort-Object -Unique)
        auto_services = $autoServices
        error_devices = $errorDevices
    }
}

$RunsDir = Resolve-FsPath $RunsDir
if ($AuditPayloadPath)  { $AuditPayloadPath  = Resolve-FsPath $AuditPayloadPath }
if ($HealthMetricsPath) { $HealthMetricsPath = Resolve-FsPath $HealthMetricsPath }
if ($ManifestPath)      { $ManifestPath      = Resolve-FsPath $ManifestPath }
if ($ReportPath)        { $ReportPath        = Resolve-FsPath $ReportPath }

$ap = Read-JsonFile $AuditPayloadPath
$hm = Read-JsonFile $HealthMetricsPath
$mf = Read-JsonFile $ManifestPath

if (-not $hm -and $ap) {
    $hm = Get-Prop $ap 'health_metrics'
}

$effHost = if ($Hostname) {
    $Hostname
} elseif ($ap -and (Get-Prop $ap 'hostname')) {
    [string](Get-Prop $ap 'hostname')
} elseif ($mf -and (Get-Prop (Get-Prop $mf 'machine_id') 'hostname')) {
    [string](Get-Prop (Get-Prop $mf 'machine_id') 'hostname')
} elseif ($hm -and (Get-Prop $hm 'hostname')) {
    [string](Get-Prop $hm 'hostname')
} else {
    $Target
}

$effUuid = if ($MachineUuid) {
    $MachineUuid
} elseif ($mf -and (Get-Prop (Get-Prop $mf 'machine_id') 'bios_uuid')) {
    [string](Get-Prop (Get-Prop $mf 'machine_id') 'bios_uuid')
} elseif ($ap -and (Get-Prop $ap 'manifest_path') -and (Test-Path -LiteralPath ([string](Get-Prop $ap 'manifest_path')))) {
    try {
        $apm = Read-JsonFile ([string](Get-Prop $ap 'manifest_path'))
        $u = Get-Prop (Get-Prop $apm 'machine_id') 'bios_uuid'
        if ($u) { [string]$u } else { $null }
    } catch { $null }
} else {
    $null
}

if (-not $HistoryPath) {
    $safeHost = Get-SafeName $effHost
    $HistoryPath = Join-Path $RunsDir "history_${safeHost}.json"
} else {
    $HistoryPath = Resolve-FsPath $HistoryPath
}

function Get-HistoryEntries([string]$Path, [string]$FilterUuid) {
    $data = Read-JsonFile $Path
    if ($null -eq $data) { return @() }
    $arr = if ($data -is [array]) { @($data) } elseif ($null -ne (Get-Prop $data 'snapshots')) { @(Get-Prop $data 'snapshots') } else { @($data) }
    if ($FilterUuid) {
        return @($arr | Where-Object {
            $su = Get-Prop (Get-Prop $_ 'machine_id') 'bios_uuid'
            (-not $su) -or ($su -eq $FilterUuid)
        })
    }
    return $arr
}

if ($Action -eq 'list' -or $Action -eq 'show') {
    $entries = @(Get-HistoryEntries -Path $HistoryPath -FilterUuid $effUuid | Sort-Object { [string](Get-Prop $_ 'timestamp') })
    if ($Action -eq 'show') {
        Write-Output ($entries | ConvertTo-Json -Depth 9)
        exit 0
    }
    if ($entries.Count -eq 0) {
        Write-Output "NO_HISTORY: $HistoryPath"
        exit 0
    }
    Write-Output "HISTORY_PATH: $HistoryPath ($($entries.Count) snapshot(s))"
    $entries | ForEach-Object {
        $mt = Get-Prop $_ 'metrics'
        Write-Output ("  {0} | {1,-14} | Score={2} | RAM={3}MB | Commit={4}% | CPU={5}% | C:={6}GB | Boot={7}s" -f `
            (Get-Prop $_ 'timestamp'), (Get-Prop $_ 'kind'),
            (Get-Prop $mt 'health_score'), (Get-Prop $mt 'free_ram_mb'),
            (Get-Prop $mt 'commit_pct'), (Get-Prop $mt 'idle_cpu_avg_pct'),
            (Get-Prop $mt 'c_free_gb'), (Get-Prop $mt 'boot_time_s'))
    }
    exit 0
}

# --- Action: add ---
$effRunId = if ($RunId) {
    $RunId
} elseif ($ap -and (Get-Prop $ap 'run_id')) {
    [string](Get-Prop $ap 'run_id')
} elseif ($mf -and (Get-Prop $mf 'run_id')) {
    [string](Get-Prop $mf 'run_id')
} else {
    Get-Date -Format 'yyyyMMdd_HHmmss'
}

$effTs = if ($Timestamp) {
    $Timestamp
} elseif ($hm -and (Get-Prop $hm 'timestamp')) {
    [string](Get-Prop $hm 'timestamp')
} elseif ($ap -and (Get-Prop $ap 'timestamp')) {
    [string](Get-Prop $ap 'timestamp')
} elseif ($mf -and (Get-Prop $mf 'updated_at')) {
    [string](Get-Prop $mf 'updated_at')
} else {
    (Get-Date).ToString('o')
}

$mem  = Get-Prop $hm 'memory'
$cpu  = Get-Prop $hm 'idle_cpu'
$rel  = Get-Prop $hm 'reliability'
$bat  = Get-Prop $hm 'battery'
$boot = Get-Prop $hm 'boot'

$mfMetrics = $null
if ($mf) {
    $mm = Get-Prop $mf 'metrics'
    if ($Kind -eq 'debloat-before') { $mfMetrics = Get-Prop $mm 'before' }
    elseif ($Kind -eq 'debloat-after') { $mfMetrics = Get-Prop $mm 'after' }
}

$mScore    = if ($null -ne $HealthScore) { $HealthScore } elseif ($ap -and $null -ne (Get-Prop $ap 'health_score')) { Get-Prop $ap 'health_score' } elseif ($mfMetrics -and $null -ne (Get-Prop $mfMetrics 'health_score')) { Get-Prop $mfMetrics 'health_score' } else { $null }
$mFreeRam  = if ($null -ne $FreeRamMb) { $FreeRamMb } elseif ($mem -and $null -ne (Get-Prop $mem 'available_mb')) { [int][math]::Round([double](Get-Prop $mem 'available_mb'), 0) } elseif ($ap -and $null -ne (Get-Prop $ap 'free_ram_mb')) { Get-Prop $ap 'free_ram_mb' } elseif ($mfMetrics -and $null -ne (Get-Prop $mfMetrics 'free_ram_mb')) { Get-Prop $mfMetrics 'free_ram_mb' } else { $null }
$mTotalRam = if ($null -ne $TotalRamGb) { $TotalRamGb } elseif ($mem -and $null -ne (Get-Prop $mem 'total_ram_mb')) { [math]::Round([double](Get-Prop $mem 'total_ram_mb') / 1024, 2) } elseif ($mem -and $null -ne (Get-Prop $mem 'total_mb')) { [math]::Round([double](Get-Prop $mem 'total_mb') / 1024, 2) } elseif ($ap -and $null -ne (Get-Prop $ap 'total_ram_gb')) { Get-Prop $ap 'total_ram_gb' } else { $null }
$mCFreeGb  = if ($null -ne $CFreeGb) { $CFreeGb } elseif ($ap -and $null -ne (Get-Prop $ap 'c_free_gb')) { Get-Prop $ap 'c_free_gb' } elseif ($mfMetrics -and $null -ne (Get-Prop $mfMetrics 'c_free_gb')) { Get-Prop $mfMetrics 'c_free_gb' } else { $null }
$mCFreePct = if ($null -ne $CFreePct) { $CFreePct } elseif ($ap -and $null -ne (Get-Prop $ap 'c_free_pct')) { Get-Prop $ap 'c_free_pct' } else { $null }
$mBootS    = if ($null -ne $BootTimeS) { $BootTimeS } elseif ($boot -and $null -ne (Get-Prop $boot 'latest_boot_s')) { Get-Prop $boot 'latest_boot_s' } elseif ($mfMetrics -and $null -ne (Get-Prop $mfMetrics 'boot_time_s')) { Get-Prop $mfMetrics 'boot_time_s' } else { $null }

# Capture system state (startup items, auto services, errored PnP devices)
$stateObj = [ordered]@{
    startup_items = @()
    auto_services = @()
    error_devices = @()
    findings      = @()
}
if ($CaptureSystemState) {
    $live = Get-LiveSystemState
    $stateObj.startup_items = $live.startup_items
    $stateObj.auto_services = $live.auto_services
    $stateObj.error_devices = $live.error_devices
} elseif ($ap -and (Get-Prop $ap 'state')) {
    $apState = Get-Prop $ap 'state'
    if (Get-Prop $apState 'startup_items') { $stateObj.startup_items = @(Get-Prop $apState 'startup_items') }
    if (Get-Prop $apState 'auto_services') { $stateObj.auto_services = @(Get-Prop $apState 'auto_services') }
    if (Get-Prop $apState 'error_devices') { $stateObj.error_devices = @(Get-Prop $apState 'error_devices') }
}

if ($ap -and (Get-Prop $ap 'findings')) {
    $stateObj.findings = @(Get-Prop $ap 'findings' | ForEach-Object {
        $cat = [string](Get-Prop $_ 'category')
        $ttl = [string](Get-Prop $_ 'title')
        $sev = [string](Get-Prop $_ 'severity')
        [ordered]@{
            key      = ("{0}|{1}" -f $cat.Trim().ToLowerInvariant(), $ttl.Trim().ToLowerInvariant())
            category = $cat
            title    = $ttl
            severity = $sev
        }
    })
}

$snapshot = [ordered]@{
    snapshot_id = "${effRunId}_${Kind}"
    run_id      = $effRunId
    kind        = $Kind
    label       = if ($Label) { $Label } else { "$Kind ($effRunId)" }
    timestamp   = $effTs
    report_path = if ($ReportPath) { $ReportPath } else { $null }
    machine_id  = [ordered]@{
        hostname  = $effHost
        bios_uuid = $effUuid
    }
    metrics     = [ordered]@{
        health_score            = $mScore
        free_ram_mb             = $mFreeRam
        total_ram_gb            = $mTotalRam
        commit_pct              = Get-Prop $mem 'commit_pct'
        pages_per_sec           = Get-Prop $mem 'pages_per_sec'
        mem_comp_mb             = Get-Prop $mem 'mem_comp_mb'
        c_free_gb               = $mCFreeGb
        c_free_pct              = $mCFreePct
        idle_cpu_avg_pct        = Get-Prop $cpu 'avg_cpu_pct'
        idle_cpu_peak_pct       = Get-Prop $cpu 'peak_cpu_pct'
        boot_time_s             = $mBootS
        main_path_s             = Get-Prop $boot 'main_path_s'
        post_boot_s             = Get-Prop $boot 'post_boot_s'
        app_crashes             = Get-Prop $rel 'application_crashes'
        unexpected_shutdowns    = Get-Prop $rel 'unexpected_shutdowns'
        whea_errors             = Get-Prop $rel 'hardware_errors_whea'
        battery_full_charge_mwh = Get-Prop $bat 'full_charge_mwh'
        battery_wear_pct        = Get-Prop $bat 'wear_pct'
    }
    state       = $stateObj
}

$existing = @(Get-HistoryEntries -Path $HistoryPath -FilterUuid $null)
# Deduplicate by (run_id, kind) so re-running never creates duplicate rows
$filtered = @($existing | Where-Object {
    -not ((Get-Prop $_ 'run_id') -eq $effRunId -and (Get-Prop $_ 'kind') -eq $Kind)
})
$updated = @($filtered + @([PSCustomObject]$snapshot) | Sort-Object { [string](Get-Prop $_ 'timestamp') })

$wrapper = [ordered]@{
    hostname   = $effHost
    updated_at = (Get-Date).ToString('o')
    snapshots  = $updated
}
Write-AtomicJson -Path $HistoryPath -Object $wrapper
Write-Output "HISTORY_SAVED: $HistoryPath | Snapshot=$($snapshot.snapshot_id) | Total=$($updated.Count)"
