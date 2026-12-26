#Requires -Version 5.1
<#
.SYNOPSIS
    Opt-in, time-bounded, read-only event-based Windows security monitoring audit.
.DESCRIPTION
    Inspects Security, Windows Defender Operational, and Windows Firewall logs over
    a bounded window (-DaysBack, default 30) for:
    - Failed logons (4625)
    - Successful remote logons (4624, LogonType 3 or 10)
    - Account lockouts (4740)
    - New local account creation (4720)
    - Special privilege assignments (4672)
    - Defender detections (1006, 1007, 1008, 1015, 1116, 1117)
    - Firewall configuration changes (2004, 2005, 2006, 2033, 2052)

    Explicitly records which event logs and exact time ranges were inspected, and
    reports Unavailable when a log is disabled or requires elevation (never false 0).
.EXAMPLE
    .\audit-security-events.ps1 -DaysBack 14
.EXAMPLE
    .\audit-security-events.ps1 -DaysBack 30 -JsonOut .\security_events.json
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 90)]
    [int]$DaysBack = 30,
    [ValidateRange(10, 200)]
    [int]$MaxPerCategory = 25,
    [string]$JsonOut
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'
. (Join-Path (Join-Path $PSScriptRoot 'lib') 'common.ps1')

$endTime   = Get-Date
$startTime = $endTime.AddDays(-$DaysBack)
$inspectedLogs = New-Object System.Collections.Generic.List[object]
$categories    = New-Object System.Collections.Generic.List[object]
$recentEvents  = New-Object System.Collections.Generic.List[object]

function Get-LogEventResult {
    param(
        [string]$LogName,
        [int[]]$Ids,
        [int]$MaxEvents = 200
    )
    $meta = [PSCustomObject]@{
        log_name    = $LogName
        start_time  = $startTime.ToString('yyyy-MM-dd HH:mm')
        end_time    = $endTime.ToString('yyyy-MM-dd HH:mm')
        status      = 'Inspected'
        events_read = 0
        error       = ''
    }
    try {
        $evts = @(Get-WinEvent -FilterHashtable @{
            LogName   = $LogName
            Id        = $Ids
            StartTime = $startTime
            EndTime   = $endTime
        } -MaxEvents $MaxEvents -ErrorAction Stop)
        $meta.events_read = $evts.Count
        [void]$inspectedLogs.Add($meta)
        return [PSCustomObject]@{ ok = $true; events = $evts; error = '' }
    } catch {
        $msg = $_.Exception.Message.Trim()
        if ($msg -match 'No events were found|Nie znaleziono') {
            $meta.status = 'Inspected (0 matches)'
            [void]$inspectedLogs.Add($meta)
            return [PSCustomObject]@{ ok = $true; events = @(); error = '' }
        }
        $meta.status = 'Unavailable'
        $meta.error  = $msg
        [void]$inspectedLogs.Add($meta)
        return [PSCustomObject]@{ ok = $false; events = @(); error = $msg }
    }
}

function Get-XmlDataField($Event, [string]$FieldName) {
    try {
        $xml = [xml]$Event.ToXml()
        $node = $xml.Event.EventData.Data | Where-Object { $_.Name -eq $FieldName } | Select-Object -First 1
        if ($node) { return [string]$node.'#text' }
    } catch { }
    return ''
}

function Add-SecCategory([string]$Name, [string]$LogName, [string]$Status, [Nullable[int]]$Count, [string]$Detail = '') {
    [void]$categories.Add([PSCustomObject]@{
        category = $Name
        log_name = $LogName
        status   = $Status
        count    = $Count
        detail   = $Detail
    })
}

