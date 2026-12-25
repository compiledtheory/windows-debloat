# Manifest path resolution & atomic write tests (relative, spaces, different cwd)
$manifestPath = Join-Path $ScriptsDir 'manage-manifest.ps1'

$spaceDir = Join-Path $TmpRoot 'dir with spaces'
$otherCwd = Join-Path $TmpRoot 'other cwd'
New-Item -Path $spaceDir, $otherCwd -ItemType Directory -Force | Out-Null

Push-Location $otherCwd
try {
    $newOut = & $manifestPath -Action new -Mode local -Target 'TEST PC' -RunsDir $spaceDir
    $created = ($newOut | Where-Object { $_ -match '^CREATED_MANIFEST:' }) -replace '^CREATED_MANIFEST:\s*', ''
    Assert-True ($created -and (Test-Path -LiteralPath $created)) 'Manifest: Created in path with spaces from different cwd'

    $rel = [IO.Path]::GetFileName($created)
    Set-Location $spaceDir
    $updOut = & $manifestPath -Action update -ManifestPath ".\$rel" -Step audit_system -StepStatus done -Note 'ok'
    Assert-True ($updOut -match 'UPDATED_MANIFEST:') 'Manifest: Relative -ManifestPath resolves correctly'

    $showOut = & $manifestPath -Action show -ManifestPath $created | ConvertFrom-Json
    Assert-Eq $showOut.steps.audit_system 'done' 'Manifest: Atomic update persisted step status'
    Assert-True (-not (Test-Path -LiteralPath "$created.bak")) 'Manifest: Atomic write cleaned up .bak'
} finally {
    Pop-Location
}
