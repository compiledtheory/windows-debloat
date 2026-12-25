#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Creates a pre-cleanup rollback snapshot (System Restore Point + Services & Run-keys JSON).
.DESCRIPTION
    Saves original Windows service startup types and HKCU/HKLM Run entries to a
    timestamped JSON file on the Desktop (or -BackupRoot), and attempts to create
    a System Restore Point if System Protection is enabled.
#>
[CmdletBinding()]
param(
    [string]$BackupRoot = ([Environment]::GetFolderPath('Desktop'))
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$outFile = Join-Path $BackupRoot "SystemStateBackup_$stamp.json"

$services = Get-CimInstance Win32_Service | Select-Object Name, DisplayName, StartMode, State
$runKeys = @{}
@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
  'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run',
  'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run') | ForEach-Object {
    if (Test-Path $_) {
        $props = @{}
        (Get-ItemProperty $_).PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' } | ForEach-Object {
            $props[$_.Name] = $_.Value
        }
        $runKeys[$_] = $props
    }
}

$defenderPrefs = $null
try {
    $mp = Get-MpPreference -ErrorAction Stop
    $defenderPrefs = [PSCustomObject]@{
        ScanAvgCPULoadFactor    = $mp.ScanAvgCPULoadFactor
        ScanOnlyIfIdleEnabled   = $mp.ScanOnlyIfIdleEnabled
        DisableCatchupQuickScan = $mp.DisableCatchupQuickScan
        DisableCatchupFullScan  = $mp.DisableCatchupFullScan
    }
} catch {}

$snapshot = [PSCustomObject]@{
    Timestamp           = (Get-Date).ToString('o')
    Computer            = $env:COMPUTERNAME
    MachineUuid         = (Get-CimInstance Win32_ComputerSystemProduct).UUID
    User                = $env:USERNAME
    DefenderPreferences = $defenderPrefs
    Services            = $services
    RunKeys             = $runKeys
}

$snapshot | ConvertTo-Json -Depth 4 | Out-File -FilePath $outFile -Encoding UTF8
Write-Output "[OK] State snapshot saved: $outFile ($($services.Count) services)"

try {
    Checkpoint-Computer -Description "Pre-Debloat Snapshot ($stamp)" -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
    Write-Output "[OK] System Restore Point created."
} catch {
    Write-Output "[WARN] Restore Point skipped (System Protection may be disabled or throttled): $($_.Exception.Message)"
}
