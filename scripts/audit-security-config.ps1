#Requires -Version 5.1
<#
.SYNOPSIS
    Opt-in, read-only Windows security configuration audit.
.DESCRIPTION
    Checks Defender RTP/signatures, Firewall profiles (Domain/Private/Public),
    UAC configuration, Secure Boot, BitLocker encryption, recent Windows updates,
    SMBv1 availability, RDP/NLA, Remote Assistance, and PowerShell execution policy
    (informational only - not treated as a security boundary).
.EXAMPLE
    .\audit-security-config.ps1
.EXAMPLE
    .\audit-security-config.ps1 -JsonOut .\security_config.json
#>
[CmdletBinding()]
param(
    [string]$JsonOut
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

$checks = New-Object System.Collections.Generic.List[object]

function Add-SecCheck([string]$Name, [string]$Status, [string]$Value, [string]$Detail = '') {
    [void]$checks.Add([PSCustomObject]@{
        name   = $Name
        status = $Status
        value  = $Value
        detail = $Detail
    })
}

# 1. Microsoft Defender RTP & Signature Status
$defender = $null
try {
    $mp = Get-MpComputerStatus -ErrorAction Stop
    $rtp = [bool]$mp.RealTimeProtectionEnabled
    $tp  = $mp.IsTamperProtected
    $sigAge = $mp.AntivirusSignatureAge
    $sigVer = [string]$mp.AntivirusSignatureVersion
    $sigDate = if ($mp.AntivirusSignatureLastUpdated) { ([datetime]$mp.AntivirusSignatureLastUpdated).ToString('yyyy-MM-dd HH:mm') } else { 'N/A' }
    $lastQuick = if ($mp.QuickScanStartTime) { ([datetime]$mp.QuickScanStartTime).ToString('yyyy-MM-dd HH:mm') } else { 'Never / N/A' }
    $defender = @{
        rtp_enabled      = $rtp
        tamper_protected = $tp
        signature_ver    = $sigVer
        signature_age_d  = $sigAge
        signature_date   = $sigDate
        last_quick_scan  = $lastQuick
    }
    $rtpStatus = if ($rtp) { 'OK' } else { 'Warn' }
    Add-SecCheck 'Defender Real-Time Protection' $rtpStatus ($(if ($rtp) { 'Enabled' } else { 'Disabled' })) "TamperProtection=$tp | LastQuickScan=$lastQuick"
    $sigStatus = if ($null -ne $sigAge -and $sigAge -le 7) { 'OK' } else { 'Warn' }
    Add-SecCheck 'Defender Signatures' $sigStatus "Age: $sigAge d ($sigDate)" "Version=$sigVer"
} catch {
    Add-SecCheck 'Defender Status' 'Unavailable' 'N/A' $_.Exception.Message.Trim()
}

# 2. Firewall Status (Domain / Private / Public)
$fwProfiles = @()
try {
    $fwRaw = @(Get-NetFirewallProfile -ErrorAction Stop)
    foreach ($fp in $fwRaw) {
        $enabled = [bool]$fp.Enabled
        $fwProfiles += @{
            name    = [string]$fp.Name
            enabled = $enabled
            inbound = [string]$fp.DefaultInboundAction
        }
        Add-SecCheck "Firewall ($($fp.Name))" ($(if ($enabled) { 'OK' } else { 'Warn' })) ($(if ($enabled) { 'Enabled' } else { 'Disabled' })) "DefaultInbound=$($fp.DefaultInboundAction)"
    }
} catch {
    Add-SecCheck 'Firewall Profiles' 'Unavailable' 'N/A' "Run elevated to query ($($_.Exception.Message.Trim()))"
}

# 3. UAC Configuration
$uacPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
$uac = $null
try {
    $up = Get-ItemProperty -LiteralPath $uacPath -ErrorAction Stop
    if ($null -eq $up.EnableLUA -or $null -eq $up.ConsentPromptBehaviorAdmin) {
        Add-SecCheck 'UAC Configuration' 'Unavailable' 'N/A' 'EnableLUA or ConsentPromptBehaviorAdmin property missing'
    } else {
        $enableLua = [int]$up.EnableLUA
        $consentAdmin = [int]$up.ConsentPromptBehaviorAdmin
        $secureDesktop = if ($null -ne $up.PromptOnSecureDesktop) { [int]$up.PromptOnSecureDesktop } else { -1 }
        $uac = [PSCustomObject]@{
            enable_lua             = $enableLua
            consent_behavior_admin = $consentAdmin
            prompt_secure_desktop  = $secureDesktop
        }
        $uacStatus = if ($enableLua -eq 1 -and $consentAdmin -ne 0) { 'OK' } else { 'Warn' }
        $uacDesc = switch ($consentAdmin) {
            0 { 'Elevate without prompting' }
            1 { 'Prompt for credentials (secure desktop)' }
            2 { 'Prompt for consent (secure desktop)' }
            3 { 'Prompt for credentials' }
            4 { 'Prompt for consent' }
            5 { 'Prompt for consent (non-Windows binaries)' }
            default { "Level $consentAdmin" }
        }
        Add-SecCheck 'UAC Configuration' $uacStatus ($(if ($enableLua -eq 1) { "Enabled ($uacDesc)" } else { 'Disabled (EnableLUA=0)' })) "PromptOnSecureDesktop=$secureDesktop"
    }
} catch {
    Add-SecCheck 'UAC Configuration' 'Unavailable' 'N/A' $_.Exception.Message.Trim()
}

# 4. Secure Boot Status
$secureBoot = $null
try {
    $sb = Confirm-SecureBootUEFI -ErrorAction Stop
    $secureBoot = [bool]$sb
    Add-SecCheck 'Secure Boot' ($(if ($sb) { 'OK' } else { 'Warn' })) ($(if ($sb) { 'Enabled' } else { 'Disabled' })) 'UEFI firmware check'
} catch {
    Add-SecCheck 'Secure Boot' 'Unavailable' 'N/A' $_.Exception.Message.Trim()
}

# 5. BitLocker Encryption Status
$bitlocker = @()
try {
    $blRaw = @(Get-BitLockerVolume -ErrorAction Stop)
    foreach ($bv in $blRaw) {
        $ps = [string]$bv.ProtectionStatus
        $vs = [string]$bv.VolumeStatus
        $bitlocker += @{
            mount      = [string]$bv.MountPoint
            protection = $ps
            status     = $vs
            pct        = $bv.EncryptionPercentage
        }
        $blStatus = if ($ps -eq 'On') { 'OK' } else { 'Info' }
        Add-SecCheck "BitLocker ($($bv.MountPoint))" $blStatus "$ps ($vs)" "Encrypted=$($bv.EncryptionPercentage)%"
    }
} catch {
    Add-SecCheck 'BitLocker Encryption' 'Unavailable' 'N/A' "Run elevated / edition may not support BitLocker ($($_.Exception.Message.Trim()))"
}

# 6. Windows Security Updates (HotFixes)
$updates = $null
try {
    $hfs = @(Get-HotFix -ErrorAction Stop | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending)
    $latest = $hfs | Select-Object -First 1
    $recent90 = @($hfs | Where-Object { $_.InstalledOn -ge (Get-Date).AddDays(-90) }).Count
    $latestDate = if ($latest) { ([datetime]$latest.InstalledOn).ToString('yyyy-MM-dd') } else { 'N/A' }
    $latestId = if ($latest) { [string]$latest.HotFixID } else { 'N/A' }
    $daysSince = if ($latest) { [int]((Get-Date) - [datetime]$latest.InstalledOn).TotalDays } else { $null }
    $updates = @{
        latest_id   = $latestId
        latest_date = $latestDate
        days_since  = $daysSince
        count_90d   = $recent90
        total_found = $hfs.Count
    }
    $updStatus = if ($null -ne $daysSince -and $daysSince -le 60) { 'OK' } else { 'Warn' }
    $detailUpd = if ($null -ne $daysSince) { "$daysSince d ago | $recent90 update(s) in last 90d" } else { 'No InstalledOn timestamps available' }
    Add-SecCheck 'Windows Security Updates' $updStatus "Latest: $latestId ($latestDate)" $detailUpd
} catch {
    Add-SecCheck 'Windows Security Updates' 'Unavailable' 'N/A' $_.Exception.Message.Trim()
}

# 7. SMBv1 Availability
$smb1 = $null
try {
    $sc = Get-SmbServerConfiguration -ErrorAction Stop
    $smb1 = [bool]$sc.EnableSMB1Protocol
    Add-SecCheck 'SMBv1 Protocol' ($(if (-not $smb1) { 'OK' } else { 'Warn' })) ($(if ($smb1) { 'Enabled (legacy risk)' } else { 'Disabled' })) "EnableSMB2Protocol=$($sc.EnableSMB2Protocol)"
} catch {
    $regSmb1 = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters' -Name 'SMB1' -ErrorAction SilentlyContinue).SMB1
    if ($null -ne $regSmb1) {
        $smb1 = ([int]$regSmb1 -eq 1)
        Add-SecCheck 'SMBv1 Protocol' ($(if (-not $smb1) { 'OK' } else { 'Warn' })) ($(if ($smb1) { 'Enabled (registry)' } else { 'Disabled (registry)' })) ''
    } else {
        Add-SecCheck 'SMBv1 Protocol' 'Unavailable' 'N/A' $_.Exception.Message.Trim()
    }
}

# 8. RDP Configuration & NLA
$rdp = $null
try {
    $tsDeny = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name 'fDenyTSConnections' -ErrorAction Stop).fDenyTSConnections
    $rdpEnabled = ([int]$tsDeny -eq 0)
    $nlaVal = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name 'UserAuthentication' -ErrorAction SilentlyContinue).UserAuthentication
    $nlaEnabled = ($null -ne $nlaVal -and [int]$nlaVal -eq 1)
    $rdp = @{ enabled = $rdpEnabled; nla_enabled = $nlaEnabled }
    $rdpStatus = if (-not $rdpEnabled) { 'OK' } elseif ($nlaEnabled) { 'Info' } else { 'Warn' }
    Add-SecCheck 'RDP & NLA' $rdpStatus ($(if ($rdpEnabled) { 'RDP Enabled' } else { 'RDP Disabled' })) "NLA=$(if ($nlaEnabled) { 'Enabled' } else { 'Disabled/N/A' })"
} catch {
    Add-SecCheck 'RDP & NLA' 'Unavailable' 'N/A' $_.Exception.Message.Trim()
}

