#Requires -Version 5.1
<#
.SYNOPSIS
    Extended read-only audit: browser extensions, proxy/hosts/DNS hygiene,
    targeted disk-space breakdown, power plan/visual FX, and RAM/SSD upgrade specs.
.DESCRIPTION
    100% read-only and fast on slow mechanical HDDs (no recursive C:\ scan).
#>
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'

Write-Output "=== 1. BROWSER EXTENSIONS AUDIT ==="
$chromiumUserData = @(
    @{ Browser='Chrome';  Path="$env:LOCALAPPDATA\Google\Chrome\User Data" },
    @{ Browser='Edge';    Path="$env:LOCALAPPDATA\Microsoft\Edge\User Data" },
    @{ Browser='Brave';   Path="$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data" },
    @{ Browser='Vivaldi'; Path="$env:LOCALAPPDATA\Vivaldi\User Data" },
    @{ Browser='Opera';   Path="$env:APPDATA\Opera Software\Opera Stable" },
    @{ Browser='OperaGX'; Path="$env:APPDATA\Opera Software\Opera GX Stable" }
)
$extResults = New-Object System.Collections.Generic.List[object]
foreach ($cr in $chromiumUserData) {
    if (-not (Test-Path $cr.Path)) { continue }
    $profiles = @(
        if (Test-Path (Join-Path $cr.Path 'Extensions')) { @{ Name='Default'; ExtPath=(Join-Path $cr.Path 'Extensions') } }
        Get-ChildItem $cr.Path -Directory | Where-Object { $_.Name -match '^(Default|Profile \d+)$' } | ForEach-Object {
            $ep = Join-Path $_.FullName 'Extensions'
            if (Test-Path $ep) { @{ Name=$_.Name; ExtPath=$ep } }
        }
    )
    foreach ($pr in $profiles) {
        Get-ChildItem $pr.ExtPath -Directory | ForEach-Object {
            $extId = $_.Name
            $verDir = Get-ChildItem $_.FullName -Directory | Sort-Object Name -Descending | Select-Object -First 1
            if ($verDir) {
                $mfPath = Join-Path $verDir.FullName 'manifest.json'
                $name = '(unknown)'
                if (Test-Path $mfPath) {
                    $mf = [IO.File]::ReadAllText($mfPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
                    $name = $mf.name
                    if ($name -like '__MSG_*__') {
                        $key = $name -replace '^__|__$','' -replace '^MSG_',''
                        foreach ($loc in @('en','en_US','pl')) {
                            $msgFile = Join-Path $verDir.FullName "_locales\$loc\messages.json"
                            if (Test-Path $msgFile) {
                                $mj = [IO.File]::ReadAllText($msgFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
                                $prop = $mj.PSObject.Properties | Where-Object { $_.Name -ieq $key } | Select-Object -First 1
                                if ($prop -and $prop.Value.message) { $name = $prop.Value.message; break }
                            }
                        }
                    }
                }
                [void]$extResults.Add([PSCustomObject]@{ Browser=$cr.Browser; Profile=$pr.Name; Id=$extId; Version=$verDir.Name; Name=$name })
            }
        }
    }
}
$ffRoot = "$env:APPDATA\Mozilla\Firefox\Profiles"
if (Test-Path $ffRoot) {
    Get-ChildItem $ffRoot -Directory | ForEach-Object {
        $profName = $_.Name
        $ej = Join-Path $_.FullName 'extensions.json'
        if (Test-Path $ej) {
            $j = [IO.File]::ReadAllText($ej, [Text.Encoding]::UTF8) | ConvertFrom-Json
            $j.addons | Where-Object { $_.type -eq 'extension' -and $_.location -ne 'app-builtin' } | ForEach-Object {
                [void]$extResults.Add([PSCustomObject]@{ Browser='Firefox'; Profile=$profName; Id=$_.id; Version=$_.version; Name=$_.defaultLocale.name })
            }
        }
    }
}
if ($extResults.Count -gt 0) {
    $extResults | Format-Table -AutoSize | Out-String -Width 250
} else {
    Write-Output "(No third-party browser extensions found)"
}

Write-Output "=== 2. NETWORK, PROXY & HOSTS HYGIENE ==="
$inet = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
Write-Output ("WinINET ProxyEnable={0} | ProxyServer='{1}' | AutoConfigURL='{2}'" -f $inet.ProxyEnable, $inet.ProxyServer, $inet.AutoConfigURL)
$hostsLines = Get-Content 'C:\Windows\System32\drivers\etc\hosts' | Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' }
if ($hostsLines) {
    Write-Output "Custom hosts entries:"
    $hostsLines
} else {
    Write-Output "hosts file: Clean (no custom entries)"
}
Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object { $_.ServerAddresses.Count -gt 0 } |
    Select-Object InterfaceAlias, @{N='DNS';E={$_.ServerAddresses -join ', '}} | Format-Table -AutoSize | Out-String -Width 200

Write-Output "=== 3. TARGETED DISK-SPACE BREAKDOWN ==="
function Get-FolderMB($p) {
    if (-not (Test-Path $p)) { return $null }
    $sum = (Get-ChildItem $p -Recurse -File -Force | Measure-Object -Property Length -Sum).Sum
    return [math]::Round($sum / 1MB, 1)
}
$targets = @(
    @{ Name='C:\Windows.old'; Path='C:\Windows.old' },
    @{ Name='SoftwareDistribution\Download'; Path='C:\Windows\SoftwareDistribution\Download' },
    @{ Name='C:\Windows\Temp'; Path='C:\Windows\Temp' },
    @{ Name='User %TEMP%'; Path=$env:TEMP }
)
foreach ($t in $targets) {
    $mb = Get-FolderMB $t.Path
    if ($null -ne $mb) { Write-Output ("{0,-32}: {1} MB" -f $t.Name, $mb) }
    else { Write-Output ("{0,-32}: (not present)" -f $t.Name) }
}
Get-ChildItem -LiteralPath 'C:\' -Force -File |
    Where-Object { $_.Name -in @('hiberfil.sys','pagefile.sys','swapfile.sys') } |
    ForEach-Object {
        Write-Output ("{0,-32}: {1} MB" -f $_.FullName, [math]::Round($_.Length/1MB, 1))
    }

Write-Output "`n=== 4. POWER PLAN & VISUAL EFFECTS ==="
$scheme = powercfg /getactivescheme
$global:LASTEXITCODE = 0
Write-Output "Active Power Scheme: $scheme"
$vfx = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects'
$adv = Get-ItemProperty 'HKCU:\Control Panel\Desktop'
Write-Output ("VisualFXSetting={0} (0=LetWindowsChoose,1=BestAppearance,2=BestPerformance,3=Custom) | FontSmoothing={1}" -f $vfx.VisualFXSetting, $adv.FontSmoothing)

Write-Output "`n=== 5. HARDWARE UPGRADE READINESS (RAM & STORAGE) ==="
$memArr = Get-CimInstance Win32_PhysicalMemoryArray
$memArr | Select-Object MemoryDevices, @{N='MaxCapacity_GB';E={[math]::Round($_.MaxCapacity/1MB, 1)}} | Format-Table -AutoSize | Out-String -Width 200
$ddrMap = @{ 20='DDR'; 21='DDR2'; 24='DDR3'; 26='DDR4'; 34='DDR5' }
$ffMap  = @{ 8='DIMM'; 12='SO-DIMM' }
Get-CimInstance Win32_PhysicalMemory | Select-Object DeviceLocator,
    @{N='GB';E={[math]::Round($_.Capacity/1GB,1)}},
    Speed, ConfiguredVoltage,
    @{N='Type';E={ if($ddrMap.ContainsKey([int]$_.SMBIOSMemoryType)){$ddrMap[[int]$_.SMBIOSMemoryType]}else{$_.SMBIOSMemoryType} }},
    @{N='Form';E={ if($ffMap.ContainsKey([int]$_.FormFactor)){$ffMap[[int]$_.FormFactor]}else{$_.FormFactor} }},
    Manufacturer, PartNumber | Format-Table -AutoSize | Out-String -Width 250

Get-PhysicalDisk | Select-Object FriendlyName, MediaType, BusType, @{N='GB';E={[math]::Round($_.Size/1GB,1)}}, HealthStatus |
    Format-Table -AutoSize | Out-String -Width 250

Write-Output "=== EXTENDED_AUDIT_DONE ==="
