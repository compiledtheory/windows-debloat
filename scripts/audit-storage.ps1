#Requires -Version 5.1
<#
.SYNOPSIS
    Default, read-only storage diagnostics check (performance, SMART, NTFS, partitions).
.DESCRIPTION
    Collects physical disk info, SMART/reliability attributes where exposed by hardware,
    SSD remaining life estimate (explicitly labeled when unsupported), live disk response
    times and read/write throughput, partition/filesystem info, and recent NTFS/storage
    Event Log errors or warnings.

    Note: SMART and vendor-specific health indicators are NOT guarantees against
    sudden drive failure. Unsupported metrics are explicitly labeled.
.EXAMPLE
    .\audit-storage.ps1
.EXAMPLE
    .\audit-storage.ps1 -JsonOut .\storage_diag.json
#>
[CmdletBinding()]
param(
    [string]$JsonOut,
    [ValidateRange(1, 90)]
    [int]$DaysBack = 30
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

$note = 'SMART and vendor-specific health indicators are best-effort signals, not guarantees against sudden drive failure. Unsupported metrics are explicitly labeled.'

# --- 1. Physical Disks & SMART / Reliability Counters ---
$disksList = New-Object System.Collections.Generic.List[object]
$physDisks = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
foreach ($pd in $physDisks) {
    $rel = $null
    $relErr = $null
    try {
        $rel = $pd | Get-StorageReliabilityCounter -ErrorAction Stop
    } catch {
        $relErr = 'Unsupported / requires elevation'
    }

    $wear = if ($rel -and $null -ne $rel.Wear) { [int]$rel.Wear } else { $null }
    $ssdLife = if ($null -ne $wear -and $pd.MediaType -eq 'SSD') {
        $rem = [math]::Max(0, 100 - $wear)
        "$rem% remaining (wear $wear%)"
    } elseif ($pd.MediaType -eq 'SSD') {
        'Unsupported (not exposed by hardware)'
    } else {
        'N/A (non-SSD)'
    }

    $tempC = if ($rel -and $null -ne $rel.Temperature -and $rel.Temperature -gt 0) { [int]$rel.Temperature } else { $null }
    $poh   = if ($rel -and $null -ne $rel.PowerOnHours -and $rel.PowerOnHours -gt 0) { [int]$rel.PowerOnHours } else { $null }

    [void]$disksList.Add([PSCustomObject]@{
        friendly_name     = [string]$pd.FriendlyName
        media_type        = [string]$pd.MediaType
        bus_type          = [string]$pd.BusType
        size_gb           = [math]::Round([double]$pd.Size / 1GB, 1)
        health_status     = [string]$pd.HealthStatus
        operational       = [string]$pd.OperationalStatus
        temperature_c     = if ($null -ne $tempC) { "$tempC C" } else { 'Unsupported' }
        power_on_hours    = if ($null -ne $poh) { "$poh h" } else { 'Unsupported' }
        read_errors_total = if ($rel -and $null -ne $rel.ReadErrorsTotal) { [string]$rel.ReadErrorsTotal } else { 'Unsupported' }
        read_errors_uncor = if ($rel -and $null -ne $rel.ReadErrorsUncorrected) { [string]$rel.ReadErrorsUncorrected } else { 'Unsupported' }
        write_errors      = if ($rel -and $null -ne $rel.WriteErrorsTotal) { [string]$rel.WriteErrorsTotal } else { 'Unsupported' }
        ssd_life          = $ssdLife
        wear_pct          = $wear
        smart_note        = if ($relErr) { $relErr } else { 'OK (best-effort only)' }
    })
}

# --- 2. Disk Response Times & Read/Write Throughput (locale-independent) ---
$perfSamples = New-Object System.Collections.Generic.List[object]
for ($s = 0; $s -lt 3; $s++) {
    $rows = @(Get-CimInstance -ClassName Win32_PerfFormattedData_PerfDisk_PhysicalDisk -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne '_Total' })
    foreach ($r in $rows) {
        [void]$perfSamples.Add([PSCustomObject]@{
            name        = [string]$r.Name
            read_ms     = [math]::Round([double]$r.AvgDisksecPerRead * 1000, 2)
            write_ms    = [math]::Round([double]$r.AvgDisksecPerWrite * 1000, 2)
            read_mb_s   = [math]::Round([double]$r.DiskReadBytesPersec / 1MB, 2)
            write_mb_s  = [math]::Round([double]$r.DiskWriteBytesPersec / 1MB, 2)
            disk_pct    = [int]$r.PercentDiskTime
            queue_len   = [int]$r.CurrentDiskQueueLength
        })
    }
    if ($s -lt 2) { Start-Sleep -Milliseconds 600 }
}

