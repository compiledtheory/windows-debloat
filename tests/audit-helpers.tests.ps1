# Unit tests for shared helpers and audit script helper functions
$commonPath = Join-Path (Join-Path $ScriptsDir 'lib') 'common.ps1'
. $commonPath

# 1. common.ps1 Write-AtomicJson + cleanup
$ajFile = Join-Path $TmpRoot 'atomic test.json'
Write-AtomicJson -Path $ajFile -InputObject ([PSCustomObject]@{ ok = $true; count = 3 }) | Out-Null
$ajRead = Read-JsonFile -Path $ajFile
Assert-Eq $ajRead.count 3 'Common: Write-AtomicJson and Read-JsonFile round-trip'
Assert-True (-not (Test-Path -LiteralPath "$ajFile.bak")) 'Common: Write-AtomicJson cleaned up .bak'
Assert-True ((Get-ChromiumBrowserPaths).Count -ge 6) 'Common: Get-ChromiumBrowserPaths returns browsers'
Assert-True ((Get-RunKeyLocations -IncludeRunOnce).Count -eq 6) 'Common: Get-RunKeyLocations includes RunOnce'

# 2. run-audit-only.ps1 refuses invocation without explicit -AuditOnly (exit code 2)
$raoPath = Join-Path $ScriptsDir 'run-audit-only.ps1'
$p = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$raoPath`"") -Wait -PassThru -NoNewWindow
Assert-Eq $p.ExitCode 2 'AuditOnly: Refuses execution without -AuditOnly (exit 2)'

# 3. audit-network-exposure.ps1 Get-BindingScope
Import-ScriptFunctions -Path (Join-Path $ScriptsDir 'audit-network-exposure.ps1') -Names @('Get-BindingScope')
Assert-Eq (Get-BindingScope '127.0.0.1') 'Localhost' 'NetExposure: 127.0.0.1 is Localhost'
Assert-Eq (Get-BindingScope '127.0.0.2') 'Localhost' 'NetExposure: 127.0.0.2 is Localhost'
Assert-Eq (Get-BindingScope '::1') 'Localhost' 'NetExposure: ::1 is Localhost'
Assert-Eq (Get-BindingScope '0.0.0.0') 'All-Interfaces' 'NetExposure: 0.0.0.0 is All-Interfaces'
Assert-Eq (Get-BindingScope '192.168.1.10') 'LAN-Bound' 'NetExposure: RFC1918 IP is LAN-Bound'

# 4. audit-persistence.ps1 Resolve-ExePath & Test-UnusualPath
Import-ScriptFunctions -Path (Join-Path $ScriptsDir 'audit-persistence.ps1') -Names @('Resolve-ExePath', 'Test-UnusualPath')
Assert-Eq (Resolve-ExePath '"C:\Program Files\App\app.exe" --flag') 'C:\Program Files\App\app.exe' 'Persistence: Resolve-ExePath handles quoted path with args'
Assert-True (Test-UnusualPath 'C:\Users\bob\AppData\Local\Temp\evil.exe') 'Persistence: Test-UnusualPath flags Temp'
Assert-True (Test-UnusualPath 'powershell.exe -enc AAAA') 'Persistence: Test-UnusualPath flags encoded PowerShell'
Assert-True (-not (Test-UnusualPath 'C:\Program Files\App\app.exe')) 'Persistence: Test-UnusualPath allows normal Program Files path'
