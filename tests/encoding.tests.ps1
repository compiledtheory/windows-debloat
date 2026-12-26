# Ensures BOM-less .ps1 files contain only pure ASCII (prevents PS 5.1 mojibake on non-UTF-8 locales)
$repoRoot = Split-Path -Parent $ScriptsDir
$psFiles = @(Get-ChildItem -Path $ScriptsDir, (Join-Path $repoRoot 'tests') -Filter '*.ps1' -Recurse)
$offenders = New-Object System.Collections.Generic.List[string]

foreach ($f in $psFiles) {
    $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
    $hasUtf8Bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    if ($hasUtf8Bom) { continue }
    $hasNonAscii = $false
    foreach ($b in $bytes) {
        if ($b -gt 127) { $hasNonAscii = $true; break }
    }
    if ($hasNonAscii) {
        [void]$offenders.Add($f.Name)
    }
}

Assert-Eq $offenders.Count 0 ("Encoding: All BOM-less .ps1 files are pure ASCII (offenders: $($offenders -join ', '))")
