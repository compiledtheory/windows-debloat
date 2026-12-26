#Requires -Version 5.1
<#
.SYNOPSIS
    Shared helper functions for winspect PowerShell scripts (pure ASCII, PS 5.1 safe).
#>

function Resolve-FsPath {
    param([string]$Path)
    if (-not $Path) { return $Path }
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Read-JsonFile {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $null }
    return ([System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
}

function Write-Utf8Json {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$InputObject,
        [int]$Depth = 7
    )
    $resolved = Resolve-FsPath $Path
    $parent = Split-Path -Parent $resolved
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $json = $InputObject | ConvertTo-Json -Depth $Depth -ErrorAction Stop
    [System.IO.File]::WriteAllText($resolved, [string]$json, (New-Object System.Text.UTF8Encoding($false)))
    return $resolved
}

function Write-AtomicJson {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$InputObject,
        [int]$Depth = 8
    )
    $resolved = Resolve-FsPath $Path
    $parent = Split-Path -Parent $resolved
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $tmp = "$resolved.tmp.$PID"
    $bak = "$resolved.bak"
    try {
        $json = $InputObject | ConvertTo-Json -Depth $Depth -ErrorAction Stop
        [System.IO.File]::WriteAllText($tmp, [string]$json, (New-Object System.Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $resolved) {
            [System.IO.File]::Replace($tmp, $resolved, $bak, $true)
            if (Test-Path -LiteralPath $bak) {
                Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
            }
        } else {
            [System.IO.File]::Move($tmp, $resolved)
        }
    } catch {
        if (Test-Path -LiteralPath $tmp) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
        throw
    }
    return $resolved
}

function Import-SectionJson {
    param(
        [string]$Path,
        $FallbackObj,
        [string]$FallbackProp,
        [string]$Label = 'JSON'
    )
    if ($Path) {
        $resolved = Resolve-FsPath $Path
        if (-not (Test-Path -LiteralPath $resolved)) {
            throw "$Label not found: $resolved"
        }
        return Read-JsonFile -Path $resolved
    }
    if ($FallbackObj -and $FallbackProp) {
        $prop = $FallbackObj.PSObject.Properties[$FallbackProp]
        if ($prop -and $null -ne $prop.Value) { return $prop.Value }
    }
    return $null
}

function Get-LocalMachineIdentity {
    $cs = Get-CimInstance -ClassName Win32_ComputerSystemProduct -ErrorAction SilentlyContinue
    $sid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
    return [PSCustomObject]@{
        hostname  = $env:COMPUTERNAME
        bios_uuid = if ($cs -and $cs.UUID) { [string]$cs.UUID } else { $null }
        user_sid  = [string]$sid
    }
}

function Get-ChromiumBrowserPaths {
    return @(
        [PSCustomObject]@{ Name = 'Chrome';  Root = "$env:LOCALAPPDATA\Google\Chrome\User Data" }
        [PSCustomObject]@{ Name = 'Edge';    Root = "$env:LOCALAPPDATA\Microsoft\Edge\User Data" }
        [PSCustomObject]@{ Name = 'Brave';   Root = "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data" }
        [PSCustomObject]@{ Name = 'Vivaldi'; Root = "$env:LOCALAPPDATA\Vivaldi\User Data" }
        [PSCustomObject]@{ Name = 'Opera';   Root = "$env:APPDATA\Opera Software\Opera Stable" }
        [PSCustomObject]@{ Name = 'OperaGX'; Root = "$env:APPDATA\Opera Software\Opera GX Stable" }
    )
}

function Get-RunKeyLocations {
    param([switch]$IncludeRunOnce)
    $locs = @(
        [PSCustomObject]@{ Label = 'HKCU\Run';   Hive = 'HKCU';   Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' }
        [PSCustomObject]@{ Label = 'HKLM\Run';   Hive = 'HKLM';   Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run' }
        [PSCustomObject]@{ Label = 'HKLM32\Run'; Hive = 'HKLM32'; Path = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run' }
    )
    if ($IncludeRunOnce) {
        $locs += @(
            [PSCustomObject]@{ Label = 'HKCU\RunOnce';   Hive = 'HKCU';   Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce' }
            [PSCustomObject]@{ Label = 'HKLM\RunOnce';   Hive = 'HKLM';   Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce' }
            [PSCustomObject]@{ Label = 'HKLM32\RunOnce'; Hive = 'HKLM32'; Path = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce' }
        )
    }
    return $locs
}
