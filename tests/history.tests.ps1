# History snapshot & Compare tab tests
$histScript   = Join-Path $ScriptsDir 'manage-history.ps1'
$reportScript = Join-Path $ScriptsDir 'generate-report.ps1'

$histDir = Join-Path $TmpRoot 'hist runs'
New-Item -Path $histDir -ItemType Directory -Force | Out-Null
$histFile = Join-Path $histDir 'history_TESTPC.json'

# Seed three snapshots: debloat-before -> debloat-after -> later audit-only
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
    timestamp   = '2026-12-21T10:00:00+01:00'
    hostname    = 'TESTPC'
    memory      = @{ available_mb = 5600; total_mb = 8192; commit_pct = 41.0; pages_per_sec = 0; mem_comp_mb = 10 }
    idle_cpu    = @{ avg_cpu_pct = 6.2; peak_cpu_pct = 21 }
    reliability = @{ application_crashes = 2; unexpected_shutdowns = 0; hardware_errors_whea = 0 }
    battery     = @{ full_charge_mwh = 31900; wear_pct = 15.2 }
    boot        = @{ latest_boot_s = 39.5; main_path_s = 16.5; post_boot_s = 23.0 }
}
$hmAudit = @{
    timestamp   = '2026-12-25T10:00:00+01:00'
    hostname    = 'TESTPC'
    memory      = @{ available_mb = 5300; total_mb = 8192; commit_pct = 44.0; pages_per_sec = 0; mem_comp_mb = 15 }
    idle_cpu    = @{ avg_cpu_pct = 8.0; peak_cpu_pct = 28 }
    reliability = @{ application_crashes = 4; unexpected_shutdowns = 0; hardware_errors_whea = 2 }
    battery     = @{ full_charge_mwh = 31800; wear_pct = 15.5 }
    boot        = @{ latest_boot_s = 42.0; main_path_s = 17.0; post_boot_s = 25.0 }
}

$apBeforePath = Join-Path $histDir 'ap_before.json'
$apAfterPath  = Join-Path $histDir 'ap_after.json'
$apAuditPath  = Join-Path $histDir 'ap_audit.json'

$apBefore = @{
    hostname = 'TESTPC'; os_version = 'Windows 10'; run_id = 'run1'; timestamp = '2026-12-20T10:00:00+01:00'
    health_score = 58; free_ram_mb = 4200; total_ram_gb = 8.0; c_free_gb = 40.5; c_free_pct = 10.2
    findings = @(@{ category = 'Storage'; title = 'Low C: free space'; severity = 'high' })
    state = @{ startup_items = @('HKCU:OneDrive', 'HKCU:CCleaner'); auto_services = @('DiagTrack', 'SysMain'); error_devices = @() }
    coverage = @(); score_deductions = @(); bottlenecks = @(); warnings = @(); failed_checks = @(); unavailable_metrics = @()
    steps = @{ audit_system = 'done' }; health_metrics = $hmBefore
}
$apAfter = @{
    hostname = 'TESTPC'; os_version = 'Windows 10'; run_id = 'run1'; timestamp = '2026-12-21T10:00:00+01:00'
    health_score = 82; free_ram_mb = 5600; total_ram_gb = 8.0; c_free_gb = 55.2; c_free_pct = 14.0
    findings = @(@{ category = 'Storage'; title = 'Low C: free space'; severity = 'medium' })
    state = @{ startup_items = @('HKCU:OneDrive'); auto_services = @('SysMain'); error_devices = @() }
    coverage = @(); score_deductions = @(); bottlenecks = @(); warnings = @(); failed_checks = @(); unavailable_metrics = @()
    steps = @{ audit_system = 'done' }; health_metrics = $hmAfter
}
$apAudit = @{
    hostname = 'TESTPC'; os_version = 'Windows 10'; run_id = 'run2'; timestamp = '2026-12-25T10:00:00+01:00'
    health_score = 78; free_ram_mb = 5300; total_ram_gb = 8.0; c_free_gb = 52.0; c_free_pct = 13.1
    findings = @(@{ category = 'Storage'; title = 'Low C: free space'; severity = 'medium' })
    state = @{ startup_items = @('HKCU:OneDrive', 'HKCU:NewUpdater'); auto_services = @('SysMain', 'NewSvc'); error_devices = @('USB Controller (Code 32)') }
    coverage = @(); score_deductions = @(); bottlenecks = @(); warnings = @(); failed_checks = @(); unavailable_metrics = @()
    steps = @{ audit_system = 'done' }; health_metrics = $hmAudit
}
[IO.File]::WriteAllText($apBeforePath, ($apBefore | ConvertTo-Json -Depth 7), (New-Object Text.UTF8Encoding($false)))
[IO.File]::WriteAllText($apAfterPath,  ($apAfter  | ConvertTo-Json -Depth 7), (New-Object Text.UTF8Encoding($false)))
[IO.File]::WriteAllText($apAuditPath,  ($apAudit  | ConvertTo-Json -Depth 7), (New-Object Text.UTF8Encoding($false)))

