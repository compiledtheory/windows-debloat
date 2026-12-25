#Requires -Version 5.1
<#
.SYNOPSIS
    Modular, non-destructive test runner for windows-debloat scripts.
.DESCRIPTION
    Discovers and executes every *.tests.ps1 module in tests/ using shared helpers
    from TestHelpers.ps1. Use -Filter to run a single suite (e.g. -Filter exclusions).
.EXAMPLE
    .\tests\run-tests.ps1
.EXAMPLE
    .\tests\run-tests.ps1 -Filter exclusions
#>
[CmdletBinding()]
param(
    [string]$Filter = '*'
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
$ScriptsDir = Join-Path $RepoRoot 'scripts'
$TmpRoot = Join-Path ([IO.Path]::GetTempPath()) ("wd_tests_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -Path $TmpRoot -ItemType Directory -Force | Out-Null

. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

$modules = @(Get-ChildItem -Path $PSScriptRoot -Filter '*.tests.ps1' -File |
    Where-Object { $_.BaseName -like "*$Filter*" } |
    Sort-Object Name)

if ($modules.Count -eq 0) {
    Write-Output "[WARN] No test modules matched filter '$Filter'."
    exit 1
}

try {
    foreach ($mod in $modules) {
        Write-Output "`n--- $($mod.Name) ---"
        . $mod.FullName
    }
} finally {
    if (Test-Path -LiteralPath $TmpRoot) {
        Remove-Item -LiteralPath $TmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output ("`n=== TEST SUMMARY: Modules={0} | Passed={1} | Failed={2} | Skipped={3} ===" -f $modules.Count, $script:Passed, $script:Failed, $script:Skipped)
if ($script:Failed -gt 0) { exit 1 }
exit 0
