#Requires -Version 5.1
<#
.SYNOPSIS
    Opt-in, read-only network exposure & inbound firewall security audit.
.DESCRIPTION
    Inspects listening TCP ports, observable UDP endpoints, owning process/PID,
    executable path, Windows service ownership, binding scope (Localhost vs.
    LAN-Bound vs. All-Interfaces), enabled inbound Allow firewall rules,
    port-to-service hints, and potentially exposed management/unexpected listeners.

    Note: A listening port is NOT automatically externally accessible. Firewall
    rules, network interface profiles, routing, and NAT determine actual exposure.
.EXAMPLE
    .\audit-network-exposure.ps1
.EXAMPLE
    .\audit-network-exposure.ps1 -JsonOut .\network_exposure.json
#>
[CmdletBinding()]
param(
    [string]$JsonOut
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

$knownPorts = @{
    21    = 'FTP'
    22    = 'SSH'
    23    = 'Telnet'
    25    = 'SMTP'
    53    = 'DNS'
    80    = 'HTTP'
    110   = 'POP3'
    123   = 'NTP'
    135   = 'MS-RPC'
    137   = 'NetBIOS-NS'
    138   = 'NetBIOS-DGM'
    139   = 'NetBIOS-SSN'
    143   = 'IMAP'
    443   = 'HTTPS'
    445   = 'SMB'
    1433  = 'MSSQL'
    1900  = 'SSDP/UPnP'
    2375  = 'Docker-API (Unencrypted)'
    2376  = 'Docker-API (TLS)'
    3306  = 'MySQL'
    3389  = 'RDP'
    5040  = 'Windows Delivery/CDP'
    5353  = 'mDNS'
    5355  = 'LLMNR'
    5432  = 'PostgreSQL'
    5900  = 'VNC'
    5985  = 'WinRM-HTTP'
    5986  = 'WinRM-HTTPS'
    6379  = 'Redis'
    7680  = 'Delivery Optimization'
    8080  = 'HTTP-Alt'
    8443  = 'HTTPS-Alt'
    27017 = 'MongoDB'
}

$mgmtPorts = @(21, 22, 23, 139, 445, 1433, 2375, 2376, 3306, 3389, 5432, 5900, 5985, 5986, 6379, 27017)

function Get-BindingScope([string]$Address) {
    if (-not $Address) { return 'Unknown' }
    if ($Address -in @('127.0.0.1', '::1', '::ffff:127.0.0.1')) { return 'Localhost' }
    if ($Address -in @('0.0.0.0', '::', '*')) { return 'All-Interfaces' }
    return 'LAN-Bound'
}

# Build PID -> Process & Service maps
$procMap = @{}
Get-Process -ErrorAction SilentlyContinue | ForEach-Object {
    $pPath = $null
    try { $pPath = $_.Path } catch { }
    $procMap[[int]$_.Id] = @{ name = $_.Name; path = $pPath }
}

$svcMap = @{}
Get-CimInstance -ClassName Win32_Service -Filter 'State = "Running"' -ErrorAction SilentlyContinue | ForEach-Object {
    $spid = [int]$_.ProcessId
    if ($spid -gt 0) {
        if (-not $svcMap.ContainsKey($spid)) { $svcMap[$spid] = New-Object System.Collections.Generic.List[string] }
        [void]$svcMap[$spid].Add([string]$_.Name)
    }
}

# Collect active network profiles for context
$netProfiles = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | ForEach-Object {
    [ordered]@{
        interface = [string]$_.InterfaceAlias
        category  = [string]$_.NetworkCategory
        name      = [string]$_.Name
    }
})

# --- 1. Listening TCP Ports ---
$tcpListeners = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
    Sort-Object LocalPort, LocalAddress |
    ForEach-Object {
        $procId = [int]$_.OwningProcess
        $pInfo = if ($procMap.ContainsKey($procId)) { $procMap[$procId] } else { @{ name = 'Unknown'; path = $null } }
        $svcs = if ($svcMap.ContainsKey($procId)) { ($svcMap[$procId] | Sort-Object -Unique) -join ', ' } else { '' }
        $port = [int]$_.LocalPort
        $scope = Get-BindingScope ([string]$_.LocalAddress)
        $hint = if ($knownPorts.ContainsKey($port)) { $knownPorts[$port] } else { '' }

        $flags = New-Object System.Collections.Generic.List[string]
        if ($scope -ne 'Localhost' -and $mgmtPorts -contains $port) {
            [void]$flags.Add('ExposedMgmtPort')
        }
        if ($scope -ne 'Localhost' -and $pInfo.path -and $pInfo.path -match '\\Temp\\|\\Downloads\\|\\AppData\\Local\\Temp\\') {
            [void]$flags.Add('SuspiciousPath')
        }
        if ($scope -ne 'Localhost' -and $pInfo.name -eq 'Unknown' -and $procId -ne 4) {
            [void]$flags.Add('UnknownOwner')
        }

        [ordered]@{
            protocol = 'TCP'
            address  = [string]$_.LocalAddress
            port     = $port
            scope    = $scope
            service_hint = $hint
            pid      = $procId
            process  = [string]$pInfo.name
            service  = $svcs
            path     = if ($pInfo.path) { [string]$pInfo.path } else { '' }
            flags    = @($flags)
        }
    })