$null = & $histScript -Action add -Kind debloat-before -RunId 'run1' -Hostname 'TESTPC' -MachineUuid 'UUID-1' -HistoryPath $histFile -AuditPayloadPath $apBeforePath -ReportPath 'C:\reports\before.html'
# Duplicate (run1, debloat-before) should replace rather than double-count
$null = & $histScript -Action add -Kind debloat-before -RunId 'run1' -Hostname 'TESTPC' -MachineUuid 'UUID-1' -HistoryPath $histFile -AuditPayloadPath $apBeforePath -HealthScore 60 -ReportPath 'C:\reports\before.html'
$null = & $histScript -Action add -Kind debloat-after  -RunId 'run1' -Hostname 'TESTPC' -MachineUuid 'UUID-1' -HistoryPath $histFile -AuditPayloadPath $apAfterPath  -ReportPath 'C:\reports\after.html'
$null = & $histScript -Action add -Kind audit-only     -RunId 'run2' -Hostname 'TESTPC' -MachineUuid 'UUID-1' -HistoryPath $histFile -AuditPayloadPath $apAuditPath  -ReportPath 'C:\reports\audit.html'
# Different machine UUID should be excluded when filtering by UUID-1
$null = & $histScript -Action add -Kind audit-only     -RunId 'run3' -Hostname 'TESTPC' -MachineUuid 'UUID-2' -HistoryPath $histFile -AuditPayloadPath $apAuditPath  -HealthScore 90

$shown = (& $histScript -Action show -HistoryPath $histFile -MachineUuid 'UUID-1' | ConvertFrom-Json)
Assert-Eq @($shown).Count 3 'History: Deduped same (run_id,kind) and filtered by MachineUuid'
Assert-Eq $shown[0].metrics.health_score 60 'History: Duplicate replaced with updated score'
Assert-Eq $shown[1].metrics.boot_time_s 39.5 'History: Chronologically sorted after snapshot'
Assert-True (-not (Test-Path -LiteralPath "$histFile.bak")) 'History: Atomic write cleaned up .bak'

$outHtml = Join-Path $histDir 'report.html'
$null = & $reportScript -AuditOnly -AuditPayloadPath $apAuditPath -HistoryPath $histFile -MachineUuid 'UUID-1' -OutPath $outHtml
$html = [IO.File]::ReadAllText($outHtml, [Text.Encoding]::UTF8)
Assert-True ($html -match 'id="tab-compare"') 'History Report: Compare tab rendered'
Assert-True ($html -match 'Latest vs\. Previous Run') 'History Report: Side-by-side comparison table rendered'
Assert-True ($html -match 'Last Debloat Impact') 'History Report: Last Debloat Impact section rendered'
Assert-True ($html -match 'HKCU:NewUpdater') 'History Report: Startup item addition detected'
Assert-True ($html -match 'NewSvc') 'History Report: Service addition detected'
Assert-True ($html -match 'USB Controller \(Code 32\)') 'History Report: New hardware PnP error detected'
Assert-True ($html -match 'New WHEA hardware errors detected') 'History Report: WHEA error increase flagged'
Assert-True ($html -match 'Recurring Problems') 'History Report: Recurring problems section rendered'
Assert-True ($html -match '3 / 3') 'History Report: Recurring problem count accurate'
Assert-True ($html -match 'file:///C:/reports/audit\.html') 'History Report: Retained report link rendered'
