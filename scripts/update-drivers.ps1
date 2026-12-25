#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Universal, built-in Windows Update driver updater (works locally and over SSH).
.DESCRIPTION
    Uses the native Windows Update Agent COM API (Microsoft.Update.Session) with
    zero third-party modules. Because WUA blocks Download()/Install() from remote
    SSH/WinRM tokens (E_ACCESSDENIED), this script executes the download/install
    phase via a short-lived local SYSTEM scheduled task, polls until completion
    with a timeout guard, and cleans up the task afterward.

    Safety guards:
    - Never auto-reboots; reports RebootRequired at the end.
    - Firmware/BIOS updates are excluded by default (-IncludeFirmware to opt in)
      and automatically skipped on laptops running on battery power.
    - Snapshots existing driver versions before installation and writes a clear
      Before -> After JSON report (previous OEM .inf packages remain in
      DriverStore for rollback via Device Manager / pnputil).
    - Supports -DryRun, -IncludePattern, and -ExcludePattern.
.EXAMPLE
    .\update-drivers.ps1 -DryRun -IncludeFirmware
.EXAMPLE
    .\update-drivers.ps1 -IncludePattern 'Display|Net|ASUS|DTS|Firmware' -IncludeFirmware
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$IncludeFirmware,
    [switch]$OfflineOnly,
    [string]$IncludePattern = '',
    [string]$ExcludePattern = '',
    [string]$ReportRoot = ([Environment]::GetFolderPath('Desktop')),
    [int]$TimeoutSeconds = 600
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'
if ($env:WINDEBLOAT_AUDIT_ONLY -eq '1') {
    Write-Output "[ERROR] [AUDIT-ONLY-GUARD] update-drivers.ps1 refused to run while AuditOnly mode is active."
    exit 2
}

# 1. Check AC Power status (for Firmware safety guard)
# Use root\wmi BatteryStatus.PowerOnline first — accurate even when battery is
# 100% charged or held at 60/80% by OEM Battery Health Charging (ASUS/Lenovo).
$batteries = @(Get-CimInstance Win32_Battery)
$onAC = $true
if ($batteries.Count -gt 0) {
    $wmiBatt = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus)
    if ($wmiBatt.Count -gt 0) {
        $onAC = [bool]($wmiBatt | Where-Object { $_.PowerOnline -eq $true })
    } else {
        $onAC = [bool]($batteries | Where-Object { $_.BatteryStatus -in 2,3,6,7,8,9 })
    }
}
Write-Output ("=== POWER CHECK: BatteryPresent={0} | OnACPower={1} ===" -f ($batteries.Count -gt 0), $onAC)

# 2. Ensure Windows Update service (wuauserv) is running
$wuSvc = Get-Service -Name wuauserv
if ($wuSvc -and $wuSvc.Status -ne 'Running') {
    Start-Service -Name wuauserv
}

# 2B. Snapshot existing driver versions (preserved for before/after report & rollback reference)
function Get-DriverSnapshot {
    Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.DeviceName -and $_.DriverVersion } |
        Select-Object DeviceID, DeviceClass, DeviceName, DriverProviderName, DriverVersion, InfName,
            @{N='DriverDate';E={ if ($_.DriverDate) { $_.DriverDate.ToString('yyyy-MM-dd') } else { 'unknown' } }}
}
$driversBefore = @()
if (-not $DryRun) {
    $driversBefore = @(Get-DriverSnapshot)
    Write-Output ("=== DRIVER SNAPSHOT: Captured {0} installed driver(s) before update ===" -f $driversBefore.Count)
}

# 3. Build worker script to run as local SYSTEM (works identically locally and over SSH)
$runId = [guid]::NewGuid().ToString('N').Substring(0, 8)
$workDir = 'C:\Windows\Temp\ag_drv_' + $runId
New-Item -Path $workDir -ItemType Directory -Force | Out-Null
$workerPs1 = Join-Path $workDir 'worker.ps1'
$logFile   = Join-Path $workDir 'output.log'
$doneFile  = Join-Path $workDir 'done.flag'
$taskName  = "AG_DriverUpdate_$runId"

$allowFirmware = ($IncludeFirmware.IsPresent -and $onAC)
if ($IncludeFirmware -and -not $onAC) {
    Write-Output "[WARN] -IncludeFirmware requested, but laptop is on BATTERY power. Skipping Firmware updates for safety."
}

