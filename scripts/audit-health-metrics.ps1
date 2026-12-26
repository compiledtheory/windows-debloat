#Requires -Version 5.1
<#
.SYNOPSIS
    Read-only diagnostic script for memory pressure, idle CPU utilization,
    reliability metrics, and laptop battery health.
.DESCRIPTION
    Locale-independent (WMI/CIM + Event Logs) and 100% read-only. Never modifies
    settings, files, services, or drivers. Use before and after maintenance for
    technically defensible comparisons (historical reliability events are baseline
    context only and must never be attributed to cleanup).
.EXAMPLE
    .\audit-health-metrics.ps1
.EXAMPLE
    .\audit-health-metrics.ps1 -CpuSampleSeconds 60 -DaysBack 30
.EXAMPLE
    .\audit-health-metrics.ps1 -CpuSampleSeconds 10 -DaysBack 7 -JsonOut .\health_before.json
#>
[CmdletBinding()]
param(
    [ValidateRange(5, 300)]
    [int]$CpuSampleSeconds = 60,

    [ValidateRange(1, 90)]
    [int]$DaysBack = 30,

    [string]$JsonOut
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

$result = [ordered]@{
    timestamp   = (Get-Date).ToString('o')
    hostname    = $env:COMPUTERNAME
    memory      = [ordered]@{}
    idle_cpu    = [ordered]@{}
    reliability = [ordered]@{}
    battery     = [ordered]@{}
    boot        = [ordered]@{}
    thermals    = [ordered]@{}
}

# ==============================================================================
# 1. MEMORY PRESSURE (Committed, Available, Pages/sec, Pagefile, Compression)
# ==============================================================================
Write-Output '=== 1. MEMORY PRESSURE ==='
$mem = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Memory -ErrorAction SilentlyContinue
$os  = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue

$committedMB   = if ($mem) { [math]::Round([double]$mem.CommittedBytes / 1MB, 1) } else { $null }
$commitLimitMB = if ($mem) { [math]::Round([double]$mem.CommitLimit / 1MB, 1) } else { $null }
$commitPct     = if ($mem -and $mem.CommitLimit -gt 0) { [math]::Round(([double]$mem.CommittedBytes / [double]$mem.CommitLimit) * 100, 1) } else { $null }
$availMB       = if ($mem) { [double]$mem.AvailableMBytes } elseif ($os) { [math]::Round($os.FreePhysicalMemory / 1024, 0) } else { $null }
$pagesPerSec   = if ($mem) { [int64]$mem.PagesPersec } else { $null }
$totalMB       = if ($os) { [math]::Round($os.TotalVisibleMemorySize / 1024, 1) } else { $null }

$pfList = @(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction SilentlyContinue | ForEach-Object {
    [ordered]@{
        name         = $_.Name
        allocated_mb = [int]$_.AllocatedBaseSize
        current_mb   = [int]$_.CurrentUsage
        peak_mb      = [int]$_.PeakUsage
    }
})

$memCompProc = Get-Process -Name 'Memory Compression' -ErrorAction SilentlyContinue
$memCompMB = if ($memCompProc) { [math]::Round($memCompProc.WorkingSet64 / 1MB, 1) } else { 0 }

$topMem = @(Get-Process -ErrorAction SilentlyContinue |
    Sort-Object WorkingSet64 -Descending |
    Select-Object -First 10 |
    ForEach-Object {
        [ordered]@{
            name       = $_.Name
            id         = $_.Id
            ram_mb     = [math]::Round($_.WorkingSet64 / 1MB, 1)
            private_mb = [math]::Round($_.PrivateMemorySize64 / 1MB, 1)
        }
    })

$result.memory = [ordered]@{
    total_ram_mb          = $totalMB
    available_mb          = $availMB
    committed_mb          = $committedMB
    commit_limit_mb       = $commitLimitMB
    commit_pct            = $commitPct
    pages_per_sec         = $pagesPerSec
    memory_compression_mb = $memCompMB
    pagefiles             = $pfList
    top_processes         = $topMem
}

Write-Output ("Total RAM: {0} MB | Available: {1} MB | Committed: {2} / {3} MB ({4}%)" -f $totalMB, $availMB, $committedMB, $commitLimitMB, $commitPct)
Write-Output ("Pages/sec: {0} | Memory Compression WorkingSet: {1} MB" -f $pagesPerSec, $memCompMB)
if ($pfList.Count -gt 0) {
    foreach ($pf in $pfList) {
        Write-Output ("Pagefile: {0} | Allocated={1} MB | Current={2} MB | Peak={3} MB" -f $pf.name, $pf.allocated_mb, $pf.current_mb, $pf.peak_mb)
    }
} else {
    Write-Output 'Pagefile: (none reported)'
}
Write-Output 'Top memory-consuming processes:'
$topMem | ForEach-Object { [PSCustomObject]$_ } | Format-Table -AutoSize

# ==============================================================================
# 2. IDLE CPU UTILIZATION (Fixed observation window)
# ==============================================================================
Write-Output ("=== 2. IDLE CPU UTILIZATION ({0}s window) ===" -f $CpuSampleSeconds)
$interval = 2
$samplesCount = [math]::Max(2, [int][math]::Floor($CpuSampleSeconds / $interval))
$cpuSamples = New-Object System.Collections.Generic.List[double]
$procCpuStart = @{}
Get-Process -ErrorAction SilentlyContinue | ForEach-Object {
    if ($null -ne $_.CPU) { $procCpuStart[$_.Id] = @{ Name = $_.Name; Cpu = [double]$_.CPU } }
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()
for ($i = 0; $i -lt $samplesCount; $i++) {
    $p = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction SilentlyContinue
    if ($p) {
        [void]$cpuSamples.Add([double]$p.PercentProcessorTime)
    }
    if ($i -lt ($samplesCount - 1)) { Start-Sleep -Seconds $interval }
}
$elapsedS = [math]::Round($sw.Elapsed.TotalSeconds, 1)

$avgCpu = if ($cpuSamples.Count -gt 0) { [math]::Round((($cpuSamples | Measure-Object -Average).Average), 1) } else { $null }
$peakCpu = if ($cpuSamples.Count -gt 0) { [math]::Round((($cpuSamples | Measure-Object -Maximum).Maximum), 1) } else { $null }

$cpuCount = [Environment]::ProcessorCount
$procDeltas = New-Object System.Collections.Generic.List[object]
Get-Process -ErrorAction SilentlyContinue | ForEach-Object {
    if ($null -ne $_.CPU -and $procCpuStart.ContainsKey($_.Id)) {
        $delta = [double]$_.CPU - $procCpuStart[$_.Id].Cpu
        if ($delta -gt 0.05) {
            $pct = if ($elapsedS -gt 0 -and $cpuCount -gt 0) { [math]::Round(($delta / ($elapsedS * $cpuCount)) * 100, 2) } else { $null }
            [void]$procDeltas.Add([PSCustomObject]@{
                name      = $_.Name
                id        = $_.Id
                cpu_s     = [math]::Round($delta, 2)
                avg_pct   = $pct
            })
        }
    }
}
$topBgCpu = @($procDeltas | Sort-Object cpu_s -Descending | Select-Object -First 10)

$result.idle_cpu = [ordered]@{
    window_seconds   = $elapsedS
    sample_count     = $cpuSamples.Count
    avg_cpu_pct      = $avgCpu
    peak_cpu_pct     = $peakCpu
    samples          = @($cpuSamples)
    workload_warning = $(
        $activeHeavy = @($topBgCpu | Where-Object { $_.name -match 'Code|Antigravity|brave|chrome|msedge|firefox|devenv|OBS|Resolve|Photoshop|Lightroom|steam' -and $_.avg_pct -ge 1.0 })
        if ($avgCpu -ge 15 -or $activeHeavy.Count -gt 0 -or $elapsedS -lt 30) {
            $reasons = @()
            if ($elapsedS -lt 30) { $reasons += "short ${elapsedS}s window (< 60s recommended)" }
            if ($avgCpu -ge 15) { $reasons += "elevated avg CPU ($avgCpu%)" }
            if ($activeHeavy.Count -gt 0) { $reasons += "active foreground/user apps detected ($((@($activeHeavy | ForEach-Object { $_.name } | Select-Object -Unique)) -join ', '))" }
            "Not a clean idle baseline: " + ($reasons -join '; ') + "."
        } else { $null }
    )
    top_consumers    = $topBgCpu
}

Write-Output ("Window: {0}s ({1} samples) | Avg CPU: {2}% | Peak CPU: {3}%" -f $elapsedS, $cpuSamples.Count, $avgCpu, $peakCpu)
if ($topBgCpu.Count -gt 0) {
    Write-Output 'Top background CPU consumers during window:'
    $topBgCpu | Format-Table -AutoSize
} else {
    Write-Output 'No processes consumed > 0.05s CPU during the observation window.'
}

# ==============================================================================
# 3. RELIABILITY METRICS (Historical window: context only)
# ==============================================================================
Write-Output ("=== 3. RELIABILITY METRICS (last {0} days - baseline context only) ===" -f $DaysBack)
$cutoff = (Get-Date).AddDays(-$DaysBack)

$appCrashes = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error'; Id = 1000; StartTime = $cutoff } -ErrorAction SilentlyContinue)
$appHangs   = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Hang';  Id = 1002; StartTime = $cutoff } -ErrorAction SilentlyContinue)
$winCrashes = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; Id = 1001; StartTime = $cutoff } -ErrorAction SilentlyContinue)
$unexpShut  = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $cutoff } -ErrorAction SilentlyContinue)
$hwErrors   = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; StartTime = $cutoff } -ErrorAction SilentlyContinue)
$critSys    = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1; StartTime = $cutoff } -ErrorAction SilentlyContinue)

