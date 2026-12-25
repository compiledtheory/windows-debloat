# Shared test helpers for windows-debloat test modules (non-destructive).
$script:Passed = 0
$script:Failed = 0
$script:Skipped = 0

function Assert-True([bool]$Cond, [string]$Name, [string]$Detail = '') {
    if ($Cond) {
        $script:Passed++
        Write-Output "[PASS] $Name"
    } else {
        $script:Failed++
        Write-Output "[FAIL] $Name $(if ($Detail) { "- $Detail" })"
    }
}

function Assert-Eq($Actual, $Expected, [string]$Name) {
    Assert-True ($Actual -eq $Expected) $Name "expected='$Expected' actual='$Actual'"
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

function Write-TestSkip([string]$Name, [string]$Reason) {
    $script:Skipped++
    Write-Output "[SKIP] $Name ($Reason)"
}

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
