# HTML escaping, XSS safety, file:/// URI encoding, and null severity tests for generate-report.ps1
$reportScript = Join-Path $ScriptsDir 'generate-report.ps1'
$xssDir = Join-Path $TmpRoot 'xss report'
New-Item -Path $xssDir -ItemType Directory -Force | Out-Null

$xssPayload = '<script>alert(1)</script>"onclick="evil()'
$badTs = '2026<script>x</script>'

$ap = [PSCustomObject]@{
    hostname            = "HOST$xssPayload"
    os_version          = "Win10 $xssPayload"
    run_id              = 'xss1'
    timestamp           = $badTs
    health_score        = 70
    free_ram_mb         = 4096
    total_ram_gb        = 8.0
    c_free_gb           = 40.0
    c_free_pct          = 10.0
    findings            = @(
        [PSCustomObject]@{ category = 'Test'; severity = $null; title = "Title $xssPayload"; evidence = $xssPayload; recommendation = $xssPayload; temporal = 'current' }
    )
    coverage            = @([PSCustomObject]@{ check = 'Check1'; status = 'Warning'; detail = $xssPayload })
    score_deductions    = @([PSCustomObject]@{ category = 'Test'; reason = $xssPayload; severity = 'low'; temporal = 'current'; points = -5 })
    bottlenecks         = @($xssPayload)
    warnings            = @($xssPayload)
    failed_checks       = @()
    unavailable_metrics = @($xssPayload)
    steps               = [PSCustomObject]@{ audit_system = 'done' }
}
$hist = [PSCustomObject]@{
    hostname  = 'HOST'
    snapshots = @(
        [PSCustomObject]@{
            snapshot_id = 's1'; run_id = 'r1'; kind = 'audit-only'; timestamp = $badTs
            report_path = 'C:\My Reports\a#b%c"d.html'
            machine_id  = [PSCustomObject]@{ hostname = 'HOST'; bios_uuid = $null }
            metrics     = [PSCustomObject]@{ health_score = 70; free_ram_mb = 4096; commit_pct = 40; idle_cpu_avg_pct = 5; c_free_gb = 40; boot_time_s = 30; app_crashes = 0 }
        }
        [PSCustomObject]@{
            snapshot_id = 's2'; run_id = 'r2'; kind = 'audit-only'; timestamp = '2026-12-26T10:00:00+01:00'
            report_path = 'javascript:alert(2)'
            machine_id  = [PSCustomObject]@{ hostname = 'HOST'; bios_uuid = $null }
            metrics     = [PSCustomObject]@{ health_score = 72; free_ram_mb = 4200; commit_pct = 38; idle_cpu_avg_pct = 4; c_free_gb = 42; boot_time_s = 28; app_crashes = 0 }
        }
    )
}

$apPath   = Join-Path $xssDir 'ap.json'
$histPath = Join-Path $xssDir 'hist.json'
$outHtml  = Join-Path $xssDir 'report.html'
[IO.File]::WriteAllText($apPath,   ($ap   | ConvertTo-Json -Depth 7), (New-Object Text.UTF8Encoding($false)))
[IO.File]::WriteAllText($histPath, ($hist | ConvertTo-Json -Depth 7), (New-Object Text.UTF8Encoding($false)))

$null = & $reportScript -AuditOnly -AuditPayloadPath $apPath -HistoryPath $histPath -OutPath $outHtml
$html = [IO.File]::ReadAllText($outHtml, [Text.Encoding]::UTF8)

Assert-True ($html -notmatch '<script>alert\(1\)</script>') 'XSS: Raw script tag escaped across report'
Assert-True ($html -notmatch '<script>x</script>') 'XSS: Fallback timestamp escaped'
Assert-True ($html -match '&lt;script&gt;alert\(1\)&lt;/script&gt;') 'XSS: Escaped payload present as text'
Assert-True ($html -notmatch 'href="file:///C:/My Reports/a#b%c"d') 'URI: Report link safely escaped quotes/spaces/hash'
Assert-True ($html -notmatch 'href="javascript:') 'URI: Disallowed javascript: scheme blocked in history links'
Assert-True ($html -match 'id="tab-compare"') 'Null severity: Report rendered without throwing'