# 9. Remote Assistance
$raEnabled = $null
try {
    $raVal = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance' -Name 'fAllowToGetHelp' -ErrorAction Stop).fAllowToGetHelp
    $raEnabled = ([int]$raVal -eq 1)
    Add-SecCheck 'Remote Assistance' ($(if (-not $raEnabled) { 'OK' } else { 'Info' })) ($(if ($raEnabled) { 'Allowed' } else { 'Disabled' })) 'fAllowToGetHelp registry setting'
} catch {
    Add-SecCheck 'Remote Assistance' 'Unavailable' 'N/A' $_.Exception.Message.Trim()
}

# 10. PowerShell Execution Policy (Informational only)
$execPolicy = @()
try {
    $execPolicy = @(Get-ExecutionPolicy -List -ErrorAction Stop | ForEach-Object {
        @{ scope = [string]$_.Scope; policy = [string]$_.ExecutionPolicy }
    })
    $effPol = [string](Get-ExecutionPolicy -ErrorAction SilentlyContinue)
    Add-SecCheck 'PowerShell Execution Policy' 'Info' $effPol 'Informational only - not a security boundary'
} catch {
    Add-SecCheck 'PowerShell Execution Policy' 'Unavailable' 'N/A' $_.Exception.Message.Trim()
}