# --- 2. Listening UDP Endpoints ---
$udpEndpoints = @(Get-NetUDPEndpoint -ErrorAction SilentlyContinue |
    Sort-Object LocalPort, LocalAddress |
    ForEach-Object {
        $procId = [int]$_.OwningProcess
        $pInfo = if ($procMap.ContainsKey($procId)) { $procMap[$procId] } else { @{ name = 'Unknown'; path = $null } }
        $svcs = if ($svcMap.ContainsKey($procId)) { ($svcMap[$procId] | Sort-Object -Unique) -join ', ' } else { '' }
        $port = [int]$_.LocalPort
        $scope = Get-BindingScope ([string]$_.LocalAddress)
        $hint = if ($knownPorts.ContainsKey($port)) { $knownPorts[$port] } else { '' }

        $flags = New-Object System.Collections.Generic.List[string]
        if ($scope -ne 'Localhost' -and $mgmtPorts -contains $port) {
            [void]$flags.Add('ExposedMgmtPort')
        }

        [ordered]@{
            protocol = 'UDP'
            address  = [string]$_.LocalAddress
            port     = $port
            scope    = $scope
            service_hint = $hint
            pid      = $procId
            process  = [string]$pInfo.name
            service  = $svcs
            path     = if ($pInfo.path) { [string]$pInfo.path } else { '' }
            flags    = @($flags)
        }
    })

# --- 3. Enabled Inbound Allow Firewall Rules ---
$fwError = $null
$fwRules = @()
try {
    $fwRaw = @(Get-NetFirewallRule -Direction Inbound -Enabled True -Action Allow -ErrorAction Stop | Select-Object -First 250)
    $fwRules = @($fwRaw | ForEach-Object {
        $pf = $_ | Get-NetFirewallPortFilter -ErrorAction SilentlyContinue
        $af = $_ | Get-NetFirewallAddressFilter -ErrorAction SilentlyContinue
        [ordered]@{
            name           = [string]$_.DisplayName
            profile        = [string]$_.Profile
            protocol       = if ($pf) { [string]$pf.Protocol } else { 'Any' }
            local_port     = if ($pf) { ([string]($pf.LocalPort -join ',')) } else { 'Any' }
            remote_address = if ($af) { ([string]($af.RemoteAddress -join ',')) } else { 'Any' }
        }
    } | Sort-Object local_port, name)
} catch {
    $fwError = "Unavailable ($($_.Exception.Message.Trim()))"
}

$flagged = @(@($tcpListeners) + @($udpEndpoints) | Where-Object { @($_.flags).Count -gt 0 })
$nonLocalTcp = @($tcpListeners | Where-Object { $_.scope -ne 'Localhost' })

$result = [ordered]@{
    timestamp        = (Get-Date).ToString('o')
    hostname         = $env:COMPUTERNAME
    note             = 'A listening port is not automatically externally accessible. Firewall rules, network profiles, routing, and NAT affect actual exposure.'
    fw_error         = $fwError
    network_profiles = $netProfiles
    summary          = [ordered]@{
        tcp_listen_count    = $tcpListeners.Count
        udp_endpoint_count  = $udpEndpoints.Count
        non_localhost_tcp   = $nonLocalTcp.Count
        flagged_count       = $flagged.Count
        inbound_allow_rules = if ($fwError) { $null } else { $fwRules.Count }
    }
    flagged_listeners = $flagged
    tcp_listeners     = $tcpListeners
    udp_endpoints     = $udpEndpoints
    inbound_fw_rules  = $fwRules
}

Write-Output '=== NETWORK EXPOSURE AUDIT (READ-ONLY) ==='
Write-Output ("Note: " + $result.note)
Write-Output ("TCP Listeners: {0} ({1} non-localhost) | UDP Endpoints: {2} | Flagged: {3} | Inbound Allow Rules: {4}" -f `
    $result.summary.tcp_listen_count, $result.summary.non_localhost_tcp,
    $result.summary.udp_endpoint_count, $result.summary.flagged_count,
    $result.summary.inbound_allow_rules)

Write-Output "`n=== FLAGGED LISTENERS (MANAGEMENT / UNEXPECTED) ==="
if ($flagged.Count -gt 0) {
    $flagged | ForEach-Object {
        [PSCustomObject]@{
            Proto   = $_.protocol
            Port    = $_.port
            Hint    = $_.service_hint
            Scope   = $_.scope
            Address = $_.address
            PID     = $_.pid
            Process = $_.process
            Service = $_.service
            Flags   = ($_.flags -join ',')
        }
    } | Format-Table -AutoSize
} else {
    Write-Output 'None flagged.'
}

Write-Output '=== LISTENING TCP PORTS ==='
$tcpListeners | ForEach-Object {
    [PSCustomObject]@{
        Port    = $_.port
        Hint    = $_.service_hint
        Scope   = $_.scope
        Address = $_.address
        PID     = $_.pid
        Process = $_.process
        Service = $_.service
    }
} | Format-Table -AutoSize

if ($JsonOut) {
    $resolvedOut = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonOut)
    $parent = Split-Path -Parent $resolvedOut
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    [IO.File]::WriteAllText($resolvedOut, ($result | ConvertTo-Json -Depth 7), (New-Object Text.UTF8Encoding($false)))
    Write-Output "[OK] Network exposure JSON saved to: $resolvedOut"
}

Write-Output '=== NETWORK_EXPOSURE_AUDIT_DONE ==='
