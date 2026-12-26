#Requires -Version 5.1
<#
.SYNOPSIS
    Opt-in, read-only defensive security audit of Windows persistence mechanisms.
.DESCRIPTION
    Inspects Registry Run/RunOnce keys, Startup folders, non-Microsoft scheduled tasks,
    non-system Automatic services, WMI event subscriptions, Winlogon configuration,
    Authenticode signatures of resolved startup executables (bounded for slow HDDs),
    and unusual executable paths or LOLBin command lines.
.EXAMPLE
    .\audit-persistence.ps1
.EXAMPLE
    .\audit-persistence.ps1 -JsonOut .\persistence.json
#>
[CmdletBinding()]
param(
    [string]$JsonOut,
    [ValidateRange(5, 100)]
    [int]$MaxSignatureChecks = 40
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

function Resolve-ExePath([string]$CmdLine) {
    if (-not $CmdLine) { return '' }
    $c = [Environment]::ExpandEnvironmentVariables($CmdLine.Trim())
    if ($c -match '^"([^"]+\.(?:exe|dll|bat|cmd|ps1|vbs|js))"') { return $Matches[1] }
    if ($c -match '^([^\s]+\.(?:exe|dll|bat|cmd|ps1|vbs|js))') { return $Matches[1] }
    if ($c -match '^"([^"]+)"') { return $Matches[1] }
    return ($c -split '\s+')[0]
}

function Test-UnusualPath([string]$PathOrCmd) {
    if (-not $PathOrCmd) { return $false }
    if ($PathOrCmd -match '\\Temp\\|\\AppData\\Local\\Temp\\|\\Downloads\\|\\Users\\Public\\') { return $true }
    if ($PathOrCmd -match '(?i)\b(mshta|wscript|cscript|regsvr32|certutil|bitsadmin)\b') { return $true }
    if ($PathOrCmd -match '(?i)powershell.*-(?:enc|encodedcommand)\b') { return $true }
    return $false
}

$sigCache = @{}
$sigCheckedCount = 0

function Get-SigStatus([string]$ExePath) {
    if (-not $ExePath) { return 'N/A' }
    if (-not (Test-Path -LiteralPath $ExePath -PathType Leaf)) { return 'Missing' }
    $ext = [IO.Path]::GetExtension($ExePath).ToLowerInvariant()
    if ($ext -notin @('.exe', '.dll', '.ps1', '.sys')) { return 'Script/Other' }
    if ($sigCache.ContainsKey($ExePath)) { return $sigCache[$ExePath] }
    if ($script:sigCheckedCount -ge $MaxSignatureChecks) { return 'Skipped (cap)' }
    $script:sigCheckedCount++
    try {
        $sig = Get-AuthenticodeSignature -LiteralPath $ExePath -ErrorAction Stop
        $st = [string]$sig.Status
        $sigCache[$ExePath] = $st
        return $st
    } catch {
        $sigCache[$ExePath] = 'Error'
        return 'Error'
    }
}

$flagged = New-Object System.Collections.Generic.List[object]

$sysRootEsc = [regex]::Escape($env:SystemRoot)

function New-PersistenceEntry([string]$Source, [string]$Name, [string]$Command, [string]$ExePath, [switch]$FlagMissing) {
    $sig = Get-SigStatus $ExePath
    $flags = New-Object System.Collections.Generic.List[string]
    if ($sig -in @('NotSigned', 'HashMismatch', 'NotTrusted', 'UnknownError')) { [void]$flags.Add("Sig:$sig") }
    if (Test-UnusualPath $Command) { [void]$flags.Add('UnusualPath') }
    if ($FlagMissing -and $sig -eq 'Missing') { [void]$flags.Add('MissingTarget') }
    $entry = [PSCustomObject]@{
        source    = $Source
        name      = $Name
        command   = $Command
        exe_path  = $ExePath
        signature = $sig
        flags     = ($flags.ToArray() -join ', ')
    }
    if ($flags.Count -gt 0) { [void]$script:flagged.Add($entry) }
    return $entry
}

# --- 1. Registry Run & RunOnce Entries ---
$runEntries = New-Object System.Collections.Generic.List[object]
$runKeys = @(
    @{ Label = 'HKCU\Run';       Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' }
    @{ Label = 'HKCU\RunOnce';   Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce' }
    @{ Label = 'HKLM\Run';       Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run' }
    @{ Label = 'HKLM\RunOnce';   Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce' }
    @{ Label = 'HKLM32\Run';     Path = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run' }
    @{ Label = 'HKLM32\RunOnce'; Path = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce' }
)
foreach ($rk in $runKeys) {
    if (Test-Path -LiteralPath $rk.Path) {
        $props = Get-ItemProperty -LiteralPath $rk.Path -ErrorAction SilentlyContinue
        if ($props) {
            foreach ($p in $props.PSObject.Properties) {
                if ($p.Name -like 'PS*') { continue }
                $cmd = [string]$p.Value
                $exe = Resolve-ExePath $cmd
                [void]$runEntries.Add((New-PersistenceEntry -Source $rk.Label -Name $p.Name -Command $cmd -ExePath $exe -FlagMissing))
            }
        }
    }
}

# --- 2. Startup Folders ---
$startupFiles = New-Object System.Collections.Generic.List[object]
$startupDirs = @(
    @{ Label = 'UserStartup';   Path = [Environment]::GetFolderPath('Startup') }
    @{ Label = 'CommonStartup'; Path = [Environment]::GetFolderPath('CommonStartup') }
)
$wshShell = $null
try {
    foreach ($sd in $startupDirs) {
        if ($sd.Path -and (Test-Path -LiteralPath $sd.Path)) {
            Get-ChildItem -LiteralPath $sd.Path -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -ne 'desktop.ini' } |
                ForEach-Object {
                    $target = $_.FullName
                    if ($_.Extension -eq '.lnk') {
                        try {
                            if (-not $wshShell) { $wshShell = New-Object -ComObject WScript.Shell }
                            $lnk = $wshShell.CreateShortcut($_.FullName)
                            if ($lnk.TargetPath) { $target = $lnk.TargetPath }
                        } catch { }
                    }
                    [void]$startupFiles.Add((New-PersistenceEntry -Source $sd.Label -Name $_.Name -Command $target -ExePath $target))
                }
        }
    }
} finally {
    if ($wshShell) {
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($wshShell)
    }
}

# --- 3. Non-Microsoft Scheduled Tasks ---
$tasksList = New-Object System.Collections.Generic.List[object]
Get-ScheduledTask -ErrorAction SilentlyContinue |
    Where-Object { $_.TaskPath -notlike '\Microsoft\*' -and $_.State -ne 'Disabled' } |
    ForEach-Object {
        $firstAct = $_.Actions | Select-Object -First 1
        $act = ($_.Actions | ForEach-Object {
            if ($_.PSObject.Properties['Execute'] -and $_.Execute) { ("$($_.Execute) $($_.Arguments)").Trim() }
            elseif ($_.PSObject.Properties['ClassId'] -and $_.ClassId) { "COM:$($_.ClassId)" }
            else { '' }
        }) -join ' ; '
        $exe = if ($firstAct -and $firstAct.PSObject.Properties['Execute'] -and $firstAct.Execute) { Resolve-ExePath ([string]$firstAct.Execute) } else { '' }
        [void]$tasksList.Add((New-PersistenceEntry -Source 'ScheduledTask' -Name "$($_.TaskPath)$($_.TaskName)" -Command $act -ExePath $exe))
    }

# --- 4. Non-svchost Automatic Windows Services ---
$svcList = New-Object System.Collections.Generic.List[object]
Get-CimInstance -ClassName Win32_Service -Filter "StartMode = 'Auto'" -ErrorAction SilentlyContinue |
    Where-Object { $_.PathName -and $_.PathName -notmatch 'svchost\.exe' } |
    ForEach-Object {
        $exe = Resolve-ExePath ([string]$_.PathName)
        $isWin = ($exe -match "^${sysRootEsc}\\")
        if (-not $isWin) {
            [void]$svcList.Add((New-PersistenceEntry -Source 'AutoService' -Name ([string]$_.Name) -Command ([string]$_.PathName) -ExePath $exe))
        }
    }

# --- 5. WMI Event Subscriptions ---
$wmiList = New-Object System.Collections.Generic.List[object]
try {
    $filters = @(Get-CimInstance -Namespace root\subscription -ClassName __EventFilter -ErrorAction SilentlyContinue)
    $cmdCons = @(Get-CimInstance -Namespace root\subscription -ClassName CommandLineEventConsumer -ErrorAction SilentlyContinue)
    $scrCons = @(Get-CimInstance -Namespace root\subscription -ClassName ActiveScriptEventConsumer -ErrorAction SilentlyContinue)
    $binds   = @(Get-CimInstance -Namespace root\subscription -ClassName __FilterToConsumerBinding -ErrorAction SilentlyContinue)

    foreach ($c in $cmdCons) {
        $item = [PSCustomObject]@{
            source    = 'WMI-CommandConsumer'
            name      = [string]$c.Name
            command   = [string]$c.CommandLineTemplate
            exe_path  = ''
            signature = 'N/A'
            flags     = 'WmiPersistence'
        }
        [void]$wmiList.Add($item)
        [void]$flagged.Add($item)
    }
    foreach ($c in $scrCons) {
        $item = [PSCustomObject]@{
            source    = 'WMI-ScriptConsumer'
            name      = [string]$c.Name
            command   = [string]$c.ScriptText
            exe_path  = ''
            signature = 'N/A'
            flags     = 'WmiPersistence'
        }
        [void]$wmiList.Add($item)
        [void]$flagged.Add($item)
    }
    foreach ($f in $filters) {
        if ($f.Name -ne 'BVTFilter') {
            [void]$wmiList.Add([PSCustomObject]@{
                source    = 'WMI-EventFilter'
                name      = [string]$f.Name
                command   = [string]$f.Query
                exe_path  = ''
                signature = 'N/A'
                flags     = if ($binds | Where-Object { [string]$_.Filter -match ('Name="' + [regex]::Escape([string]$f.Name) + '"') }) { 'Bound' } else { '' }
            })
        }
    }
} catch { }

# --- 6. Winlogon Configuration ---
$wlPath = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$wlProps = Get-ItemProperty -LiteralPath $wlPath -ErrorAction SilentlyContinue
$wlShell    = if ($wlProps -and $wlProps.Shell) { [string]$wlProps.Shell } else { '' }
$wlUserinit = if ($wlProps -and $wlProps.Userinit) { [string]$wlProps.Userinit } else { '' }
$wlNotify   = if ($wlProps -and $wlProps.Notify) { [string]$wlProps.Notify } else { '' }
$wlAnomalies = New-Object System.Collections.Generic.List[string]
if ($wlShell -and $wlShell.Trim().ToLowerInvariant() -ne 'explorer.exe') {
    [void]$wlAnomalies.Add("Non-default Winlogon Shell: '$wlShell'")
}
if ($wlUserinit -and $wlUserinit -notmatch "^${sysRootEsc}\\system32\\userinit\.exe,?$") {
    [void]$wlAnomalies.Add("Non-default Winlogon Userinit: '$wlUserinit'")
}
if ($wlNotify) {
    [void]$wlAnomalies.Add("Winlogon Notify entry present: '$wlNotify'")
}
$winlogonObj = [PSCustomObject]@{
    shell     = $wlShell
    userinit  = $wlUserinit
    notify    = $wlNotify
    anomalies = $wlAnomalies.ToArray()
}

$result = [PSCustomObject]@{
    timestamp = (Get-Date).ToString('o')
    hostname  = $env:COMPUTERNAME
    summary   = [PSCustomObject]@{
        run_entries_count   = $runEntries.Count
        startup_files_count = $startupFiles.Count
        scheduled_tasks     = $tasksList.Count
        auto_services       = $svcList.Count
        wmi_subscriptions   = $wmiList.Count
        winlogon_anomalies  = $wlAnomalies.Count
        signatures_checked  = $script:sigCheckedCount
        flagged_count       = $flagged.Count
    }
    flagged        = $flagged.ToArray()
    run_entries    = $runEntries.ToArray()
    startup_files  = $startupFiles.ToArray()
    scheduled_tasks= $tasksList.ToArray()
    auto_services  = $svcList.ToArray()
    wmi_entries    = $wmiList.ToArray()
    winlogon       = $winlogonObj
}

Write-Output '=== PERSISTENCE MECHANISMS AUDIT (READ-ONLY) ==='
Write-Output ("Run/RunOnce: {0} | Startup Files: {1} | Tasks: {2} | Auto Services: {3} | WMI: {4} | Winlogon Anomalies: {5} | Flagged: {6}" -f `
    $runEntries.Count, $startupFiles.Count, $tasksList.Count, $svcList.Count, $wmiList.Count, $wlAnomalies.Count, $flagged.Count)
if ($flagged.Count -gt 0) {
    $flagged | Format-Table source, name, signature, flags -AutoSize
} else {
    Write-Output 'No flagged persistence items.'
}

if ($JsonOut) {
    $resolvedOut = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonOut)
    $parent = Split-Path -Parent $resolvedOut
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $jsonText = $result | ConvertTo-Json -Depth 7 -ErrorAction Stop
    [System.IO.File]::WriteAllText($resolvedOut, [string]$jsonText, (New-Object System.Text.UTF8Encoding($false)))
    Write-Output "[OK] Persistence audit JSON saved to: $resolvedOut"
}

Write-Output '=== PERSISTENCE_AUDIT_DONE ==='