# Group application crashes by executable with publisher, recurring flag, and installed status
$crashGroups = @{}
foreach ($ev in $appCrashes) {
    $msg = [string]$ev.Message
    $exe = 'Unknown'
    $modPath = $null
    if ($msg -match '(?i)(?:Faulting application name|Nazwa aplikacji powoduj.cej b..d):\s*([^\r\n,]+)') {
        $exe = $Matches[1].Trim()
    }
    if ($msg -match '(?i)(?:Faulting application path|.cie.ka aplikacji powoduj.cej b..d):\s*([^\r\n]+)') {
        $modPath = $Matches[1].Trim()
    }
    if (-not $crashGroups.ContainsKey($exe)) {
        $crashGroups[$exe] = [ordered]@{
            exe       = $exe
            path      = $modPath
            count     = 0
            latest    = $ev.TimeCreated
        }
    }
    $crashGroups[$exe].count++
    if ($ev.TimeCreated -gt $crashGroups[$exe].latest) {
        $crashGroups[$exe].latest = $ev.TimeCreated
        if ($modPath) { $crashGroups[$exe].path = $modPath }
    }
}

$crashBreakdown = @(foreach ($k in ($crashGroups.Keys | Sort-Object { $crashGroups[$_].count } -Descending)) {
    $cg = $crashGroups[$k]
    $foundPath = $null
    if ($cg.path -and (Test-Path -LiteralPath $cg.path)) { $foundPath = $cg.path }
    if (-not $foundPath -and $cg.exe -ne 'Unknown') {
        foreach ($d in @("$env:SystemRoot\System32", "$env:SystemRoot\SysWOW64")) {
            $cand = Join-Path $d $cg.exe
            if (Test-Path -LiteralPath $cand) { $foundPath = $cand; break }
        }
    }
    $pub = 'Unknown'
    if ($foundPath) {
        try {
            $vi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($foundPath)
            if ($vi.CompanyName) { $pub = $vi.CompanyName.Trim() }
        } catch {}
    }
    [ordered]@{
        executable = $cg.exe
        publisher  = $pub
        count      = $cg.count
        latest     = $cg.latest.ToString('yyyy-MM-dd HH:mm')
        recurring  = ($cg.count -ge 2)
        installed  = [bool]$foundPath
    }
})

