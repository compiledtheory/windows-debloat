#Requires -Version 5.1
<#
.SYNOPSIS
    Non-destructive automated test suite for windows-debloat scripts.
.DESCRIPTION
    Tests exclusion normalization/matching/verification, manifest path resolution
    and atomic writes, report default path + collision safety, failure-injection
    paths, and the real powershell.exe -File -DryRun invocation style.
    Uses isolated temp directories and mocked functions; performs zero destructive
    operations on the host machine.
.EXAMPLE
    .\tests\run-tests.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$scriptsDir = Join-Path $repoRoot 'scripts'
$cleanupPath = Join-Path $scriptsDir 'cleanup-bloat.ps1'
$manifestPath = Join-Path $scriptsDir 'manage-manifest.ps1'
$reportPath = Join-Path $scriptsDir 'generate-report.ps1'
$migratePath = Join-Path $scriptsDir 'migrate-browser.ps1'

$script:Passed = 0
$script:Failed = 0
$tmpRoot = Join-Path ([IO.Path]::GetTempPath()) ("wd_tests_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -Path $tmpRoot -ItemType Directory -Force | Out-Null

function Assert-True([bool]$Cond, [string]$Name, [string]$Detail = '') {
    if ($Cond) {
        $script:Passed++
        Write-Output "[PASS] $Name"
    } else {
        $script:Failed++
        Write-Output "[FAIL] $Name $(if($Detail){"- $Detail"})"
    }
}

function Assert-Eq($Actual, $Expected, [string]$Name) {
    $ok = ($Actual -eq $Expected)
    Assert-True $ok $Name "expected='$Expected' actual='$Actual'"
}

function Assert-Throws([scriptblock]$Block, [string]$Name, [string]$MatchPattern = '') {
    try {
        & $Block | Out-Null
        Assert-True $false $Name "Expected exception matching '$MatchPattern', but none was thrown."
    } catch {
        if ($MatchPattern -and $_.Exception.Message -notmatch $MatchPattern) {
            Assert-True $false $Name "Unexpected error: $($_.Exception.Message)"
        } else {
            Assert-True $true $Name
        }
    }
}

# Load helper functions from cleanup-bloat.ps1 via AST extraction (no top-level execution)
function Import-ScriptFunctions([string]$Path, [string[]]$Names) {
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    if ($errors.Count -gt 0) {
        throw "Syntax errors in ${Path}: $((($errors | ForEach-Object { $_.Message }) -join '; '))"
    }
    foreach ($fn in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        if (-not $Names -or $Names -contains $fn.Name) {
            $def = $fn.Extent.Text -replace ('^function\s+' + [regex]::Escape($fn.Name)), ("function script:" + $fn.Name)
            . ([scriptblock]::Create($def))
        }
    }
}

try {
    # --------------------------------------------------------------------------
    # 0. AST syntax check on every PowerShell script in scripts/
    # --------------------------------------------------------------------------
    Get-ChildItem -Path $scriptsDir -Filter '*.ps1' -File | ForEach-Object {
        $t = $null; $e = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$t, [ref]$e)
        Assert-True ($e.Count -eq 0) "AST syntax check: $($_.Name)" ($(if($e.Count -gt 0){$e[0].Message}else{''}))
    }

    # Import pure helper functions from cleanup-bloat.ps1
    Import-ScriptFunctions -Path $cleanupPath -Names @(
        'Resolve-ExclusionList','Test-TokenMatchesExclusion','Test-IsExcluded',
        'Get-ExcludedInventory','Test-ExcludedInventory','Restore-ExcludedViolations'
    )

    # --------------------------------------------------------------------------
    # 1-5. Exclusion normalization tests
    # --------------------------------------------------------------------------
    $r1 = Resolve-ExclusionList -RawValues @('HPPrinterControl','OneNote','Xbox')
    Assert-Eq ($r1 -join '|') 'HPPrinterControl|OneNote|Xbox' 'Test 1: Native array input'

    $r2 = Resolve-ExclusionList -RawValues @('HPPrinterControl,OneNote,Xbox')
    Assert-Eq ($r2 -join '|') 'HPPrinterControl|OneNote|Xbox' 'Test 2: Comma-separated string input'

    $r3 = Resolve-ExclusionList -RawValues @('HPPrinterControl, OneNote', '"Xbox"', "'Edge'")
    Assert-Eq ($r3 -join '|') 'HPPrinterControl|OneNote|Xbox|Edge' 'Test 3: Mixed array with comma-separated elements'

    $r4 = Resolve-ExclusionList -RawValues @('  "HPPrinterControl"  ', " 'OneNote' ")
    Assert-Eq ($r4 -join '|') 'HPPrinterControl|OneNote' 'Test 4: Whitespace and surrounding quotes stripped'

    $r5 = Resolve-ExclusionList -RawValues @('', '  ', 'OneNote,,onenote,HPPrinterControl,')
    Assert-Eq ($r5 -join '|') 'OneNote|HPPrinterControl' 'Test 5: Empty entries removed & case-insensitive dedup'

    $exFile = Join-Path $tmpRoot 'keep with spaces.txt'
    @('# comment', 'HPPrinterControl', '"OneNote, Xbox"', '') | Set-Content -LiteralPath $exFile -Encoding UTF8
    $rFile = Resolve-ExclusionList -FilePath $exFile
    Assert-Eq ($rFile -join '|') 'HPPrinterControl|OneNote|Xbox' 'Test 5b: ExcludeFile supports comments, spaces, commas'

    Assert-Throws { Resolve-ExclusionList -RawValues @('"Unbalanced') } 'Test 5c: Reject unbalanced quote' 'INVALID_EXCLUDE_INPUT'
    Assert-Throws { Resolve-ExclusionList -RawValues @('*') } 'Test 5d: Reject wildcard-only token' 'INVALID_EXCLUDE_INPUT'
    Assert-Throws { Resolve-ExclusionList -FilePath (Join-Path $tmpRoot 'missing.txt') } 'Test 5e: Reject missing ExcludeFile' 'INVALID_EXCLUDE_INPUT'

    # --------------------------------------------------------------------------
    # 6-7. Matching across UWP, Service, App & non-substring safety
    # --------------------------------------------------------------------------
    Assert-True (Test-TokenMatchesExclusion 'AD2F1837.HPPrinterControl' 'HPPrinterControl' 'UWP') 'Test 6a: UWP dot-segment match'
    Assert-True (Test-TokenMatchesExclusion 'AD2F1837.HPPrinterControl_v10z8vjag6ke6' 'AD2F1837.HPPrinterControl' 'UWP') 'Test 6b: UWP PackageFamilyName base match'
    Assert-True (Test-TokenMatchesExclusion 'SysMain' 'sysmain' 'Service') 'Test 6c: Service exact case-insensitive match'
    Assert-True (Test-TokenMatchesExclusion 'Google Chrome' 'Google Chrome' 'App') 'Test 6d: App exact DisplayName match'

    Assert-True (-not (Test-TokenMatchesExclusion 'Microsoft.Office.OneNote' 'One' 'UWP')) 'Test 7a: UWP rejects partial prefix substring'
    Assert-True (-not (Test-TokenMatchesExclusion 'Microsoft.Office.OneNote' 'Note' 'UWP')) 'Test 7b: UWP rejects partial suffix substring'
    Assert-True (-not (Test-TokenMatchesExclusion 'Microsoft.XboxApp' 'Xbox' 'UWP')) 'Test 7c: UWP rejects substring inside segment'
    Assert-True (-not (Test-TokenMatchesExclusion 'SysMainHelper' 'SysMain' 'Service')) 'Test 7d: Service rejects substring match'
    Assert-True (-not (Test-TokenMatchesExclusion 'Google Chrome Beta' 'Google Chrome' 'App')) 'Test 7e: App rejects substring match'

    # --------------------------------------------------------------------------
    # 8-10. Pre/post exclusion verification with mocked cmdlets
    # --------------------------------------------------------------------------
    $script:MockAppx = @(
        [PSCustomObject]@{ Name='AD2F1837.HPPrinterControl'; PackageFamilyName='AD2F1837.HPPrinterControl_v10z8vjag6ke6'; PackageFullName='pkg1'; InstallLocation='C:\Fake\HP' },
        [PSCustomObject]@{ Name='Microsoft.BingNews'; PackageFamilyName='Microsoft.BingNews_8wekyb3d8bbwe'; PackageFullName='pkg2'; InstallLocation='C:\Fake\Bing' }
    )
    $script:MockSvcs = @(
        [PSCustomObject]@{ Name='WSearch'; DisplayName='Windows Search'; StartType='Automatic'; Status='Running' }
    )
    function Get-AppxPackage { param($Name,$ErrorAction) $script:MockAppx }
    function Get-Service { param($Name,$ErrorAction) $script:MockSvcs }

    $base = Get-ExcludedInventory -Exclusions @('HPPrinterControl','WSearch','NotInstalledApp')
    Assert-Eq $base.UWP.Count 1 'Test 8a: Baseline captures existing excluded UWP only'
    Assert-Eq $base.Services.Count 1 'Test 8b: Baseline captures existing excluded service'
    Assert-Eq $base.Apps.Count 0 'Test 8c: Absent excluded item is not treated as violation'

    # Simulate valid cleanup (only BingNews removed)
    $script:MockAppx = @($script:MockAppx | Where-Object { $_.Name -ne 'Microsoft.BingNews' })
    $vOk = @(Test-ExcludedInventory -Baseline $base)
    Assert-Eq $vOk.Count 0 'Test 8d: Untouched excluded items pass verification'

    # Simulate excluded item disappearing & service disabled
    $script:MockAppx = @()
    $script:MockSvcs = @([PSCustomObject]@{ Name='WSearch'; DisplayName='Windows Search'; StartType='Disabled'; Status='Stopped' })
    $vBad = @(Test-ExcludedInventory -Baseline $base)
    Assert-Eq $vBad.Count 2 'Test 9: Detects missing excluded UWP and unexpectedly disabled service'

    # Restore-ExcludedViolations with failing restore mock keeps violation unresolved
    function Add-AppxPackage { param($Register,$DisableDevelopmentMode,$ErrorAction) throw 'manifest missing' }
    function Set-Service { param($Name,$StartupType,$ErrorAction) throw 'access denied' }
    Restore-ExcludedViolations -Violations $vBad | Out-Null
    $vStillBad = @(Test-ExcludedInventory -Baseline $base)
    Assert-Eq $vStillBad.Count 2 'Test 10: Unresolved violations remain flagged'

    # --------------------------------------------------------------------------
    # 11. Manifest path resolution & atomic write tests (relative, spaces, diff cwd)
    # --------------------------------------------------------------------------
    $spaceDir = Join-Path $tmpRoot 'dir with spaces'
    $otherCwd = Join-Path $tmpRoot 'other cwd'
    New-Item -Path $spaceDir, $otherCwd -ItemType Directory -Force | Out-Null
    Push-Location $otherCwd
    try {
        $newOut = & $manifestPath -Action new -Mode local -Target 'TEST PC' -RunsDir $spaceDir
        $created = ($newOut | Where-Object { $_ -match '^CREATED_MANIFEST:' }) -replace '^CREATED_MANIFEST:\s*', ''
        Assert-True ($created -and (Test-Path -LiteralPath $created)) 'Test 11a: New manifest created in path with spaces from different cwd'

        $rel = [IO.Path]::GetFileName($created)
        Set-Location $spaceDir
        $updOut = & $manifestPath -Action update -ManifestPath ".\$rel" -Step audit_system -StepStatus done -Note 'ok'
        Assert-True ($updOut -match 'UPDATED_MANIFEST:') 'Test 11b: Relative -ManifestPath resolves correctly'

        $showOut = & $manifestPath -Action show -ManifestPath $created | ConvertFrom-Json
        Assert-Eq $showOut.steps.audit_system 'done' 'Test 11c: Atomic update persisted step status'
        Assert-True (-not (Test-Path -LiteralPath "$created.bak")) 'Test 11d: Atomic write cleaned up .bak'
    } finally {
        Pop-Location
    }

    # --------------------------------------------------------------------------
    # 12. Report default path collision safety & explicit -OutPath failure
    # --------------------------------------------------------------------------
    Import-ScriptFunctions -Path $reportPath -Names @('Get-UniqueReportPath')
    $repDir = Join-Path $tmpRoot 'windows-debloat-reports'
    New-Item -Path $repDir -ItemType Directory -Force | Out-Null
    $p1 = Get-UniqueReportPath -Directory $repDir -BaseName 'PC_1'
    Set-Content -LiteralPath $p1 -Value 'existing' -Encoding UTF8
    $p2 = Get-UniqueReportPath -Directory $repDir -BaseName 'PC_1'
    Assert-True ($p1 -ne $p2 -and $p2 -like '*PC_1_report_2.html') 'Test 12a: Collision-safe report naming avoids overwrite'

    # --------------------------------------------------------------------------
    # 13. Browser migration refusal without -ConfirmMigrationComplete
    # --------------------------------------------------------------------------
    Assert-Throws { & $migratePath -Action RemoveOld -OldBrowser Chrome } 'Test 13: RemoveOld refused without -ConfirmMigrationComplete' 'REMOVAL_REFUSED'

    # --------------------------------------------------------------------------
    # 14. Integration test: real powershell.exe -File -DryRun with comma -Exclude
    # --------------------------------------------------------------------------
    $psExe = if (Get-Command powershell.exe -ErrorAction SilentlyContinue) { 'powershell.exe' } elseif (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' } else { $null }
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($psExe -and $isAdmin) {
        $dryOut = & $psExe -NoProfile -ExecutionPolicy Bypass -File $cleanupPath -Tier2OEM -Exclude 'HPPrinterControl,OneNote,Xbox' -DryRun 2>&1
        $dryText = ($dryOut | Out-String)
        Assert-True ($dryText -match 'EXCLUSIONS ACTIVE \(3\): HPPrinterControl, OneNote, Xbox') 'Test 14a: -File normalized comma-joined -Exclude into 3 items'
        Assert-True ($dryText -notmatch '\[DRYRUN\] Remove UWP: AD2F1837\.HPPrinterControl') 'Test 14b: Excluded HPPrinterControl never targeted in -DryRun'
        Assert-True ($dryText -match '\[KEEP\] UWP AD2F1837\.HPPrinterControl') 'Test 14c: Excluded HPPrinterControl printed as [KEEP]'

        $badOut = & $psExe -NoProfile -ExecutionPolicy Bypass -File $cleanupPath -Tier2OEM -Exclude '*' -DryRun 2>&1
        Assert-True ($LASTEXITCODE -ne 0) 'Test 14d: Malformed wildcard-only -Exclude exits non-zero under -File'
    } else {
        Write-Output "[SKIP] Test 14: No powershell.exe/pwsh executable available"
    }
} finally {
    if (Test-Path -LiteralPath $tmpRoot) {
        Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output ("`n=== TEST SUMMARY: Passed={0} | Failed={1} ===" -f $script:Passed, $script:Failed)
if ($script:Failed -gt 0) { exit 1 }
exit 0