$okCount   = @($checks | Where-Object { $_.status -eq 'OK' }).Count
$warnCount = @($checks | Where-Object { $_.status -eq 'Warn' }).Count
$infoCount = @($checks | Where-Object { $_.status -eq 'Info' }).Count
$unavCount = @($checks | Where-Object { $_.status -eq 'Unavailable' }).Count

$result = [PSCustomObject]@{
    timestamp = (Get-Date).ToString('o')
    hostname  = $env:COMPUTERNAME
    note      = 'PowerShell execution policy is reported for informational purposes only and is not treated as a security boundary.'
    summary   = [PSCustomObject]@{
        ok_count          = $okCount
        warn_count        = $warnCount
        info_count        = $infoCount
        unavailable_count = $unavCount
        total_checks      = $checks.Count
    }
    checks           = $checks.ToArray()
    defender         = $defender
    firewall         = $fwProfiles
    uac              = $uac
    secure_boot      = $secureBoot
    bitlocker        = $bitlocker
    updates          = $updates
    smb1_enabled     = $smb1
    rdp              = $rdp
    remote_assist    = $raEnabled
    execution_policy = $execPolicy
}

Write-Output '=== WINDOWS SECURITY CONFIGURATION AUDIT (READ-ONLY) ==='
Write-Output ("Summary: OK={0} | Warn={1} | Info={2} | Unavailable={3}" -f $okCount, $warnCount, $infoCount, $unavCount)
$checks | ForEach-Object {
    [PSCustomObject]@{
        Check  = $_.name
        Status = $_.status
        Value  = $_.value
        Detail = $_.detail
    }
} | Format-Table -AutoSize

if ($JsonOut) {
    $resolvedOut = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonOut)
    $parent = Split-Path -Parent $resolvedOut
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $plain = [PSCustomObject]$result
    $jsonText = $plain | ConvertTo-Json -Depth 7 -ErrorAction Stop
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($resolvedOut, [string]$jsonText, $utf8NoBom)
    Write-Output "[OK] Security config JSON saved to: $resolvedOut"
}

Write-Output '=== SECURITY_CONFIG_AUDIT_DONE ==='