$relSummary = [ordered]@{
    days_back            = $DaysBack
    application_crashes  = $appCrashes.Count
    application_hangs    = $appHangs.Count
    windows_crashes      = $winCrashes.Count
    unexpected_shutdowns = $unexpShut.Count
    hardware_errors_whea = $hwErrors.Count
    critical_sys_events  = $critSys.Count
    crash_breakdown      = $crashBreakdown
}
$result.reliability = $relSummary

[PSCustomObject]$relSummary | Format-List
if ($appCrashes.Count -gt 0) {
    Write-Output 'Most recent application crashes (up to 5):'
    $appCrashes | Select-Object -First 5 TimeCreated, @{N='Detail';E={ ($_.Message -replace '\s+',' ').Substring(0, [math]::Min(160, ($_.Message -replace '\s+',' ').Length)) }} | Format-Table -Wrap -AutoSize
}

# ==============================================================================
# 4. BATTERY HEALTH (Laptops)
# ==============================================================================
Write-Output '=== 4. BATTERY HEALTH ==='
$batts = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
if ($batts.Count -eq 0) {
    $result.battery = [ordered]@{ present = $false }
    Write-Output 'No battery detected (desktop or battery not reported).'
} else {
    $b = $batts[0]
    $static = Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -ErrorAction SilentlyContinue | Select-Object -First 1
    $full   = Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -ErrorAction SilentlyContinue | Select-Object -First 1
    $cycle  = Get-CimInstance -Namespace root\wmi -ClassName BatteryCycleCount -ErrorAction SilentlyContinue | Select-Object -First 1
    $statWmi = Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus -ErrorAction SilentlyContinue | Select-Object -First 1

    $designMWh = if ($static -and $static.DesignedCapacity -gt 0) { [int]$static.DesignedCapacity } else { $null }
    $fullMWh   = if ($full -and $full.FullChargedCapacity -gt 0) { [int]$full.FullChargedCapacity } else { $null }
    $wearPct   = if ($designMWh -and $fullMWh) { [math]::Round((1 - ($fullMWh / $designMWh)) * 100, 1) } else { $null }
    $cycles    = if ($cycle -and $cycle.CycleCount -gt 0) { [int]$cycle.CycleCount } else { $null }
    $onAc      = if ($statWmi) { [bool]$statWmi.PowerOnline } else { $null }

    $statusMap = @{
        1 = 'Discharging'; 2 = 'On AC'; 3 = 'Fully Charged'; 4 = 'Low'; 5 = 'Critical'
        6 = 'Charging'; 7 = 'Charging (High)'; 8 = 'Charging (Low)'; 9 = 'Charging (Critical)'
    }
    $statusText = if ($statusMap.ContainsKey([int]$b.BatteryStatus)) { $statusMap[[int]$b.BatteryStatus] } else { "Code $($b.BatteryStatus)" }

    $result.battery = [ordered]@{
        present              = $true
        name                 = $b.Name
        status               = $statusText
        on_ac_power          = $onAc
        charge_pct           = [int]$b.EstimatedChargeRemaining
        design_capacity_mwh  = $designMWh
        full_charge_mwh      = $fullMWh
        wear_pct             = $wearPct
        cycle_count          = $cycles
    }

    Write-Output ("Battery: {0} | Status: {1} | OnAC: {2} | Charge: {3}%" -f $b.Name, $statusText, $onAc, $b.EstimatedChargeRemaining)
    Write-Output ("Design Capacity: {0} mWh | Full Charge Capacity: {1} mWh | Wear: {2}% | Cycles: {3}" -f `
        $(if ($designMWh) { $designMWh } else { 'N/A' }),
        $(if ($fullMWh) { $fullMWh } else { 'N/A' }),
        $(if ($null -ne $wearPct) { $wearPct } else { 'N/A' }),
        $(if ($null -ne $cycles) { $cycles } else { 'N/A' }))
}

# ==============================================================================
# 5. BOOT TIME & UPTIME (Diagnostics-Performance Event ID 100)
# ==============================================================================
Write-Output '=== 5. BOOT TIME & UPTIME ==='
$lastBoot = if ($os -and $os.LastBootUpTime) { $os.LastBootUpTime } else { $null }
$uptimeStr = if ($lastBoot) {
    $ut = (Get-Date) - $lastBoot
    '{0}d {1}h {2}m' -f $ut.Days, $ut.Hours, $ut.Minutes
} else { 'N/A' }

$bootHistory = New-Object System.Collections.Generic.List[object]
$bootEvents = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100 } -MaxEvents 5 -ErrorAction SilentlyContinue)
foreach ($ev in $bootEvents) {
    try {
        [xml]$xml = $ev.ToXml()
        $dataMap = @{}
        foreach ($d in $xml.Event.EventData.Data) {
            if ($d.Name) { $dataMap[$d.Name] = $d.'#text' }
        }
        $btMs = if ($dataMap.ContainsKey('BootTime')) { [int64]$dataMap['BootTime'] } else { $null }
        $mainMs = if ($dataMap.ContainsKey('MainPathBootTime')) { [int64]$dataMap['MainPathBootTime'] } else { $null }
        $postMs = if ($dataMap.ContainsKey('BootPostBootTime')) { [int64]$dataMap['BootPostBootTime'] } else { $null }
        if ($null -ne $btMs) {
            [void]$bootHistory.Add([ordered]@{
                timestamp    = $ev.TimeCreated.ToString('yyyy-MM-dd HH:mm')
                boot_s       = [math]::Round($btMs / 1000, 1)
                main_path_s  = if ($null -ne $mainMs) { [math]::Round($mainMs / 1000, 1) } else { $null }
                post_boot_s  = if ($null -ne $postMs) { [math]::Round($postMs / 1000, 1) } else { $null }
            })
        }
    } catch {}
}

$bootHistOrdered = @()
for ($i = $bootHistory.Count - 1; $i -ge 0; $i--) {
    $bootHistOrdered += $bootHistory[$i]
}
$latestBoot = if ($bootHistory.Count -gt 0) { $bootHistory[0] } else { $null }

$result.boot = [ordered]@{
    last_boot_time = if ($lastBoot) { $lastBoot.ToString('yyyy-MM-dd HH:mm') } else { $null }
    uptime         = $uptimeStr
    events_found   = $bootHistory.Count
    latest_boot_s  = if ($latestBoot) { $latestBoot.boot_s } else { $null }
    main_path_s    = if ($latestBoot) { $latestBoot.main_path_s } else { $null }
    post_boot_s    = if ($latestBoot) { $latestBoot.post_boot_s } else { $null }
    history        = $bootHistOrdered
}

Write-Output ("Last Boot: {0} | Uptime: {1}" -f $(if ($lastBoot) { $lastBoot.ToString('yyyy-MM-dd HH:mm') } else { 'N/A' }), $uptimeStr)
if ($latestBoot) {
    Write-Output ("Latest Boot Time: {0}s (Main Path: {1}s | Post-Boot: {2}s) | History events: {3}" -f $latestBoot.boot_s, $latestBoot.main_path_s, $latestBoot.post_boot_s, $bootHistory.Count)
} else {
    Write-Output 'Diagnostics-Performance Event ID 100 unavailable (requires elevation or log enabled).'
}

# ==============================================================================
# 6. THERMALS (CPU & GPU - Read-Only)
# ==============================================================================
Write-Output '=== 6. THERMALS (CPU & GPU) ==='
$cpuTempC = $null
$cpuSource = $null
$gpuTempC = $null
$gpuName = $null
$gpuSource = $null
$gpuUtilPct = $null
$thermalZones = New-Object System.Collections.Generic.List[object]

# 6a. Prefer LibreHardwareMonitor / OpenHardwareMonitor WMI if already running
foreach ($hwNs in @('root/LibreHardwareMonitor', 'root/OpenHardwareMonitor')) {
    try {
        $hwSensors = @(Get-CimInstance -Namespace $hwNs -ClassName Sensor -Filter "SensorType='Temperature'" -ErrorAction SilentlyContinue)
        if ($hwSensors.Count -gt 0) {
            if ($null -eq $cpuTempC) {
                $cpuSensor = $hwSensors | Where-Object { $_.Name -match 'CPU Package|Core \(Tctl/Tdie\)|Core Average|CPU Core' } | Select-Object -First 1
                if (-not $cpuSensor) { $cpuSensor = $hwSensors | Where-Object { $_.Parent -match 'cpu' -and $_.Name -notmatch 'Distance' } | Select-Object -First 1 }
                if ($cpuSensor -and $cpuSensor.Value -gt 0 -and $cpuSensor.Value -lt 130) {
                    $cpuTempC = [math]::Round([double]$cpuSensor.Value, 1)
                    $cpuSource = "$($hwNs.Split('/')[1]): $($cpuSensor.Name)"
                }
            }
            if ($null -eq $gpuTempC) {
                $gpuSensor = $hwSensors | Where-Object { $_.Name -match 'GPU Core|GPU Edge|GPU Hot Spot' } | Select-Object -First 1
                if (-not $gpuSensor) { $gpuSensor = $hwSensors | Where-Object { $_.Parent -match 'gpu' } | Select-Object -First 1 }
                if ($gpuSensor -and $gpuSensor.Value -gt 0 -and $gpuSensor.Value -lt 130) {
                    $gpuTempC = [math]::Round([double]$gpuSensor.Value, 1)
                    $gpuSource = "$($hwNs.Split('/')[1]): $($gpuSensor.Name)"
                }
            }
        }
    } catch {}
}

# 6b. CPU / ACPI Thermal Zone fallback (read-only)
try {
    $acpiZones = @(Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction SilentlyContinue)
    foreach ($z in $acpiZones) {
        if ($z.CurrentTemperature -gt 2000) {
            $c = [math]::Round(($z.CurrentTemperature / 10.0) - 273.15, 1)
            if ($c -gt 0 -and $c -lt 130) {
                [void]$thermalZones.Add([ordered]@{ name = [string]$z.InstanceName; temp_c = $c; source = 'MSAcpi_ThermalZoneTemperature' })
            }
        }
    }
} catch {}

if ($thermalZones.Count -eq 0) {
    try {
        $perfZones = @(Get-CimInstance -ClassName Win32_PerfFormattedData_Counters_ThermalZoneInformation -ErrorAction SilentlyContinue)
        foreach ($z in $perfZones) {
            $raw = if ($z.HighPrecisionTemperature -gt 2000) { $z.HighPrecisionTemperature / 10.0 } elseif ($z.Temperature -gt 200) { [double]$z.Temperature } else { $null }
            if ($null -ne $raw) {
                $c = [math]::Round($raw - 273.15, 1)
                if ($c -gt 0 -and $c -lt 130) {
                    [void]$thermalZones.Add([ordered]@{ name = [string]$z.Name; temp_c = $c; source = 'ThermalZoneInformation' })
                }
            }
        }
    } catch {}
}

if ($null -eq $cpuTempC -and $thermalZones.Count -gt 0) {
    $maxZone = $thermalZones | Sort-Object { $_.temp_c } -Descending | Select-Object -First 1
    $cpuTempC = $maxZone.temp_c
    $cpuSource = "ACPI Thermal Zone ($($maxZone.name))"
}

# 6c. NVIDIA GPU via nvidia-smi (if installed)
if ($null -eq $gpuTempC) {
    try {
        $nvsmi = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
        if ($nvsmi) {
            $nvLines = @(& $nvsmi.Source --query-gpu=name,temperature.gpu,utilization.gpu --format=csv,noheader,nounits 2>$null)
            $nvOut = if ($nvLines.Count -gt 0) { [string]$nvLines[0] } else { $null }
            if ($LASTEXITCODE -eq 0 -and $nvOut) {
                $parts = ($nvOut -split ',') | ForEach-Object { $_.Trim() }
                if ($parts.Count -ge 2) {
                    $parsedTemp = 0.0
                    if ([double]::TryParse($parts[1], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedTemp) -and $parsedTemp -gt 0 -and $parsedTemp -lt 130) {
                        $gpuName = $parts[0]
                        $gpuTempC = [math]::Round($parsedTemp, 1)
                        $gpuSource = 'nvidia-smi'
                        $parsedUtil = 0.0
                        if ($parts.Count -ge 3 -and [double]::TryParse($parts[2], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedUtil)) {
                            $gpuUtilPct = [math]::Round($parsedUtil, 0)
                        }
                    }
                }
            }
        }
    } catch {}
}

if (-not $gpuName) {
    try {
        $vc = Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($vc) { $gpuName = [string]$vc.Name }
    } catch {}
}

$thermalsAvailable = ($null -ne $cpuTempC) -or ($null -ne $gpuTempC)
$thermalNote = if ($cpuSource -like 'ACPI*') {
    'CPU temp uses the motherboard ACPI thermal zone (may differ from per-core package temp).'
} elseif (-not $thermalsAvailable) {
    'No readable temperature sensors exposed (ACPI requires elevation; GPU needs nvidia-smi or LibreHardwareMonitor).'
} else {
    $null
}

$thermalZonesArr = @($thermalZones.ToArray())
$thermalObj = [ordered]@{
    available    = $thermalsAvailable
    cpu_temp_c   = $cpuTempC
    cpu_source   = $cpuSource
    gpu_temp_c   = $gpuTempC
    gpu_name     = $gpuName
    gpu_source   = $gpuSource
    gpu_util_pct = $gpuUtilPct
    zones        = $thermalZonesArr
    note         = $thermalNote
}
if ($result.Contains('thermals')) { $result.Remove('thermals') }
$result.Add('thermals', $thermalObj)

Write-Output ("CPU Temp: {0} | Source: {1}" -f $(if ($null -ne $cpuTempC) { "$cpuTempC C" } else { 'N/A' }), $(if ($cpuSource) { $cpuSource } else { 'unavailable' }))
Write-Output ("GPU Temp: {0} | GPU: {1} | Source: {2}" -f $(if ($null -ne $gpuTempC) { "$gpuTempC C" } else { 'N/A' }), $(if ($gpuName) { $gpuName } else { 'N/A' }), $(if ($gpuSource) { $gpuSource } else { 'unavailable' }))
if ($thermalNote) { Write-Output "Note: $thermalNote" }

if ($JsonOut) {
    $resolvedOut = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonOut)
    $parent = Split-Path -Parent $resolvedOut
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -Path $parent -ItemType Directory -Force | Out-Null
    }
    $json = $result | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText($resolvedOut, $json, (New-Object Text.UTF8Encoding($false)))
    Write-Output ("`n[OK] JSON metrics saved to: {0}" -f $resolvedOut)
}

Write-Output "`n=== HEALTH_METRICS_AUDIT_DONE ==="