# --- 1. Security Log Events ---
$secLog = 'Security'
$secRes = Get-LogEventResult -LogName $secLog -Ids @(4624, 4625, 4672, 4720, 4740) -MaxEvents 400
if (-not $secRes.ok) {
    foreach ($nm in @('Failed Logons (4625)', 'Successful Remote Logons (4624)', 'Account Lockouts (4740)', 'New Local Accounts (4720)', 'Privilege Assignments (4672)')) {
        Add-SecCategory $nm $secLog 'Unavailable' $null $secRes.error
    }
} else {
    $allSec = $secRes.events
    $failedLogons = @($allSec | Where-Object { $_.Id -eq 4625 })
    $remoteLogons = @($allSec | Where-Object {
        $_.Id -eq 4624 -and ((Get-XmlDataField $_ 'LogonType') -in @('3', '10'))
    })
    $lockouts     = @($allSec | Where-Object { $_.Id -eq 4740 })
    $newAccounts  = @($allSec | Where-Object { $_.Id -eq 4720 })
    $privAssign   = @($allSec | Where-Object { $_.Id -eq 4672 })

    Add-SecCategory 'Failed Logons (4625)' $secLog ($(if ($failedLogons.Count -ge 5) { 'Warn' } else { 'OK' })) $failedLogons.Count 'Check for brute-force or mistyped creds'
    Add-SecCategory 'Successful Remote Logons (4624)' $secLog ($(if ($remoteLogons.Count -gt 0) { 'Info' } else { 'OK' })) $remoteLogons.Count 'LogonType 3 (Network) or 10 (RDP)'
    Add-SecCategory 'Account Lockouts (4740)' $secLog ($(if ($lockouts.Count -gt 0) { 'Warn' } else { 'OK' })) $lockouts.Count 'Locked out user accounts'
    Add-SecCategory 'New Local Accounts (4720)' $secLog ($(if ($newAccounts.Count -gt 0) { 'Warn' } else { 'OK' })) $newAccounts.Count 'Newly created local user accounts'
    Add-SecCategory 'Privilege Assignments (4672)' $secLog 'Info' $privAssign.Count 'Special privileges assigned at logon (includes normal admin/SYSTEM)'

    foreach ($e in ($failedLogons | Select-Object -First $MaxPerCategory)) {
        [void]$recentEvents.Add([PSCustomObject]@{ time = $e.TimeCreated.ToString('yyyy-MM-dd HH:mm'); log = $secLog; id = 4625; type = 'Failed Logon'; detail = "User=$(Get-XmlDataField $e 'TargetUserName') IP=$(Get-XmlDataField $e 'IpAddress')" })
    }
    foreach ($e in ($remoteLogons | Select-Object -First $MaxPerCategory)) {
        [void]$recentEvents.Add([PSCustomObject]@{ time = $e.TimeCreated.ToString('yyyy-MM-dd HH:mm'); log = $secLog; id = 4624; type = 'Remote Logon'; detail = "User=$(Get-XmlDataField $e 'TargetUserName') Type=$(Get-XmlDataField $e 'LogonType') IP=$(Get-XmlDataField $e 'IpAddress')" })
    }
    foreach ($e in ($lockouts | Select-Object -First $MaxPerCategory)) {
        [void]$recentEvents.Add([PSCustomObject]@{ time = $e.TimeCreated.ToString('yyyy-MM-dd HH:mm'); log = $secLog; id = 4740; type = 'Lockout'; detail = "User=$(Get-XmlDataField $e 'TargetUserName')" })
    }
    foreach ($e in ($newAccounts | Select-Object -First $MaxPerCategory)) {
        [void]$recentEvents.Add([PSCustomObject]@{ time = $e.TimeCreated.ToString('yyyy-MM-dd HH:mm'); log = $secLog; id = 4720; type = 'New Account'; detail = "User=$(Get-XmlDataField $e 'TargetUserName') By=$(Get-XmlDataField $e 'SubjectUserName')" })
    }
}

