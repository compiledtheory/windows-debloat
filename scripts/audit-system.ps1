#Requires -Version 5.1
<#
.SYNOPSIS
    Read-only Windows 10/11 system, bloatware, startup, and UWP audit.
.DESCRIPTION
    Lightweight and safe for constrained hardware (Celeron, 4 GB RAM, 5400 RPM HDD).
    Avoids Win32_Product, recursive C:\ scans, and slow winget source syncs.
#>
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

Write-Output "=== SYSTEM INFO ==="
$os  = Get-CimInstance Win32_OperatingSystem
$cs  = Get-CimInstance Win32_ComputerSystem
$cpu = Get-CimInstance Win32_Processor
$csp = Get-CimInstance Win32_ComputerSystemProduct
$sid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Write-Output ("Host: {0} | User: {1} | OS: {2} ({3}) | Admin: {4}" -f $env:COMPUTERNAME, $env:USERNAME, $os.Caption, $os.Version, $isAdmin)
Write-Output ("MachineUUID: {0} | UserSID: {1}" -f $csp.UUID, $sid)
Write-Output ("CPU: {0} | TotalRAM_GB: {1} | FreeRAM_MB: {2}" -f $cpu.Name, [math]::Round($cs.TotalPhysicalMemory/1GB, 2), [math]::Round($os.FreePhysicalMemory/1KB, 0))

Write-Output "`n=== 1A. TOP 15 PROCESSES BY CPU ==="
Get-Process | Sort-Object CPU -Descending | Select-Object -First 15 Name, Id,
    @{N='CPU_s';E={[math]::Round($_.CPU,1)}},
    @{N='RAM_MB';E={[math]::Round($_.WorkingSet64/1MB,1)}}, Path |
    Format-Table -AutoSize | Out-String -Width 300

Write-Output "=== 1B. TOP 15 PROCESSES BY RAM ==="
Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 15 Name, Id,
    @{N='RAM_MB';E={[math]::Round($_.WorkingSet64/1MB,1)}},
    @{N='CPU_s';E={[math]::Round($_.CPU,1)}}, Path |
    Format-Table -AutoSize | Out-String -Width 300

Write-Output "=== 2. DISK HEALTH AND PARTITIONS ==="
Get-PhysicalDisk | Select-Object FriendlyName, MediaType, HealthStatus, OperationalStatus, @{N='GB';E={[math]::Round($_.Size/1GB,1)}} |
    Format-Table -AutoSize | Out-String -Width 250
Get-CimInstance Win32_DiskDrive | Select-Object Model, MediaType, InterfaceType, Status, @{N='GB';E={[math]::Round($_.Size/1GB,1)}} |
    Format-Table -AutoSize | Out-String -Width 250
Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | Select-Object DeviceID, VolumeName,
    @{N='GB';E={[math]::Round($_.Size/1GB,1)}},
    @{N='Free_GB';E={[math]::Round($_.FreeSpace/1GB,1)}} |
    Format-Table -AutoSize | Out-String -Width 250

Write-Output "=== 3. INSTALLED PROGRAMS (REGISTRY HKLM64 + HKLM32 + HKCU) ==="
$regPaths = @(
    @{Scope='HKLM64'; Path='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'},
    @{Scope='HKLM32'; Path='HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'},
    @{Scope='HKCU';   Path='HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'}
)
$regPaths | ForEach-Object {
    $s = $_.Scope
    Get-ItemProperty $_.Path | Where-Object { $_.DisplayName } | ForEach-Object {
        [PSCustomObject]@{
            Scope     = $s
            Name      = $_.DisplayName
            Version   = $_.DisplayVersion
            Publisher = $_.Publisher
            Date      = $_.InstallDate
        }
    }
} | Sort-Object Name, Scope | Format-Table -AutoSize | Out-String -Width 300

Write-Output "=== 4A. STARTUP COMMANDS & RUN KEYS ==="
Get-CimInstance Win32_StartupCommand | Select-Object Name, Command, Location, User |
    Format-Table -Wrap -AutoSize | Out-String -Width 300

@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
  'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run',
  'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run') | ForEach-Object {
    $k = $_
    if (Test-Path $k) {
        $o = Get-ItemProperty $k
        $o.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' } | ForEach-Object {
            "[$k] $($_.Name) = $($_.Value)"
        }
    }
}

