# Integration tests: real powershell.exe -File -DryRun with comma-joined -Exclude
$cleanupPath = Join-Path $ScriptsDir 'cleanup-bloat.ps1'
$psExe = if (Get-Command powershell.exe -ErrorAction SilentlyContinue) { 'powershell.exe' } elseif (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' } else { $null }
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $psExe) {
    Write-TestSkip 'Integration: -File -DryRun' 'no powershell.exe/pwsh found'
    return
}
if (-not $isAdmin) {
    Write-TestSkip 'Integration: -File -DryRun' 'requires elevated PowerShell'
    return
}

$dryOut = & $psExe -NoProfile -ExecutionPolicy Bypass -File $cleanupPath -Tier2OEM -Exclude 'HPPrinterControl,OneNote,Xbox' -DryRun 2>&1
$dryText = ($dryOut | Out-String)
Assert-True ($dryText -match 'EXCLUSIONS ACTIVE \(3\): HPPrinterControl, OneNote, Xbox') 'Integration: -File normalized comma-joined -Exclude into 3 items'
Assert-True ($dryText -notmatch '\[DRYRUN\] Remove UWP: AD2F1837\.HPPrinterControl') 'Integration: Excluded HPPrinterControl never targeted in -DryRun'
Assert-True ($dryText -match '\[KEEP\] UWP AD2F1837\.HPPrinterControl') 'Integration: Excluded HPPrinterControl printed as [KEEP]'

& $psExe -NoProfile -ExecutionPolicy Bypass -File $cleanupPath -Tier2OEM -Exclude '*' -DryRun 2>&1 | Out-Null
Assert-True ($LASTEXITCODE -ne 0) 'Integration: Malformed wildcard-only -Exclude exits non-zero under -File'