# --- 2. Windows Defender Detections ---
$defLog = 'Microsoft-Windows-Windows Defender/Operational'
$defRes = Get-LogEventResult -LogName $defLog -Ids @(1006, 1007, 1008, 1015, 1116, 1117) -MaxEvents 100
if (-not $defRes.ok) {
    Add-SecCategory 'Defender Detections' $defLog 'Unavailable' $null $defRes.error
} else {
    Add-SecCategory 'Defender Detections' $defLog ($(if ($defRes.events.Count -gt 0) { 'Warn' } else { 'OK' })) $defRes.events.Count 'IDs 1006/1007/1008/1015/1116/1117'
    foreach ($e in ($defRes.events | Select-Object -First $MaxPerCategory)) {
        $msg = (([string]$e.Message) -replace '\s+', ' ').Trim()
        if ($msg.Length -gt 140) { $msg = $msg.Substring(0, 140) + '...' }
        [void]$recentEvents.Add([PSCustomObject]@{ time = $e.TimeCreated.ToString('yyyy-MM-dd HH:mm'); log = 'Defender'; id = [int]$e.Id; type = 'Detection'; detail = $msg })
    }
}

# --- 3. Firewall Configuration Changes ---
$fwLog = 'Microsoft-Windows-Windows Firewall With Advanced Security/Firewall'
$fwRes = Get-LogEventResult -LogName $fwLog -Ids @(2004, 2005, 2006, 2033, 2052) -MaxEvents 100
if (-not $fwRes.ok) {
    Add-SecCategory 'Firewall Changes' $fwLog 'Unavailable' $null $fwRes.error
} else {
    Add-SecCategory 'Firewall Changes' $fwLog ($(if ($fwRes.events.Count -gt 0) { 'Info' } else { 'OK' })) $fwRes.events.Count 'Rule add/modify/delete events (2004-2006, 2033, 2052)'
    foreach ($e in ($fwRes.events | Select-Object -First $MaxPerCategory)) {
        $msg = (([string]$e.Message) -replace '\s+', ' ').Trim()
        if ($msg.Length -gt 140) { $msg = $msg.Substring(0, 140) + '...' }
        [void]$recentEvents.Add([PSCustomObject]@{ time = $e.TimeCreated.ToString('yyyy-MM-dd HH:mm'); log = 'Firewall'; id = [int]$e.Id; type = 'FW Change'; detail = $msg })
    }
}

$warnCount = @($categories | Where-Object { $_.status -eq 'Warn' }).Count
$unavCount = @($categories | Where-Object { $_.status -eq 'Unavailable' }).Count

$result = [PSCustomObject]@{
    timestamp      = (Get-Date).ToString('o')
    hostname       = $env:COMPUTERNAME
    days_back      = $DaysBack
    start_time     = $startTime.ToString('yyyy-MM-dd HH:mm')
    end_time       = $endTime.ToString('yyyy-MM-dd HH:mm')
    summary        = [PSCustomObject]@{
        warn_count        = $warnCount
        unavailable_count = $unavCount
        logs_inspected    = $inspectedLogs.Count
        events_captured   = $recentEvents.Count
    }
    inspected_logs = $inspectedLogs.ToArray()
    categories     = $categories.ToArray()
    events         = @($recentEvents.ToArray() | Sort-Object time -Descending | Select-Object -First 100)
}

Write-Output '=== EVENT-BASED SECURITY MONITORING (READ-ONLY) ==='
Write-Output ("Window: {0} -> {1} ({2}d) | Warn={3} | Unavailable={4} | Events={5}" -f `
    $result.start_time, $result.end_time, $DaysBack, $warnCount, $unavCount, $recentEvents.Count)
$categories | Format-Table category, status, count, log_name -AutoSize

if ($JsonOut) {
    $resolvedOut = Write-Utf8Json -Path $JsonOut -InputObject $result -Depth 7
    Write-Output "[OK] Security events JSON saved to: $resolvedOut"
}

Write-Output '=== SECURITY_EVENTS_AUDIT_DONE ==='