Write-Output "`n=== 4B. UWP STARTUP TASKS & BACKGROUND APPS ==="
$uwpBase = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
if (Test-Path $uwpBase) {
    Get-ChildItem $uwpBase | ForEach-Object {
        $pkg = $_.PSChildName
        Get-ChildItem $_.PSPath | ForEach-Object {
            $p = Get-ItemProperty $_.PSPath
            if ($null -ne $p.State) {
                $st = switch ($p.State) { 0 {'Disabled'} 1 {'DisabledByUser'} 2 {'Enabled'} 3 {'DisabledByPolicy'} 4 {'EnabledByPolicy'} default {$p.State} }
                [PSCustomObject]@{ Package = $pkg; Task = $_.PSChildName; State = $st }
            }
        }
    } | Sort-Object State, Package | Format-Table -AutoSize | Out-String -Width 250
}
$bg    = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications'
$feeds = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Feeds'
Write-Output ("BackgroundApps.GlobalUserDisabled = {0} | Feeds.ShellFeedsTaskbarViewMode = {1}" -f $bg.GlobalUserDisabled, $feeds.ShellFeedsTaskbarViewMode)

Write-Output "`n=== 5. NON-MICROSOFT SCHEDULED TASKS ==="
Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft*' } |
    Select-Object TaskPath, TaskName, State, @{N='Action';E={($_.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)".Trim() }) -join '; '}} |
    Format-Table -Wrap -AutoSize | Out-String -Width 300

Write-Output "=== 6. RUNNING SERVICES ==="
Get-CimInstance Win32_Service | Where-Object { $_.State -eq 'Running' } | Sort-Object Name |
    Select-Object Name, DisplayName, StartMode, PathName |
    Format-Table -Wrap -AutoSize | Out-String -Width 300

Write-Output "=== 7. TEMP (DEPTH 2) & STARTUP FOLDERS ==="
$suspExt = @('.exe','.bat','.cmd','.ps1','.vbs','.vbe','.js','.jse','.wsf','.hta','.msi','.scr','.pif','.com','.lnk')
@($env:TEMP, "$env:LOCALAPPDATA\Temp") | Select-Object -Unique | ForEach-Object {
    Write-Output "--- TEMP: $_ ---"
    if (Test-Path $_) {
        Get-ChildItem -Path $_ -Depth 2 -File | Where-Object { $suspExt -contains $_.Extension.ToLower() } |
            Sort-Object LastWriteTime -Descending | Select-Object -First 40 LastWriteTime, @{N='KB';E={[math]::Round($_.Length/1KB,1)}}, FullName |
            Format-Table -AutoSize | Out-String -Width 300
    }
}
$wsh = New-Object -ComObject WScript.Shell
@([Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup')) | Select-Object -Unique | ForEach-Object {
    Write-Output "--- STARTUP: $_ ---"
    if (Test-Path $_) {
        Get-ChildItem -Path $_ -Force | ForEach-Object {
            $t = ''
            if ($_.Extension -ieq '.lnk') { try { $sc = $wsh.CreateShortcut($_.FullName); $t = "$($sc.TargetPath) $($sc.Arguments)".Trim() } catch {} }
            [PSCustomObject]@{ Name = $_.Name; Date = $_.LastWriteTime; Target = $t }
        } | Format-Table -Wrap -AutoSize | Out-String -Width 300
    }
}

Write-Output "=== 8. REMOVABLE UWP APPS ==="
Get-AppxPackage | Where-Object { -not $_.IsFramework -and -not $_.NonRemovable } |
    Select-Object -ExpandProperty Name | Sort-Object

Write-Output "`n=== 9. LAST BOOT TIME (DIAGNOSTICS-PERFORMANCE EVENT 100) ==="
try {
    $bootEvt = Get-WinEvent -FilterHashtable @{ LogName='Microsoft-Windows-Diagnostics-Performance/Operational'; Id=100 } -MaxEvents 1 -ErrorAction Stop
    $xml = [xml]$bootEvt.ToXml()
    $data = @{}
    foreach ($d in $xml.Event.EventData.Data) { if ($d.Name) { $data[$d.Name] = $d.'#text' } }
    if ($data.ContainsKey('BootTime')) {
        $totalS = [math]::Round([double]$data['BootTime'] / 1000, 1)
        $mainS  = if ($data.ContainsKey('MainPathBootTime')) { [math]::Round([double]$data['MainPathBootTime'] / 1000, 1) } else { $null }
        $postS  = if ($data.ContainsKey('BootPostBootTime')) { [math]::Round([double]$data['BootPostBootTime'] / 1000, 1) } else { $null }
        Write-Output ("BootTime_s: {0} | MainPathBootTime_s: {1} | PostBootTime_s: {2} | Recorded: {3}" -f $totalS, $mainS, $postS, $bootEvt.TimeCreated.ToString('o'))
    } else {
        Write-Output "(BootTime field not present in Event ID 100)"
    }
} catch {
    Write-Output "(Unavailable - requires Administrator or Diagnostics-Performance log enabled)"
}

Write-Output "`n=== AUDIT_DONE ==="