$workerBody = @"
`$ErrorActionPreference = 'Continue'
`$log = '$logFile'
function Log(`$msg) {
    `$line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), `$msg
    Add-Content -Path `$log -Value `$line -Encoding UTF8
}

try {
    `$dryRun        = `$$($DryRun.IsPresent)
    `$allowFirmware = `$$allowFirmware
    `$isOnline      = `$$(-not $OfflineOnly.IsPresent)
    `$incPattern    = '$($IncludePattern -replace "'","''")'
    `$excPattern    = '$($ExcludePattern -replace "'","''")'

    Log "Starting WUA driver search (Online=`$isOnline, AllowFirmware=`$allowFirmware, DryRun=`$dryRun)..."
    # Register Microsoft Update service (7971f918-...) so third-party & optional drivers are discoverable
    `$muServiceId = '7971f918-a847-4430-9279-4a52d1efe18d'
    try {
        `$sm = New-Object -ComObject Microsoft.Update.ServiceManager
        [void]`$sm.AddService2(`$muServiceId, 7, '')
    } catch {
        Log ("Note: AddService2 Microsoft Update returned: {0}" -f `$_.Exception.Message)
    }

    `$session  = New-Object -ComObject Microsoft.Update.Session
    `$searcher = `$session.CreateUpdateSearcher()
    `$searcher.ServerSelection = 3 # ssOthers (Microsoft Update)
    `$searcher.ServiceID = `$muServiceId
    `$searcher.SearchScope = 1     # MachineOnly
    `$searcher.Online = `$isOnline
    `$result = `$searcher.Search("IsInstalled=0 and Type='Driver' and IsHidden=0")
    Log ("Found {0} pending driver update(s) from Microsoft Update." -f `$result.Updates.Count)

    if (`$result.Updates.Count -eq 0) {
        Log "No pending driver updates available."
        exit 0
    }

    # Filter updates
    `$selected = New-Object -ComObject Microsoft.Update.UpdateColl
    `$selectedList = @()

    foreach (`$u in `$result.Updates) {
        `$title = `$u.Title
        `$cls   = `$u.DriverClass
        `$mfg   = `$u.DriverManufacturer
        `$dt    = if (`$u.DriverVerDate) { `$u.DriverVerDate.ToString('yyyy-MM-dd') } else { 'unknown' }

        if (`$cls -eq 'Firmware' -and -not `$allowFirmware) {
            Log "[SKIP-FIRMWARE] `$title (`$cls | `$dt)"
            continue
        }
        if (`$incPattern -and (`$title -notmatch `$incPattern -and `$cls -notmatch `$incPattern)) {
            Log "[SKIP-FILTER]   `$title (`$cls | `$dt)"
            continue
        }
        if (`$excPattern -and (`$title -match `$excPattern -or `$cls -match `$excPattern)) {
            Log "[SKIP-EXCLUDE]  `$title (`$cls | `$dt)"
            continue
        }

        if (-not `$u.EulaAccepted) { `$u.AcceptEula() }
        [void]`$selected.Add(`$u)
        `$selectedList += "`$title (`$cls | `$mfg | `$dt)"
        Log "[MATCH]         `$title (`$cls | `$mfg | `$dt)"
    }

    Log ("Selected {0} driver update(s) for installation." -f `$selected.Count)
    if (`$dryRun -or `$selected.Count -eq 0) {
        if (`$dryRun) { Log "[DRYRUN] No changes made." }
        exit 0
    }

    Log "Downloading selected driver updates..."
    `$downloader = `$session.CreateUpdateDownloader()
    `$downloader.Updates = `$selected
    `$dlResult = `$downloader.Download()
    Log ("Download finished. ResultCode={0} (2=Succeeded, 3=SucceededWithErrors)" -f `$dlResult.ResultCode)

    `$toInstall = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach (`$u in `$selected) {
        if (`$u.IsDownloaded) { [void]`$toInstall.Add(`$u) }
        else { Log ("[WARN] Not downloaded, skipping install: {0}" -f `$u.Title) }
    }

    if (`$toInstall.Count -eq 0) {
        Log "[ERR] No updates were downloaded successfully."
        exit 1
    }

    Log ("Installing {0} downloaded driver update(s)..." -f `$toInstall.Count)
    `$installer = `$session.CreateUpdateInstaller()
    `$installer.Updates = `$toInstall
    `$instResult = `$installer.Install()
    Log ("Install finished. ResultCode={0} (2=Succeeded, 3=SucceededWithErrors) | RebootRequired={1}" -f `$instResult.ResultCode, `$instResult.RebootRequired)

    for (`$i = 0; `$i -lt `$toInstall.Count; `$i++) {
        `$u = `$toInstall.Item(`$i)
        `$r = `$instResult.GetUpdateResult(`$i)
        Log ("  [{0}] ResultCode={1} HResult=0x{2:X8} :: {3}" -f `$i, `$r.ResultCode, `$r.HResult, `$u.Title)
    }
} catch {
    Log ("FATAL ERROR: {0}" -f `$_.Exception.Message)
} finally {
    Set-Content -Path '$doneFile' -Value 'DONE' -Encoding ASCII
}
"@

Set-Content -Path $workerPs1 -Value $workerBody -Encoding UTF8

# 4. Register & run one-shot SYSTEM scheduled task
$action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$workerPs1`""
$principal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Seconds $TimeoutSeconds)

Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $taskName

# 5. Wait for completion with timeout
$sw = [System.Diagnostics.Stopwatch]::StartNew()
while (-not (Test-Path -LiteralPath $doneFile) -and $sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
    Start-Sleep -Seconds 2
}

if (Test-Path -LiteralPath $logFile) {
    Get-Content -LiteralPath $logFile -Encoding UTF8 | ForEach-Object { Write-Output $_ }
} else {
    Write-Output "[ERR] Worker log file was not created."
}

if (-not (Test-Path -LiteralPath $doneFile)) {
    Write-Output "[TIMEOUT] Driver update task exceeded ${TimeoutSeconds}s; stopping task."
    Stop-ScheduledTask -TaskName $taskName
}

# 6. Cleanup scheduled task & temp folder
Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
Remove-Item -LiteralPath $workDir -Recurse -Force

# 7. Before -> After Driver Update Report (when not DryRun)
if (-not $DryRun -and $driversBefore.Count -gt 0) {
    $driversAfter = @(Get-DriverSnapshot)
    $beforeMap = @{}
    foreach ($d in $driversBefore) { if ($d.DeviceID) { $beforeMap[$d.DeviceID] = $d } }
    $changes = New-Object System.Collections.Generic.List[object]
    foreach ($d in $driversAfter) {
        if ($d.DeviceID -and $beforeMap.ContainsKey($d.DeviceID)) {
            $prev = $beforeMap[$d.DeviceID]
            if ($prev.DriverVersion -ne $d.DriverVersion -or $prev.InfName -ne $d.InfName) {
                [void]$changes.Add([PSCustomObject]@{
                    DeviceName    = $d.DeviceName
                    Class         = $d.DeviceClass
                    Provider      = $d.DriverProviderName
                    BeforeVersion = $prev.DriverVersion
                    BeforeDate    = $prev.DriverDate
                    BeforeInf     = $prev.InfName
                    AfterVersion  = $d.DriverVersion
                    AfterDate     = $d.DriverDate
                    AfterInf      = $d.InfName
                })
            }
        }
    }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $reportPath = Join-Path $ReportRoot "DriverUpdateReport_$stamp.json"
    [PSCustomObject]@{
        Timestamp       = (Get-Date).ToString('o')
        Computer        = $env:COMPUTERNAME
        DriversChanged  = $changes
        BeforeSnapshot  = $driversBefore
    } | ConvertTo-Json -Depth 4 | Out-File -FilePath $reportPath -Encoding UTF8

    Write-Output "`n=== DRIVER UPDATE REPORT ==="
    if ($changes.Count -gt 0) {
        $changes | Select-Object DeviceName, BeforeVersion, AfterVersion, BeforeInf, AfterInf | Format-Table -AutoSize
        Write-Output "Note: Previous OEM .inf packages remain in DriverStore (rollback via Device Manager -> Roll Back Driver)."
    } else {
        Write-Output "No active driver versions changed (reboot may be required for staged drivers to activate)."
    }
    Write-Output "[OK] Full driver snapshot & report saved: $reportPath"
}

Write-Output "=== DRIVER_UPDATE_DONE ==="
