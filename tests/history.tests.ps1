# History snapshot & Compare tab tests
$histScript   = Join-Path $ScriptsDir 'manage-history.ps1'
$reportScript = Join-Path $ScriptsDir 'generate-report.ps1'

$histDir = Join-Path $TmpRoot 'hist runs'
New-Item -Path $histDir -ItemType Directory -Force | Out-Null
$histFile = Join-Path $histDir 'history_TESTPC.json'

# Seed two fake health-metrics JSON files (before & after)
$hmBeforePath = Join-Path $histDir 'hm_before.json'
$hmAfterPath  = Join-Path $histDir 'hm_after.json'

$hmBefore = @{
    timestamp   = '2026-12-20T10:00:00+01:00'
    hostname    = 'TESTPC'
    memory      = @{ available_mb = 4200; total_mb = 8192; commit_pct = 62.5; pages_per_sec = 4; mem_comp_mb = 120 }
    idle_cpu    = @{ avg_cpu_pct = 18.4; peak_cpu_pct = 55 }
    reliability = @{ application_crashes = 10; unexpected_shutdowns = 2; hardware_errors_whea = 0 }
    battery     = @{ full_charge_mwh = 32000; wear_pct = 15 }
    boot        = @{ latest_boot_s = 68.2; main_path_s = 24.0; post_boot_s = 44.2 }
}
$hmAfter = @{
    timestamp   = '2026-12-25T10:00:00+01:00'
    hostname    = 'TESTPC'
    memory      = @{ available_mb = 5600; total_mb = 8192; commit_pct = 41.0; pages_per_sec = 0; mem_comp_mb = 10 }
    idle_cpu    = @{ avg_cpu_pct = 6.2; peak_cpu_pct = 21 }
    reliability = @{ application_crashes = 2; unexpected_shutdowns = 0; hardware_errors_whea = 0 }
    battery     = @{ full_charge_mwh = 31900; wear_pct = 15.2 }
    boot        = @{ latest_boot_s = 39.5; main_path_s = 16.5; post_boot_s = 23.0 }
}
[IO.File]::WriteAllText($hmBeforePath, ($hmBefore | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
[IO.File]::WriteAllText($hmAfterPath,  ($hmAfter  | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))

$null = & $histScript -Action add -Kind debloat-before -RunId 'run1' -Hostname 'TESTPC' -MachineUuid 'UUID-1' -HistoryPath $histFile -HealthMetricsPath $hmBeforePath -HealthScore 58 -CFreeGb 40.5 -CFreePct 10.2
# Duplicate (run1, debloat-before) should replace rather than double-count
$null = & $histScript -Action add -Kind debloat-before -RunId 'run1' -Hostname 'TESTPC' -MachineUuid 'UUID-1' -HistoryPath $histFile -HealthMetricsPath $hmBeforePath -HealthScore 60 -CFreeGb 41.0 -CFreePct 10.4
$null = & $histScript -Action add -Kind debloat-after  -RunId 'run1' -Hostname 'TESTPC' -MachineUuid 'UUID-1' -HistoryPath $histFile -HealthMetricsPath $hmAfterPath  -HealthScore 82 -CFreeGb 55.2 -CFreePct 14.0
# Different machine UUID should be excluded when filtering by UUID-1
$null = & $histScript -Action add -Kind audit-only     -RunId 'run2' -Hostname 'TESTPC' -MachineUuid 'UUID-2' -HistoryPath $histFile -HealthMetricsPath $hmAfterPath  -HealthScore 90 -CFreeGb 80.0 -CFreePct 30.0

$shown = (& $histScript -Action show -HistoryPath $histFile -MachineUuid 'UUID-1' | ConvertFrom-Json)
Assert-Eq @($shown).Count 2 'History: Deduped same (run_id,kind) and filtered by MachineUuid'
Assert-Eq $shown[0].metrics.health_score 60 'History: Duplicate replaced with updated score'
Assert-Eq $shown[1].metrics.boot_time_s 39.5 'History: Chronologically sorted after snapshot'
Assert-True (-not (Test-Path -LiteralPath "$histFile.bak")) 'History: Atomic write cleaned up .bak'

# Verify generate-report.ps1 renders the Compare tab & delta table
$apPath = Join-Path $histDir 'payload.json'
$ap = @{
    hostname = 'TESTPC'; os_version = 'Windows 10'; run_id = 'run1'; timestamp = '2026-12-25T10:00:00+01:00'
    health_score = 82; free_ram_mb = 5600; total_ram_gb = 8.0; c_free_gb = 55.2; c_free_pct = 14.0
    findings = @(); coverage = @(); score_deductions = @(); bottlenecks = @(); warnings = @(); failed_checks = @(); unavailable_metrics = @()
    steps = @{ audit_system = 'done' }; health_metrics = $hmAfter
}
[IO.File]::WriteAllText($apPath, ($ap | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))

$outHtml = Join-Path $histDir 'report.html'
$null = & $reportScript -AuditOnly -AuditPayloadPath $apPath -HistoryPath $histFile -OutPath $outHtml
$html = [IO.File]::ReadAllText($outHtml, [Text.Encoding]::UTF8)
Assert-True ($html -match 'id="tab-compare"') 'History Report: Compare tab rendered'
Assert-True ($html -match 'Latest vs\. Previous Run') 'History Report: Side-by-side comparison table rendered'
Assert-True ($html -match 'Run History') 'History Report: Longitudinal run history table rendered'