$perfList = @($perfSamples | Group-Object -Property name | ForEach-Object {
    $grp = $_.Group
    [PSCustomObject]@{
        name        = $_.Name
        avg_read_ms = [math]::Round(($grp | Measure-Object -Property read_ms -Average).Average, 2)
        avg_write_ms= [math]::Round(($grp | Measure-Object -Property write_ms -Average).Average, 2)
        read_mb_s   = [math]::Round(($grp | Measure-Object -Property read_mb_s -Average).Average, 2)
        write_mb_s  = [math]::Round(($grp | Measure-Object -Property write_mb_s -Average).Average, 2)
        avg_pct     = [math]::Round(($grp | Measure-Object -Property disk_pct -Average).Average, 1)
        max_queue   = [int]($grp | Measure-Object -Property queue_len -Maximum).Maximum
    }
})

# --- 3. Partitions & Filesystem Information ---
$volumesList = New-Object System.Collections.Generic.List[object]
$vols = @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.Size -gt 0 -and ($_.DriveLetter -or $_.DriveType -eq 'Fixed') })
foreach ($v in $vols) {
    $szGb = [math]::Round([double]$v.Size / 1GB, 2)
    $frGb = [math]::Round([double]$v.SizeRemaining / 1GB, 2)
    $frPct = if ($v.Size -gt 0) { [math]::Round(($v.SizeRemaining / $v.Size) * 100, 1) } else { $null }
    [void]$volumesList.Add([PSCustomObject]@{
        drive      = if ($v.DriveLetter) { "$($v.DriveLetter):" } else { '(no letter)' }
        label      = [string]$v.FileSystemLabel
        filesystem = [string]$v.FileSystem
        drive_type = [string]$v.DriveType
        health     = [string]$v.HealthStatus
        size_gb    = $szGb
        free_gb    = $frGb
        free_pct   = $frPct
    })
}

# --- 4. NTFS & Storage Reliability Events ---
$since = (Get-Date).AddDays(-$DaysBack)
$providers = @('Ntfs', 'disk', 'storahci', 'stornvme', 'atapi', 'partmgr', 'volsnap')
$eventsList = New-Object System.Collections.Generic.List[object]
$ntfsErrCount = 0
$storageErrCount = 0
$eventsError = $null

try {
    $rawEv = @(Get-WinEvent -FilterHashtable @{
        LogName      = 'System'
        ProviderName = $providers
        Level        = @(1, 2, 3)
        StartTime    = $since
    } -MaxEvents 25 -ErrorAction Stop)
    foreach ($ev in $rawEv) {
        $prov = [string]$ev.ProviderName
        if ($prov -eq 'Ntfs') { $ntfsErrCount++ } else { $storageErrCount++ }
        $msgOne = (([string]$ev.Message) -replace '\s+', ' ').Trim()
        if ($msgOne.Length -gt 200) { $msgOne = $msgOne.Substring(0, 200) + '...' }
        [void]$eventsList.Add([PSCustomObject]@{
            time     = ([datetime]$ev.TimeCreated).ToString('yyyy-MM-dd HH:mm')
            provider = $prov
            id       = [int]$ev.Id
            level    = [string]$ev.LevelDisplayName
            message  = $msgOne
        })
    }
} catch {
    # Get-WinEvent throws "No events were found" when query matches 0 rows
    if ($_.Exception.Message -notmatch 'No events were found|Nie znaleziono') {
        $eventsError = "Unavailable ($($_.Exception.Message.Trim()))"
    }
}

$result = [PSCustomObject]@{
    timestamp = (Get-Date).ToString('o')
    hostname  = $env:COMPUTERNAME
    days_back = $DaysBack
    note      = $note
    events_error = $eventsError
    summary   = [PSCustomObject]@{
        disk_count         = $disksList.Count
        volume_count       = $volumesList.Count
        ntfs_event_count   = if ($eventsError) { $null } else { $ntfsErrCount }
        storage_event_count= if ($eventsError) { $null } else { $storageErrCount }
        total_events       = if ($eventsError) { $null } else { $eventsList.Count }
    }
    disks       = $disksList.ToArray()
    performance = $perfList
    volumes     = $volumesList.ToArray()
    events      = $eventsList.ToArray()
}

Write-Output '=== STORAGE DIAGNOSTICS (READ-ONLY) ==='
Write-Output "Note: $note"
Write-Output ("Disks: {0} | Volumes: {1} | NTFS Events ({2}d): {3} | Storage Events ({2}d): {4}" -f `
    $disksList.Count, $volumesList.Count, $DaysBack, $ntfsErrCount, $storageErrCount)
if ($disksList.Count -gt 0) {
    $disksList | Format-Table friendly_name, media_type, bus_type, size_gb, health_status, temperature_c, ssd_life -AutoSize
}
if ($perfList.Count -gt 0) {
    $perfList | Format-Table name, avg_read_ms, avg_write_ms, read_mb_s, write_mb_s, avg_pct, max_queue -AutoSize
}

if ($JsonOut) {
    $resolvedOut = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonOut)
    $parent = Split-Path -Parent $resolvedOut
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $jsonText = $result | ConvertTo-Json -Depth 7 -ErrorAction Stop
    [System.IO.File]::WriteAllText($resolvedOut, [string]$jsonText, (New-Object System.Text.UTF8Encoding($false)))
    Write-Output "[OK] Storage diagnostics JSON saved to: $resolvedOut"
}

Write-Output '=== STORAGE_DIAG_DONE ==='
