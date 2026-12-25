# AST syntax & approved-verb checks for every script in scripts/
$approved = (Get-Verb).Verb

Get-ChildItem -Path $ScriptsDir -Filter '*.ps1' -File | ForEach-Object {
    $t = $null; $e = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$t, [ref]$e)
    Assert-True ($e.Count -eq 0) "AST syntax check: $($_.Name)" ($(if ($e.Count -gt 0) { $e[0].Message } else { '' }))

    $bad = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object {
        if ($_.Name -match '^([A-Za-z]+)-' -and $approved -notcontains $Matches[1]) { $_.Name }
    })
    Assert-True ($bad.Count -eq 0) "Approved verbs: $($_.Name)" ($(if ($bad.Count -gt 0) { "unapproved: $($bad -join ', ')" } else { '' }))
}
