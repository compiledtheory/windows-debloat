#Requires -Version 5.1
<#
.SYNOPSIS
    Generates a minimalist, standalone HTML summary report with collapsible detail rows.
.DESCRIPTION
    Reads a run manifest JSON created by manage-manifest.ps1 and renders a clean,
    printable light/dark HTML report with KPI cards, collapsible Before/After metric rows
    (pure HTML <details>/<summary>, zero JS), cleaned vs. preserved highlights, notes,
    and compact step pills.
.EXAMPLE
    .\generate-report.ps1 -ManifestPath .\runs\MY-LAPTOP_20261225_113000.json
#>
[CmdletBinding()]
param(
    [string]$ManifestPath,

    [string]$HealthMetricsPath,

    [string]$AuditPayloadPath,

    [switch]$AuditOnly,

    [string]$OutPath
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

function Resolve-FsPath([string]$Path) {
    if (-not $Path) { return $Path }
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

if (-not $ManifestPath -and -not $HealthMetricsPath -and -not $AuditPayloadPath) {
    throw "Specify -ManifestPath, -HealthMetricsPath (with -AuditOnly), -AuditPayloadPath (with -AuditOnly), or a combination."
}

$m = $null
if ($ManifestPath) {
    $ManifestPath = Resolve-FsPath $ManifestPath
    if (-not (Test-Path -LiteralPath $ManifestPath)) {
        throw "Manifest not found: $ManifestPath"
    }
    $m = [IO.File]::ReadAllText($ManifestPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
}

$ap = $null
if ($AuditPayloadPath) {
    $AuditPayloadPath = Resolve-FsPath $AuditPayloadPath
    if (-not (Test-Path -LiteralPath $AuditPayloadPath)) {
        throw "Audit payload JSON not found: $AuditPayloadPath"
    }
    $ap = [IO.File]::ReadAllText($AuditPayloadPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
}

$hm = $null
if ($HealthMetricsPath) {
    $HealthMetricsPath = Resolve-FsPath $HealthMetricsPath
    if (-not (Test-Path -LiteralPath $HealthMetricsPath)) {
        throw "Health metrics JSON not found: $HealthMetricsPath"
    }
    $hm = [IO.File]::ReadAllText($HealthMetricsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
} elseif ($ap -and $ap.health_metrics) {
    $hm = $ap.health_metrics
}

$isAuditOnly = $AuditOnly.IsPresent -or ($null -ne $ap) -or ($null -eq $m)

function Get-UniqueReportPath([string]$Directory, [string]$BaseName) {
    $candidate = Join-Path $Directory "${BaseName}_report.html"
    if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }
    $idx = 2
    while ($true) {
        $next = Join-Path $Directory "${BaseName}_report_${idx}.html"
        if (-not (Test-Path -LiteralPath $next)) { return $next }
        $idx++
    }
}

if (-not $OutPath) {
    $docsDir = [Environment]::GetFolderPath('MyDocuments')
    if (-not $docsDir) {
        if ($env:USERPROFILE) { $docsDir = Join-Path $env:USERPROFILE 'Documents' }
        elseif ($env:HOME)   { $docsDir = Join-Path $env:HOME 'Documents' }
        else { throw "Unable to determine Documents directory for default report output; specify -OutPath." }
    }
    $reportsDir = Join-Path $docsDir 'windows-debloat-reports'
    try {
        if (-not (Test-Path -LiteralPath $reportsDir)) {
            New-Item -Path $reportsDir -ItemType Directory -Force | Out-Null
        }
    } catch {
        throw "Failed to create report directory '$reportsDir': $($_.Exception.Message)"
    }
    $baseSrc = if ($ManifestPath) { $ManifestPath } elseif ($AuditPayloadPath -and $ap.hostname) { "$($ap.hostname)_$($ap.run_id)" } elseif ($AuditPayloadPath) { $AuditPayloadPath } else { $HealthMetricsPath }
    $baseName = [IO.Path]::GetFileNameWithoutExtension($baseSrc)
    $OutPath = Get-UniqueReportPath -Directory $reportsDir -BaseName $baseName
} else {
    $OutPath = Resolve-FsPath $OutPath
    $outParent = Split-Path -Parent $OutPath
    if ($outParent -and -not (Test-Path -LiteralPath $outParent)) {
        try {
            New-Item -Path $outParent -ItemType Directory -Force | Out-Null
        } catch {
            throw "Failed to create report output directory '$outParent': $($_.Exception.Message)"
        }
    }
}

function Esc($s) {
    if ($null -eq $s) { return '' }
    return [System.Net.WebUtility]::HtmlEncode([string]$s)
}

function Format-Delta($before, $after, $unit) {
    if ($null -eq $before -or $null -eq $after) { return '&mdash;' }
    $d = [math]::Round(([double]$after - [double]$before), 1)
    $sign = if ($d -gt 0) { '+' } else { '' }
    return "${sign}${d} $unit"
}

$hostName = if ($m -and $m.machine_id -and $m.machine_id.hostname) { $m.machine_id.hostname } elseif ($m -and $m.hostname) { $m.hostname } elseif ($m -and $m.target) { $m.target } elseif ($ap -and $ap.hostname) { $ap.hostname } elseif ($hm -and $hm.hostname) { $hm.hostname } else { $env:COMPUTERNAME }

$hsBefore   = if ($m) { $m.metrics.before.health_score } else { $null }
$hsAfter    = if ($m) { $m.metrics.after.health_score } else { $null }
$ramBefore  = if ($m) { $m.metrics.before.free_ram_mb } else { $null }
$ramAfter   = if ($m) { $m.metrics.after.free_ram_mb } else { $null }
$cBefore    = if ($m) { $m.metrics.before.c_free_gb } else { $null }
$cAfter     = if ($m) { $m.metrics.after.c_free_gb } else { $null }
$bootBefore = if ($m) { $m.metrics.before.boot_time_s } else { $null }
$bootAfter  = if ($m) { $m.metrics.after.boot_time_s } else { $null }

$doneCount  = if ($m) { @($m.steps.PSObject.Properties | Where-Object { $_.Value -eq 'done' }).Count } else { 0 }
$totalSteps = if ($m) { @($m.steps.PSObject.Properties).Count } else { 0 }

function New-CollapsibleRow($Metric, $BeforeText, $AfterText, $DeltaText, $DetailText) {
    return @"
    <details class="row">
      <summary>
        <div class="metric"><span class="chev">&#9656;</span>$(Esc $Metric)</div>
        <div class="num muted">$BeforeText</div>
        <div class="num">$AfterText</div>
        <div class="num ok">$DeltaText</div>
      </summary>
      <div class="detail">$(Esc $DetailText)</div>
    </details>
"@
}

$rowsSb = New-Object Text.StringBuilder
if ($m) {
if ($m.PSObject.Properties['summary_rows'] -and @($m.summary_rows).Count -gt 0) {
    foreach ($r in $m.summary_rows) {
        [void]$rowsSb.AppendLine((New-CollapsibleRow $r.metric (Esc $r.before) (Esc $r.after) (Esc $r.delta) $r.detail))
    }
} else {
    $hsB  = if ($null -ne $hsBefore)  { "$hsBefore / 100" } else { '&mdash;' }
    $hsA  = if ($null -ne $hsAfter)   { "$hsAfter / 100" }  else { '&mdash;' }
    $ramB = if ($null -ne $ramBefore) { "$ramBefore MB" }   else { '&mdash;' }
    $ramA = if ($null -ne $ramAfter)  { "$ramAfter MB" }    else { '&mdash;' }
    $cB   = if ($null -ne $cBefore)   { "$cBefore GB" }     else { '&mdash;' }
    $cA   = if ($null -ne $cAfter)    { "$cAfter GB" }      else { '&mdash;' }

    $switchesTxt = if (@($m.plan.switches).Count -gt 0) { ($m.plan.switches -join ', ') } else { 'None recorded' }
    [void]$rowsSb.AppendLine((New-CollapsibleRow 'Health Score' $hsB $hsA (Format-Delta $hsBefore $hsAfter 'pts') "Composite system health score before vs. after approved maintenance. Switches: $switchesTxt."))
    [void]$rowsSb.AppendLine((New-CollapsibleRow 'Free RAM' $ramB $ramA (Format-Delta $ramBefore $ramAfter 'MB') "Available physical memory reported by Win32_OperatingSystem. Post-reboot idle free RAM may be higher once disabled startup apps no longer launch."))
    [void]$rowsSb.AppendLine((New-CollapsibleRow 'Free C: Space' $cB $cA (Format-Delta $cBefore $cAfter 'GB') "Free space on C: after approved cache/temp cleanup and optional disk-space reclamation."))
    if ($null -ne $bootBefore -or $null -ne $bootAfter) {
        $bootB = if ($null -ne $bootBefore) { "$bootBefore s" } else { '&mdash;' }
        $bootA = if ($null -ne $bootAfter)  { "$bootAfter s" }  else { '&mdash;' }
        [void]$rowsSb.AppendLine((New-CollapsibleRow 'Boot Time' $bootB $bootA (Format-Delta $bootBefore $bootAfter 's') "Total boot time from Windows Diagnostics-Performance Event ID 100 (lower is faster; post-reboot measurement recommended)."))
    }
}
}

$stepPills = New-Object Text.StringBuilder
if ($m) {
foreach ($prop in $m.steps.PSObject.Properties) {
    $dotClass = switch ([string]$prop.Value) {
        'done'        { 'dot' }
        'skipped'     { 'dot dot-skip' }
        'failed'      { 'dot dot-fail' }
        'interrupted' { 'dot dot-warn' }
        'in_progress' { 'dot dot-warn' }
        default       { 'dot dot-pend' }
    }
    [void]$stepPills.AppendLine("    <div class=`"step`" title=`"$(Esc $prop.Value)`"><span class=`"$dotClass`"></span>$(Esc $prop.Name)</div>")
}
}

$targetsHtml = if ($m -and @($m.plan.targets).Count -gt 0) {
    (@($m.plan.targets) | ForEach-Object { "<li>$(Esc $_)</li>" }) -join "`n"
} else { '<li class="muted">None</li>' }

$keepHtml = if ($m -and @($m.plan.keep).Count -gt 0) {
    (@($m.plan.keep) | ForEach-Object { "<li>$(Esc $_)</li>" }) -join "`n"
} else { '<li class="muted">None</li>' }

$notesSection = ''
if ($m -and @($m.notes).Count -gt 0) {
    $notesItems = (@($m.notes) | ForEach-Object { "<li>$(Esc $_)</li>" }) -join "`n"
    $notesSection = @"
  <h2>Notes</h2>
  <div class="card"><ul>$notesItems</ul></div>
"@
}

$healthMetricsSection = ''
if ($hm) {
    $mem = $hm.memory
    $cpu = $hm.idle_cpu
    $rel = $hm.reliability
    $bat = $hm.battery

    $pfText = if ($mem.pagefiles -and @($mem.pagefiles).Count -gt 0) {
        (@($mem.pagefiles) | ForEach-Object { "$($_.name): $($_.current_mb) / $($_.allocated_mb) MB (peak $($_.peak_mb) MB)" }) -join '; '
    } else { 'None reported' }

    $topMemHtml = if ($mem.top_processes -and @($mem.top_processes).Count -gt 0) {
        (@($mem.top_processes) | Select-Object -First 8 | ForEach-Object {
            "<li><code>$(Esc $_.name)</code> (PID $(Esc $_.id)) &mdash; $(Esc $_.ram_mb) MB WS / $(Esc $_.private_mb) MB Private</li>"
        }) -join "`n"
    } else { '<li class="muted">No data</li>' }

    $topCpuHtml = if ($cpu.top_consumers -and @($cpu.top_consumers).Count -gt 0) {
        (@($cpu.top_consumers) | Select-Object -First 8 | ForEach-Object {
            "<li><code>$(Esc $_.name)</code> (PID $(Esc $_.id)) &mdash; $(Esc $_.cpu_s)s ($(Esc $_.avg_pct)%)</li>"
        }) -join "`n"
    } else { '<li class="muted">No processes &gt; 0.05s CPU during window</li>' }

    $batHtml = if ($bat -and $bat.present) {
        $designTxt = if ($null -ne $bat.design_capacity_mwh) { "$($bat.design_capacity_mwh) mWh" } else { 'N/A' }
        $fullTxt   = if ($null -ne $bat.full_charge_mwh)     { "$($bat.full_charge_mwh) mWh" }     else { 'N/A' }
        $wearTxt   = if ($null -ne $bat.wear_pct)            { "$($bat.wear_pct)%" }                else { 'N/A' }
        $cycTxt    = if ($null -ne $bat.cycle_count)         { "$($bat.cycle_count)" }              else { 'N/A' }
        "<ul><li><strong>Status:</strong> $(Esc $bat.status) &bull; Charge: $(Esc $bat.charge_pct)% &bull; On AC: $(Esc $bat.on_ac_power)</li><li><strong>Design / Full Capacity:</strong> $(Esc $designTxt) / $(Esc $fullTxt)</li><li><strong>Wear:</strong> $(Esc $wearTxt) &bull; <strong>Cycles:</strong> $(Esc $cycTxt)</li></ul>"
    } else { '<p class="muted" style="margin:0;font-size:0.9rem;">No battery detected (desktop or not reported).</p>' }

    $healthMetricsSection = @"
  <h2>Deep Health Metrics <span>Read-only snapshot &bull; $(Esc $hm.timestamp)</span></h2>
  <div class="cols">
    <div class="card">
      <h3>Memory Pressure</h3>
      <ul>
        <li><strong>Available:</strong> $(Esc $mem.available_mb) / $(Esc $mem.total_ram_mb) MB</li>
        <li><strong>Committed:</strong> $(Esc $mem.committed_mb) / $(Esc $mem.commit_limit_mb) MB ($(Esc $mem.commit_pct)%)</li>
        <li><strong>Pages/sec:</strong> $(Esc $mem.pages_per_sec) &bull; <strong>Compression:</strong> $(Esc $mem.memory_compression_mb) MB</li>
        <li><strong>Pagefile:</strong> $(Esc $pfText)</li>
      </ul>
      <details class="row" style="margin-top:8px;border:1px solid var(--border);border-radius:8px;">
        <summary style="display:flex;padding:7px 10px;font-size:0.82rem;"><span class="chev">&#9656;</span> Top Memory Processes</summary>
        <div class="detail" style="padding-left:20px;"><ul>$topMemHtml</ul></div>
      </details>
    </div>
    <div class="card">
      <h3>Idle CPU Utilization</h3>
      <ul>
        <li><strong>Window:</strong> $(Esc $cpu.window_seconds)s ($(Esc $cpu.sample_count) samples)</li>
        <li><strong>Average CPU:</strong> $(Esc $cpu.avg_cpu_pct)%</li>
        <li><strong>Peak CPU:</strong> $(Esc $cpu.peak_cpu_pct)%</li>
      </ul>
      <details class="row" style="margin-top:8px;border:1px solid var(--border);border-radius:8px;">
        <summary style="display:flex;padding:7px 10px;font-size:0.82rem;"><span class="chev">&#9656;</span> Top Background Consumers</summary>
        <div class="detail" style="padding-left:20px;"><ul>$topCpuHtml</ul></div>
      </details>
    </div>
    <div class="card">
      <h3>Reliability (Last $(Esc $rel.days_back) Days)</h3>
      <ul>
        <li><strong>Application crashes:</strong> $(Esc $rel.application_crashes) &bull; <strong>Hangs:</strong> $(Esc $rel.application_hangs)</li>
        <li><strong>Windows crashes:</strong> $(Esc $rel.windows_crashes) &bull; <strong>Unexpected shutdowns:</strong> $(Esc $rel.unexpected_shutdowns)</li>
        <li><strong>WHEA hardware errors:</strong> $(Esc $rel.hardware_errors_whea) &bull; <strong>Critical System:</strong> $(Esc $rel.critical_sys_events)</li>
      </ul>
      <div class="muted" style="margin-top:8px;font-size:0.78rem;">Historical baseline context only &mdash; do not attribute to cleanup.</div>
    </div>
    <div class="card">
      <h3>Battery Health</h3>
      $batHtml
    </div>
  </div>
"@
}

$titleLabel = if ($isAuditOnly) { "Read-Only Audit Report &mdash; $(Esc $hostName)" } else { "Debloat Report &mdash; $(Esc $hostName)" }
$badgeText  = if ($isAuditOnly) { 'audit-only (no changes)' } else { [string]$m.status }
$badgeClass = if ($isAuditOnly) { 'pill-ok' } elseif ($m.status -eq 'completed') { 'pill-ok' } else { 'pill-warn' }
$subLine    = if ($ap) { "Mode: <code>audit-only</code> &bull; OS: <code>$(Esc $ap.os_version)</code> &bull; Run <code>$(Esc $ap.run_id)</code> &bull; $(Esc $ap.timestamp)" } elseif ($m) { "Mode: <code>$(Esc $m.mode)</code> &bull; Target: <code>$(Esc $m.target)</code> &bull; Run <code>$(Esc $m.run_id)</code>" } else { "Mode: <code>audit-only</code> &bull; No system modifications performed" }

$auditOnlyBanner = if ($isAuditOnly) {
    '<div class="card" style="margin-bottom:18px;border-color:var(--ok);background:rgba(34,197,94,0.08);"><strong>Read-Only Audit:</strong> No remediation, backups, restore points, uninstalls, service/registry edits, cache deletions, driver installs, or filesystem repairs were performed.</div>'
} else { '' }

$auditFindingsSection = ''
if ($ap) {
    $groups = @($ap.findings) | Group-Object -Property category
    $grpSb = New-Object Text.StringBuilder
    if ($groups.Count -eq 0) {
        [void]$grpSb.AppendLine('<div class="card"><p class="muted" style="margin:0;">No issues flagged.</p></div>')
    } else {
        foreach ($g in $groups) {
            [void]$grpSb.AppendLine("<div class=`"card`" style=`"margin-bottom:10px;`"><h3>$(Esc $g.Name)</h3><ul>")
            foreach ($fi in $g.Group) {
                $sevCol = switch ($fi.severity) { 'high' { 'var(--fail)' } 'medium' { 'var(--warn)' } default { 'var(--accent)' } }
                [void]$grpSb.AppendLine("<li><strong style=`"color:$sevCol;`">[$(Esc $fi.severity.ToUpper())]</strong> <strong>$(Esc $fi.title)</strong><br><span class=`"muted`" style=`"font-size:0.84em;`">Evidence: $(Esc $fi.evidence)<br>Recommendation (not executed): $(Esc $fi.recommendation)</span></li>")
            }
            [void]$grpSb.AppendLine('</ul></div>')
        }
    }

    $bnHtml = if (@($ap.bottlenecks).Count -gt 0) { (@($ap.bottlenecks) | ForEach-Object { "<li>$(Esc $_)</li>" }) -join "`n" } else { '<li class="muted">None detected</li>' }
    $warnHtml = if (@($ap.warnings).Count -gt 0) { (@($ap.warnings) | ForEach-Object { "<li>$(Esc $_)</li>" }) -join "`n" } else { '<li class="muted">None</li>' }
    $failHtml = if (@($ap.failed_checks).Count -gt 0) { (@($ap.failed_checks) | ForEach-Object { "<li><code>$(Esc $_.check)</code>: $(Esc $_.error)</li>" }) -join "`n" } else { '<li class="muted">None</li>' }

    $apStepPills = New-Object Text.StringBuilder
    if ($ap.steps) {
        foreach ($sp in $ap.steps.PSObject.Properties) {
            $dc = switch ([string]$sp.Value) { 'done' { 'dot' } 'skipped' { 'dot dot-skip' } 'failed' { 'dot dot-fail' } default { 'dot dot-pend' } }
            [void]$apStepPills.AppendLine("    <div class=`"step`" title=`"$(Esc $sp.Value)`"><span class=`"$dc`"></span>$(Esc $sp.Name)</div>")
        }
    }

    $auditFindingsSection = @"
  <h2>Findings by Category <span>Recommendations only &mdash; nothing executed</span></h2>
$($grpSb.ToString())
  <h2>Bottlenecks, Warnings &amp; Failed Checks</h2>
  <div class="cols">
    <div class="card"><h3>Hardware Bottlenecks</h3><ul>$bnHtml</ul></div>
    <div class="card"><h3>Security &amp; Maintenance Warnings</h3><ul>$warnHtml</ul></div>
    <div class="card"><h3>Failed / Unavailable Checks</h3><ul>$failHtml</ul></div>
  </div>
  <h2>Diagnostic Checks</h2>
  <div class="steps">
$($apStepPills.ToString())
  </div>
"@
}

$kpisHtml = if ($ap) {
    @"
    <div class="kpi">
      <div class="k">Health Score</div>
      <div class="v">$(Esc $ap.health_score) / 100</div>
      <div class="d">Read-only baseline</div>
    </div>
    <div class="kpi">
      <div class="k">Free RAM</div>
      <div class="v">$(Esc $ap.free_ram_mb) MB</div>
      <div class="d">of $(Esc $ap.total_ram_gb) GB total</div>
    </div>
    <div class="kpi">
      <div class="k">Free C: Space</div>
      <div class="v">$(Esc $ap.c_free_gb) GB</div>
      <div class="d">$(Esc $ap.c_free_pct)% free</div>
    </div>
    <div class="kpi">
      <div class="k">Findings</div>
      <div class="v">$(@($ap.findings).Count)</div>
      <div class="d">$(@($ap.failed_checks).Count) failed check(s)</div>
    </div>
"@
} elseif ($m -and -not $isAuditOnly) {
    @"
    <div class="kpi">
      <div class="k">Health Score</div>
      <div class="v">$(if($null -ne $hsBefore){$hsBefore}else{'?'}) &rarr; $(if($null -ne $hsAfter){$hsAfter}else{'?'})</div>
      <div class="d">$(Format-Delta $hsBefore $hsAfter 'pts')</div>
    </div>
    <div class="kpi">
      <div class="k">Free RAM</div>
      <div class="v">$(if($null -ne $ramAfter){"$ramAfter MB"}else{'?'})</div>
      <div class="d">$(Format-Delta $ramBefore $ramAfter 'MB')</div>
    </div>
    <div class="kpi">
      <div class="k">Free C: Space</div>
      <div class="v">$(if($null -ne $cAfter){"$cAfter GB"}else{'?'})</div>
      <div class="d">$(Format-Delta $cBefore $cAfter 'GB')</div>
    </div>
    <div class="kpi">
      <div class="k">Steps Done</div>
      <div class="v">$doneCount / $totalSteps</div>
      <div class="d">$(if($m.plan.approved){'Plan verified'}else{'Draft'})</div>
    </div>
"@
} elseif ($hm) {
    @"
    <div class="kpi">
      <div class="k">Memory Commit</div>
      <div class="v">$(Esc $hm.memory.commit_pct)%</div>
      <div class="d">$(Esc $hm.memory.available_mb) MB free</div>
    </div>
    <div class="kpi">
      <div class="k">Idle CPU Avg</div>
      <div class="v">$(Esc $hm.idle_cpu.avg_cpu_pct)%</div>
      <div class="d">Peak $(Esc $hm.idle_cpu.peak_cpu_pct)%</div>
    </div>
    <div class="kpi">
      <div class="k">App Crashes ($(Esc $hm.reliability.days_back)d)</div>
      <div class="v">$(Esc $hm.reliability.application_crashes)</div>
      <div class="d">$(Esc $hm.reliability.unexpected_shutdowns) unexpected shutdown(s)</div>
    </div>
    <div class="kpi">
      <div class="k">Battery</div>
      <div class="v">$(if($hm.battery.present -and $null -ne $hm.battery.full_charge_mwh){"$($hm.battery.full_charge_mwh) mWh"}elseif($hm.battery.present){"$($hm.battery.charge_pct)%"}else{'N/A'})</div>
      <div class="d">$(if($hm.battery.present){"$(Esc $hm.battery.status)"}else{'Desktop / AC'})</div>
    </div>
"@
} else { '' }

$beforeAfterSection = if ($m -and -not $isAuditOnly) {
    @"
  <h2>Before / After <span>Click any row for details</span></h2>
  <div class="tbl">
    <div class="tbl-head">
      <div>Metric</div>
      <div class="num">Before</div>
      <div class="num">After</div>
      <div class="num">Delta</div>
    </div>
$($rowsSb.ToString())
  </div>
"@
} else { '' }

$highlightsSection = if ($m -and -not $isAuditOnly) {
    @"
  <h2>Highlights</h2>
  <div class="cols">
    <div class="card"><h3>Removed &amp; Cleaned</h3><ul>$targetsHtml</ul></div>
    <div class="card"><h3>Kept</h3><ul>$keepHtml</ul></div>
  </div>
"@
} else { '' }

$stepsSection = if ($m -and -not $isAuditOnly) {
    @"
  <h2>Steps ($doneCount / $totalSteps)</h2>
  <div class="steps">
$($stepPills.ToString())
  </div>
"@
} else { '' }

$html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>$titleLabel</title>
<style>
  :root { --bg:#0f172a; --card:#1e293b; --card-alt:#162032; --border:#334155; --text:#e2e8f0; --muted:#94a3b8; --accent:#38bdf8; --ok:#22c55e; --warn:#f59e0b; --fail:#ef4444; }
  @media (prefers-color-scheme: light) {
    :root { --bg:#f8fafc; --card:#ffffff; --card-alt:#f1f5f9; --border:#e2e8f0; --text:#0f172a; --muted:#64748b; --accent:#0284c7; --ok:#16a34a; --warn:#d97706; --fail:#dc2626; }
  }
  * { box-sizing:border-box; }
  body { margin:0; padding:40px 20px; font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif; background:var(--bg); color:var(--text); line-height:1.5; }
  .wrap { max-width:860px; margin:0 auto; }
  header { display:flex; justify-content:space-between; align-items:center; gap:12px; margin-bottom:28px; }
  h1 { margin:0; font-size:1.45rem; letter-spacing:-0.01em; }
  .sub { color:var(--muted); font-size:0.85rem; margin-top:4px; }
  h2 { margin:32px 0 12px; font-size:0.82rem; text-transform:uppercase; letter-spacing:0.08em; color:var(--accent); display:flex; justify-content:space-between; align-items:center; }
  h2 span { color:var(--muted); font-size:0.74rem; text-transform:none; letter-spacing:0; font-weight:400; }
  .kpis { display:grid; grid-template-columns:repeat(auto-fit,minmax(175px,1fr)); gap:12px; }
  .kpi { background:var(--card); border:1px solid var(--border); border-radius:12px; padding:16px 18px; }
  .kpi .k { color:var(--muted); font-size:0.75rem; text-transform:uppercase; letter-spacing:0.06em; }
  .kpi .v { font-size:1.5rem; font-weight:700; margin:6px 0 2px; }
  .kpi .d { font-size:0.85rem; color:var(--ok); font-weight:600; }
  .tbl { background:var(--card); border:1px solid var(--border); border-radius:12px; overflow:hidden; font-size:0.9rem; }
  .tbl-head, .row summary { display:grid; grid-template-columns:1.5fr 1fr 1fr 1fr; gap:12px; padding:11px 16px; align-items:center; }
  .tbl-head { color:var(--muted); font-size:0.74rem; text-transform:uppercase; letter-spacing:0.05em; font-weight:600; border-bottom:1px solid var(--border); }
  .row { border-bottom:1px solid var(--border); }
  .row:last-child { border-bottom:none; }
  .row summary { list-style:none; cursor:pointer; user-select:none; transition:background 0.15s; }
  .row summary::-webkit-details-marker { display:none; }
  .row summary:hover { background:rgba(148,163,184,0.07); }
  .metric { display:flex; align-items:center; gap:8px; font-weight:500; }
  .chev { display:inline-block; color:var(--muted); font-size:0.75rem; transition:transform 0.16s ease; }
  .row[open] .chev { transform:rotate(90deg); color:var(--accent); }
  .detail { padding:10px 16px 14px 34px; background:var(--card-alt); border-top:1px solid var(--border); color:var(--muted); font-size:0.85rem; }
  .num { text-align:right; font-variant-numeric:tabular-nums; }
  .ok { color:var(--ok); font-weight:600; }
  .muted { color:var(--muted); }
  .pill { display:inline-block; padding:3px 10px; border-radius:999px; font-size:0.75rem; font-weight:600; }
  .pill-ok { background:rgba(34,197,94,0.16); color:var(--ok); }
  .pill-warn { background:rgba(245,158,11,0.16); color:var(--warn); }
  .cols { display:grid; grid-template-columns:repeat(auto-fit,minmax(260px,1fr)); gap:12px; }
  .card { background:var(--card); border:1px solid var(--border); border-radius:12px; padding:16px 18px; }
  .card h3 { margin:0 0 10px; font-size:0.82rem; color:var(--muted); text-transform:uppercase; letter-spacing:0.05em; }
  ul { margin:0; padding-left:18px; font-size:0.9rem; }
  li { margin:6px 0; }
  code { background:rgba(148,163,184,0.14); padding:1px 6px; border-radius:4px; font-size:0.84em; }
  .steps { display:flex; flex-wrap:wrap; gap:8px; }
  .step { background:var(--card); border:1px solid var(--border); border-radius:8px; padding:6px 10px; font-size:0.82rem; display:flex; align-items:center; gap:6px; }
  .dot { width:7px; height:7px; border-radius:50%; background:var(--ok); }
  .dot-skip { background:var(--muted); }
  .dot-warn { background:var(--warn); }
  .dot-fail { background:var(--fail); }
  .dot-pend { background:var(--accent); }
  footer { margin-top:36px; color:var(--muted); font-size:0.78rem; display:flex; justify-content:space-between; }
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div>
      <h1>$(Esc $hostName)</h1>
      <div class="sub">$subLine</div>
    </div>
    <span class="pill $badgeClass">$(Esc $badgeText)</span>
  </header>

  <section class="kpis">
$kpisHtml
  </section>

  $auditOnlyBanner

$beforeAfterSection

$auditFindingsSection

$healthMetricsSection

$highlightsSection

$notesSection

$stepsSection

  <footer>
    <span>windows-debloat</span>
    <span>$(Get-Date -Format 'yyyy-MM-dd HH:mm')</span>
  </footer>
</div>
</body>
</html>
"@

try {
    [IO.File]::WriteAllText($OutPath, $html, (New-Object Text.UTF8Encoding($false)))
} catch {
    Write-Output "[ERROR] Failed to write report to '$OutPath': $($_.Exception.Message)"
    exit 1
}
Write-Output "REPORT_GENERATED: $OutPath"
