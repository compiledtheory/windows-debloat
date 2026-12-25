<#
.SYNOPSIS
    Read-only targeted disk-space analysis for Windows 10/11 PCs.
.DESCRIPTION
    Safely inspects the largest directories and common reclaimable caches
    (Steam downloading/staging, old Roblox versions & caches, NVIDIA DXCache,
    browser caches, AppData, Program Files, Recycle Bin, Shadow Storage,
    hiberfil.sys/pagefile.sys, and user files > 500 MB) without performing a
    blind recursive C:\ scan.
#>
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

function Get-DirSizeGB($Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    try {
        $sum = (Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if (-not $sum) { return 0 }
        return [math]::Round($sum / 1GB, 2)
    } catch { return 0 }
}

function Get-SubfolderSizes($Root, $TopN = 12) {
    if (-not (Test-Path -LiteralPath $Root)) { return @() }
    Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
        ForEach-Object {
            [PSCustomObject]@{
                GB   = Get-DirSizeGB $_.FullName
                Path = $_.FullName
            }
        } | Sort-Object GB -Descending | Select-Object -First $TopN
}

$userHome = $env:USERPROFILE
$localApp = $env:LOCALAPPDATA
$roamingApp = $env:APPDATA

Write-Output "=== 1. C: DRIVE OVERVIEW & ROOT SYSTEM FILES ==="
Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'" |
    Select-Object DeviceID,
        @{N='Size_GB';E={[math]::Round($_.Size/1GB,2)}},
        @{N='Free_GB';E={[math]::Round($_.FreeSpace/1GB,2)}},
        @{N='Used_GB';E={[math]::Round(($_.Size-$_.FreeSpace)/1GB,2)}} |
    Format-Table -AutoSize
cmd /c "dir /a:hs C:\*.sys" 2>&1

Write-Output "`n=== 2. RECYCLE BIN & SHADOW STORAGE ==="
Write-Output ("C:\`$Recycle.Bin : {0} GB" -f (Get-DirSizeGB 'C:\$Recycle.Bin'))
vssadmin list shadowstorage 2>&1 | Select-String -Pattern 'Used|Allocated|Maximum'

Write-Output "`n=== 3. TOP FOLDERS IN $userHome ==="
Get-SubfolderSizes $userHome 15 | Format-Table -AutoSize

Write-Output "`n=== 4. TOP FOLDERS IN AppData\Local & AppData\Roaming ==="
Get-SubfolderSizes $localApp 12 | Format-Table -AutoSize
Get-SubfolderSizes $roamingApp 10 | Format-Table -AutoSize

Write-Output "`n=== 5. TOP FOLDERS IN Program Files, Program Files (x86) & ProgramData ==="
Get-SubfolderSizes 'C:\Program Files' 12 | Format-Table -AutoSize
Get-SubfolderSizes 'C:\Program Files (x86)' 12 | Format-Table -AutoSize
Get-SubfolderSizes 'C:\ProgramData' 10 | Format-Table -AutoSize

Write-Output "`n=== 6. COMMON RECLAIMABLE CACHES & GAME LIBRARIES ==="
@(
    'C:\Program Files (x86)\Steam\steamapps\downloading',
    'C:\Program Files (x86)\Steam\steamapps\common',
    'C:\Program Files (x86)\Steam\steamapps\workshop',
    'C:\Program Files (x86)\Steam\steamapps\shadercache',
    'C:\Program Files\Epic Games',
    'C:\Program Files\EA Games',
    'C:\XboxGames',
    'C:\Program Files\WindowsApps',
    (Join-Path $localApp 'Roblox\Versions'),
    (Join-Path $localApp 'Roblox\rbx-storage'),
    (Join-Path $localApp 'Roblox\Downloads'),
    (Join-Path $localApp 'NVIDIA\DXCache'),
    (Join-Path $localApp 'NVIDIA\GLCache'),
    'C:\NVIDIA',
    'C:\ProgramData\NVIDIA Corporation\Downloader',
    (Join-Path $localApp 'Google\Chrome\User Data'),
    (Join-Path $localApp 'Microsoft\Edge\User Data'),
    'C:\Program Files (x86)\Microsoft\Edge Beta',
    'C:\Windows\Installer',
    'C:\Windows\SoftwareDistribution'
) | ForEach-Object {
    if (Test-Path -LiteralPath $_) {
        $gb = Get-DirSizeGB $_
        if ($gb -gt 0) {
            Write-Output ("{0,7} GB  {1}" -f $gb, $_)
        }
    }
}

Write-Output "`n=== 7. LARGE FILES (> 500 MB) IN USER PROFILE (Downloads, Videos, Desktop, Documents) ==="
@('Downloads','Videos','Desktop','Documents') | ForEach-Object {
    $p = Join-Path $userHome $_
    if (Test-Path -LiteralPath $p) {
        Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Length -ge 500MB } |
            Select-Object @{N='GB';E={[math]::Round($_.Length/1GB,2)}}, LastWriteTime, FullName
    }
} | Sort-Object GB -Descending | Select-Object -First 20 | Format-Table -AutoSize

Write-Output "=== DISK_SPACE_AUDIT_DONE ==="
