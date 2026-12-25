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
if ($env:WINDEBLOAT_AUDIT_ONLY -eq '1') {
    Write-Output "[ERROR] [AUDIT-ONLY-GUARD] backup-state.ps1 refused to run while AuditOnly mode is active."
    exit 2
}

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

$json = $snapshot | ConvertTo-Json -Depth 4
$tmpFile = "$outFile.tmp.$PID"
try {
    [IO.File]::WriteAllText($tmpFile, $json, (New-Object Text.UTF8Encoding($false)))
    [IO.File]::Move($tmpFile, $outFile)
} catch {
    if (Test-Path -LiteralPath $tmpFile) { Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue }
    Write-Output "[ERROR] Failed to write state snapshot '$outFile': $($_.Exception.Message)"
    exit 1
}

$userSid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
& icacls.exe $outFile /inheritance:r /grant:r "*${userSid}:F" '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Output "[WARN] icacls failed to restrict ACLs on '$outFile' (exit $LASTEXITCODE)."
}
Write-Output "[OK] State snapshot saved: $outFile ($($services.Count) services)"

try {
    Checkpoint-Computer -Description "Pre-Debloat Snapshot ($stamp)" -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
    Write-Output "[OK] System Restore Point created."
} catch {
    Write-Output "[WARN] Restore Point skipped (System Protection may be disabled or throttled): $($_.Exception.Message)"
}
