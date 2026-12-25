# Unit tests for exclusion normalization, matching, and pre/post verification
$cleanupPath = Join-Path $ScriptsDir 'cleanup-bloat.ps1'

Import-ScriptFunctions -Path $cleanupPath -Names @(
    'Resolve-ExclusionList','Test-TokenMatchesExclusion','Test-IsExcluded',
    'Get-ExcludedInventory','Test-ExcludedInventory','Restore-ExcludedViolations'
)

# Normalization tests
$r1 = Resolve-ExclusionList -RawValues @('HPPrinterControl','OneNote','Xbox')
Assert-Eq ($r1 -join '|') 'HPPrinterControl|OneNote|Xbox' 'Exclusions: Native array input'

$r2 = Resolve-ExclusionList -RawValues @('HPPrinterControl,OneNote,Xbox')
Assert-Eq ($r2 -join '|') 'HPPrinterControl|OneNote|Xbox' 'Exclusions: Comma-separated string input'

$r3 = Resolve-ExclusionList -RawValues @('HPPrinterControl, OneNote', '"Xbox"', "'Edge'")
Assert-Eq ($r3 -join '|') 'HPPrinterControl|OneNote|Xbox|Edge' 'Exclusions: Mixed array with comma-separated elements'

$r4 = Resolve-ExclusionList -RawValues @('  "HPPrinterControl"  ', " 'OneNote' ")
Assert-Eq ($r4 -join '|') 'HPPrinterControl|OneNote' 'Exclusions: Whitespace and surrounding quotes stripped'

$r5 = Resolve-ExclusionList -RawValues @('', '  ', 'OneNote,,onenote,HPPrinterControl,')
Assert-Eq ($r5 -join '|') 'OneNote|HPPrinterControl' 'Exclusions: Empty entries removed & case-insensitive dedup'

$exFile = Join-Path $TmpRoot 'keep with spaces.txt'
@('# comment', 'HPPrinterControl', '"OneNote, Xbox"', '') | Set-Content -LiteralPath $exFile -Encoding UTF8
$rFile = Resolve-ExclusionList -FilePath $exFile
Assert-Eq ($rFile -join '|') 'HPPrinterControl|OneNote|Xbox' 'Exclusions: ExcludeFile supports comments, spaces, commas'

Assert-Throws { Resolve-ExclusionList -RawValues @('"Unbalanced') } 'Exclusions: Reject unbalanced quote' 'INVALID_EXCLUDE_INPUT'
Assert-Throws { Resolve-ExclusionList -RawValues @('*') } 'Exclusions: Reject wildcard-only token' 'INVALID_EXCLUDE_INPUT'
Assert-Throws { Resolve-ExclusionList -FilePath (Join-Path $TmpRoot 'missing.txt') } 'Exclusions: Reject missing ExcludeFile' 'INVALID_EXCLUDE_INPUT'

# Matching across UWP, Service, App & non-substring safety
Assert-True (Test-TokenMatchesExclusion 'AD2F1837.HPPrinterControl' 'HPPrinterControl' 'UWP') 'Matching: UWP dot-segment match'
Assert-True (Test-TokenMatchesExclusion 'AD2F1837.HPPrinterControl_v10z8vjag6ke6' 'AD2F1837.HPPrinterControl' 'UWP') 'Matching: UWP PackageFamilyName base match'
Assert-True (Test-TokenMatchesExclusion 'SysMain' 'sysmain' 'Service') 'Matching: Service exact case-insensitive match'
Assert-True (Test-TokenMatchesExclusion 'Google Chrome' 'Google Chrome' 'App') 'Matching: App exact DisplayName match'

Assert-True (-not (Test-TokenMatchesExclusion 'Microsoft.Office.OneNote' 'One' 'UWP')) 'Matching: UWP rejects partial prefix substring'
Assert-True (-not (Test-TokenMatchesExclusion 'Microsoft.Office.OneNote' 'Note' 'UWP')) 'Matching: UWP rejects partial suffix substring'
Assert-True (-not (Test-TokenMatchesExclusion 'Microsoft.OneNoteSync' 'OneNote' 'UWP')) 'Matching: UWP rejects adjacent segment prefix (OneNote vs OneNoteSync)'
Assert-True (-not (Test-TokenMatchesExclusion 'Contoso.HPPrinterControl2' 'HPPrinterControl' 'UWP')) 'Matching: UWP rejects numeric-suffixed segment'
Assert-True (-not (Test-TokenMatchesExclusion 'Microsoft.XboxApp' 'Xbox' 'UWP')) 'Matching: UWP rejects substring inside segment'
Assert-True (-not (Test-TokenMatchesExclusion 'Microsoft.Office.OneNote_8wekyb3d8bbwe' '8wekyb3d8bbwe' 'UWP')) 'Matching: UWP does not match stripped publisher hash alone'
Assert-True (-not (Test-TokenMatchesExclusion 'SysMainHelper' 'SysMain' 'Service')) 'Matching: Service rejects substring match'
Assert-True (-not (Test-TokenMatchesExclusion 'Google Chrome Beta' 'Google Chrome' 'App')) 'Matching: App rejects substring match'

# Pre/post exclusion verification with mocked cmdlets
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
Assert-Eq $base.UWP.Count 1 'Verify: Baseline captures existing excluded UWP only'
Assert-Eq $base.Services.Count 1 'Verify: Baseline captures existing excluded service'
Assert-Eq $base.Apps.Count 0 'Verify: Absent excluded item is not treated as violation'

$script:MockAppx = @($script:MockAppx | Where-Object { $_.Name -ne 'Microsoft.BingNews' })
$vOk = @(Test-ExcludedInventory -Baseline $base)
Assert-Eq $vOk.Count 0 'Verify: Untouched excluded items pass verification'

$script:MockAppx = @()
$script:MockSvcs = @([PSCustomObject]@{ Name='WSearch'; DisplayName='Windows Search'; StartType='Disabled'; Status='Stopped' })
$vBad = @(Test-ExcludedInventory -Baseline $base)
Assert-Eq $vBad.Count 2 'Verify: Detects missing excluded UWP and unexpectedly disabled service'

function Add-AppxPackage { param($Register,$DisableDevelopmentMode,$ErrorAction) throw 'manifest missing' }
function Set-Service { param($Name,$StartupType,$ErrorAction) throw 'access denied' }
Restore-ExcludedViolations -Violations $vBad | Out-Null
$vStillBad = @(Test-ExcludedInventory -Baseline $base)
Assert-Eq $vStillBad.Count 2 'Verify: Unresolved violations remain flagged'
