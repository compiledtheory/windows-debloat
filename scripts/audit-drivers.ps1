<#
.SYNOPSIS
    Read-only driver health, age, signature, and error audit for Windows 10/11.
.DESCRIPTION
    Checks for errored/corrupted PnP devices (ConfigManagerErrorCode != 0),
    unsigned drivers, outdated key hardware drivers (GPU, network, audio,
    storage, chipset, Bluetooth), cached pending Windows Update drivers, and
    recent driver/display/BSOD errors in the System Event Log. Strictly
    read-only: never modifies, removes, or installs any drivers.
#>
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

Write-Output "=== 1. PROBLEM / ERRORED / CORRUPTED PNP DEVICES ==="
$problemDevices = Get-CimInstance Win32_PnPEntity | Where-Object { $_.ConfigManagerErrorCode -ne 0 } |
    Select-Object PNPClass, Name, Status, ConfigManagerErrorCode, DeviceID
if ($problemDevices) {
    $problemDevices | Sort-Object PNPClass, Name | Format-Table -AutoSize
} else {
    Write-Output "None (all PnP devices report ConfigManagerErrorCode = 0)"
}

Write-Output "`n=== 2. UNSIGNED DRIVERS (IsSigned != True) ==="
$allDrivers = Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.DeviceName -and $_.DriverVersion }
$unsigned = $allDrivers | Where-Object { $_.IsSigned -ne $true } |
    Select-Object DeviceClass, DeviceName, DriverProviderName, DriverVersion,
        @{N='DriverDate';E={ if ($_.DriverDate) { $_.DriverDate.ToString('yyyy-MM-dd') } else { 'Unknown' } }}
if ($unsigned) {
    $unsigned | Sort-Object DeviceClass, DeviceName | Format-Table -AutoSize
} else {
    Write-Output "None (all enumerated drivers are signed)"
}

Write-Output "`n=== 3. KEY HARDWARE DRIVERS (GPU, NETWORK, AUDIO, STORAGE, BLUETOOTH) ==="
$now = Get-Date
$keyClasses = @('Display','Net','MEDIA','SCSIAdapter','HDC','DiskDrive','Bluetooth','Biometric','Camera')
$keyDrivers = $allDrivers | Where-Object {
    $_.DeviceClass -in $keyClasses -and
    $_.DriverProviderName -notmatch '^Microsoft$'
} | Select-Object DeviceClass, DeviceName, DriverProviderName, DriverVersion,
    @{N='Date';E={ if ($_.DriverDate) { $_.DriverDate.ToString('yyyy-MM-dd') } else { 'Unknown' } }},
    @{N='Age_Yrs';E={ if ($_.DriverDate) { [math]::Round(($now - $_.DriverDate).TotalDays / 365.25, 1) } else { $null } }} |
    Sort-Object DeviceClass, Age_Yrs -Descending
if ($keyDrivers) {
    $keyDrivers | Format-Table -AutoSize
} else {
    Write-Output "No non-Microsoft key hardware drivers found."
}

Write-Output "`n=== 4. OUTDATED NON-MICROSOFT DRIVERS (> 3 YEARS OLD) ==="
$outdated = $allDrivers | Where-Object {
    $_.DriverDate -and
    $_.DriverProviderName -and
    $_.DriverProviderName -notmatch '^Microsoft$' -and
    (($now - $_.DriverDate).TotalDays / 365.25) -ge 3.0
} | Select-Object DeviceClass, DeviceName, DriverProviderName, DriverVersion,
    @{N='Date';E={ $_.DriverDate.ToString('yyyy-MM-dd') }},
    @{N='Age_Yrs';E={ [math]::Round(($now - $_.DriverDate).TotalDays / 365.25, 1) }} |
    Sort-Object Age_Yrs -Descending | Select-Object -First 25
if ($outdated) {
    $outdated | Format-Table -AutoSize
} else {
    Write-Output "None (no non-Microsoft drivers older than 3 years)"
}

Write-Output "`n=== 5. RECENT DRIVER / DISPLAY / KERNEL-PNP / BSOD EVENTS (LAST 30 DAYS) ==="
$since = (Get-Date).AddDays(-30)
$events = Get-WinEvent -FilterHashtable @{
    LogName   = 'System'
    StartTime = $since
    Level     = 1,2,3
} -ErrorAction SilentlyContinue | Where-Object {
    $_.ProviderName -match 'DriverFrameworks|Kernel-PnP|Display|nvlddmkm|amdkmdag|igfx|WHEA-Logger|BugCheck|disk|storahci|stornvme' -or
    ($_.ProviderName -eq 'Service Control Manager' -and $_.Id -in 7000,7026)
} | Select-Object -First 20 TimeCreated, LevelDisplayName, ProviderName, Id,
    @{N='Message';E={ ($_.Message -replace '\s+', ' ').Substring(0, [math]::Min(140, ($_.Message -replace '\s+', ' ').Length)) }}
if ($events) {
    $events | Format-Table -AutoSize -Wrap
} else {
    Write-Output "None (no driver/display/BSOD warnings or errors in the last 30 days)"
}

Write-Output "`n=== 6. CACHED WINDOWS UPDATE PENDING DRIVERS (OFFLINE CHECK) ==="
try {
    $session = New-Object -ComObject Microsoft.Update.Session
    $searcher = $session.CreateUpdateSearcher()
    $searcher.Online = $false
    $res = $searcher.Search("IsInstalled=0 and Type='Driver'")
    if ($res.Updates.Count -gt 0) {
        $res.Updates | Select-Object Title, DriverClass, DriverManufacturer, DriverVerDate | Format-Table -AutoSize
    } else {
        Write-Output "None cached locally (check Windows Update -> Optional Updates for online driver updates)"
    }
} catch {
    Write-Output "Skipped (Windows Update COM searcher unavailable)"
}

Write-Output "`n=== 7. OEM DRIVER STORE SUMMARY ==="
$oemCount = @(pnputil /enum-drivers 2>$null | Select-String -Pattern 'oem\d+\.inf').Count
$global:LASTEXITCODE = 0
Write-Output "Installed third-party OEM driver packages in DriverStore: $oemCount"

Write-Output "=== DRIVERS_AUDIT_DONE ==="
