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

    [string]$NetworkDiagPath,

    [string]$StorageDiagPath,

    [string]$NetworkExposurePath,

    [string]$SecurityConfigPath,

    [string]$PersistencePath,

    [string]$AppHygienePath,

    [string]$SecurityEventsPath,

    [string]$HistoryPath,

    [string]$MachineUuid,

    [switch]$AuditOnly,

    [string]$OutPath
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

. (Join-Path (Join-Path $PSScriptRoot 'lib') 'common.ps1')

if (-not $ManifestPath -and -not $HealthMetricsPath -and -not $AuditPayloadPath) {
    throw "Specify -ManifestPath, -HealthMetricsPath (with -AuditOnly), -AuditPayloadPath (with -AuditOnly), or a combination."
}

$m           = Import-SectionJson -Path $ManifestPath        -Label 'Manifest'
$ap          = Import-SectionJson -Path $AuditPayloadPath    -Label 'Audit payload JSON'
$hm          = Import-SectionJson -Path $HealthMetricsPath   -FallbackObj $ap -FallbackProp 'health_metrics'   -Label 'Health metrics JSON'
$netDiag     = Import-SectionJson -Path $NetworkDiagPath     -FallbackObj $ap -FallbackProp 'network_diag'     -Label 'Network diagnostics JSON'
$stDiag      = Import-SectionJson -Path $StorageDiagPath     -FallbackObj $ap -FallbackProp 'storage_diag'     -Label 'Storage diagnostics JSON'
$ne          = Import-SectionJson -Path $NetworkExposurePath -FallbackObj $ap -FallbackProp 'network_exposure' -Label 'Network exposure JSON'
$secCfg      = Import-SectionJson -Path $SecurityConfigPath  -FallbackObj $ap -FallbackProp 'security_config'  -Label 'Security config JSON'
$persistData = Import-SectionJson -Path $PersistencePath     -FallbackObj $ap -FallbackProp 'persistence'      -Label 'Persistence JSON'
$appHyg      = Import-SectionJson -Path $AppHygienePath      -FallbackObj $ap -FallbackProp 'app_hygiene'      -Label 'App hygiene JSON'
$secEvt      = Import-SectionJson -Path $SecurityEventsPath  -FallbackObj $ap -FallbackProp 'security_events'  -Label 'Security events JSON'

$isCombined  = ($null -ne $m) -and ($null -ne $ap) -and (-not $AuditOnly.IsPresent)
$isAuditOnly = $AuditOnly.IsPresent -or ($null -eq $m)

# Load run history snapshots (explicit -HistoryPath or auto-discovered beside manifest/payload)
$historySnapshots = @()
$effHistPath = $null
if ($HistoryPath) {
    $effHistPath = Resolve-FsPath $HistoryPath
} else {
    $baseDir = if ($ManifestPath) { Split-Path -Parent $ManifestPath } elseif ($AuditPayloadPath) { Split-Path -Parent $AuditPayloadPath } else { $null }
    $baseHost = if ($m -and $m.target) { [string]$m.target } elseif ($ap -and $ap.hostname) { [string]$ap.hostname } elseif ($hm -and $hm.hostname) { [string]$hm.hostname } else { $null }
    if ($baseDir -and $baseHost) {
        $safeHistHost = ($baseHost -replace '[^a-zA-Z0-9._-]', '_')
        $candHist = Join-Path $baseDir "history_${safeHistHost}.json"
        if (Test-Path -LiteralPath $candHist) { $effHistPath = $candHist }
    }
}
if ($effHistPath -and (Test-Path -LiteralPath $effHistPath)) {
    try {
        $hRaw = Read-JsonFile -Path $effHistPath
        $hAll = if ($hRaw -is [array]) { @($hRaw) } elseif ($hRaw.PSObject.Properties['snapshots']) { @($hRaw.snapshots) } else { @($hRaw) }
        $targetUuid = if ($MachineUuid) {
            $MachineUuid
        } elseif ($m -and $m.machine_id -and $m.machine_id.bios_uuid) {
            [string]$m.machine_id.bios_uuid
        } elseif ($ap -and $ap.PSObject.Properties['machine_id'] -and $ap.machine_id.bios_uuid) {
            [string]$ap.machine_id.bios_uuid
        } else { $null }
        if ($targetUuid) {
            $hAll = @($hAll | Where-Object { (-not $_.machine_id.bios_uuid) -or ([string]$_.machine_id.bios_uuid -eq $targetUuid) })
        }
        $historySnapshots = @($hAll | Sort-Object { [string]$_.timestamp })
    } catch {
        $historySnapshots = @()
    }
}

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
    $reportsDir = Join-Path $docsDir 'winspect-reports'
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

    $commitPctNum = if ($null -ne $mem.commit_pct) { [math]::Min(100, [math]::Max(0, [double]$mem.commit_pct)) } else { 0 }
    $commitBarCls = if ($commitPctNum -ge 85) { 'bar-fill bar-fail' } elseif ($commitPctNum -ge 65) { 'bar-fill bar-warn' } else { 'bar-fill bar-ok' }

    $cpuAvgNum = if ($null -ne $cpu.avg_cpu_pct) { [math]::Min(100, [math]::Max(0, [double]$cpu.avg_cpu_pct)) } else { 0 }
    $cpuBarCls = if ($cpuAvgNum -ge 30) { 'bar-fill bar-fail' } elseif ($cpuAvgNum -ge 15) { 'bar-fill bar-warn' } else { 'bar-fill bar-ok' }

    $pfText = if ($mem.pagefiles -and @($mem.pagefiles).Count -gt 0) {
        (@($mem.pagefiles) | ForEach-Object { "$($_.name): $($_.current_mb)/$($_.allocated_mb) MB (peak $($_.peak_mb))" }) -join ', '
    } else { 'None' }

    $topMemRows = if ($mem.top_processes -and @($mem.top_processes).Count -gt 0) {
        (@($mem.top_processes) | Select-Object -First 8 | ForEach-Object {
            "<tr><td><code>$(Esc $_.name)</code></td><td class=`"num muted`">$(Esc $_.id)</td><td class=`"num`">$(Esc $_.ram_mb) MB</td><td class=`"num muted`">$(Esc $_.private_mb) MB</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="4" class="muted">No data</td></tr>' }

    $topCpuRows = if ($cpu.top_consumers -and @($cpu.top_consumers).Count -gt 0) {
        (@($cpu.top_consumers) | Select-Object -First 8 | ForEach-Object {
            "<tr><td><code>$(Esc $_.name)</code></td><td class=`"num muted`">$(Esc $_.id)</td><td class=`"num`">$(Esc $_.cpu_s)s</td><td class=`"num muted`">$(Esc $_.avg_pct)%</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="4" class="muted">No processes &gt; 0.05s CPU</td></tr>' }

    $batBody = if ($bat -and $bat.present) {
        $designTxt = if ($null -ne $bat.design_capacity_mwh) { "$($bat.design_capacity_mwh) mWh" } else { 'N/A' }
        $fullTxt   = if ($null -ne $bat.full_charge_mwh)     { "$($bat.full_charge_mwh) mWh" }     else { 'N/A' }
        $wearTxt   = if ($null -ne $bat.wear_pct)            { "$($bat.wear_pct)%" }                else { 'N/A' }
        $cycTxt    = if ($null -ne $bat.cycle_count)         { "$($bat.cycle_count)" }              else { 'Unavailable' }
        $chgNum    = if ($null -ne $bat.charge_pct)          { [math]::Min(100, [math]::Max(0, [double]$bat.charge_pct)) } else { 0 }
        $batBarCls = if ($chgNum -le 20) { 'bar-fill bar-fail' } elseif ($chgNum -le 45) { 'bar-fill bar-warn' } else { 'bar-fill bar-ok' }
        @"
      <div class="bar-wrap"><div class="bar-head"><span>Charge Level</span><strong>$(Esc $bat.charge_pct)%</strong></div><div class="bar"><div class="$batBarCls" style="width:${chgNum}%"></div></div></div>
      <div class="metrics-row metrics-6">
        <div class="mr"><span>Status</span><strong>$(Esc $bat.status)</strong></div>
        <div class="mr"><span>Power</span><strong>$(if($bat.on_ac_power){'AC'}else{'Battery'})</strong></div>
        <div class="mr"><span>Design</span><strong>$(Esc $designTxt)</strong></div>
        <div class="mr"><span>Full Charge</span><strong>$(Esc $fullTxt)</strong></div>
        <div class="mr"><span>Wear</span><strong>$(Esc $wearTxt)</strong></div>
        <div class="mr"><span>Cycles</span><strong>$(Esc $cycTxt)</strong></div>
      </div>
"@
    } else { '<div class="empty">No battery detected (desktop or not reported by firmware).</div>' }

    $snapDate = try { ([datetime]$hm.timestamp).ToString('yyyy-MM-dd HH:mm') } catch { $hm.timestamp }

    # Inline SVG chart: Idle CPU utilization over window
    $cpuSvg = ''
    if ($cpu.samples -and @($cpu.samples).Count -ge 2) {
        $pts = @($cpu.samples)
        $w = 640; $h = 72; $padY = 6
        $maxVal = [math]::Max(20, [double](($pts | Measure-Object -Maximum).Maximum))
        $coords = New-Object System.Collections.Generic.List[string]
        $stepX = $w / [double]($pts.Count - 1)
        for ($i = 0; $i -lt $pts.Count; $i++) {
            $x = ([math]::Round($i * $stepX, 1)).ToString([Globalization.CultureInfo]::InvariantCulture)
            $y = ([math]::Round(($h - $padY) - (([double]$pts[$i] / $maxVal) * ($h - ($padY * 2))), 1)).ToString([Globalization.CultureInfo]::InvariantCulture)
            [void]$coords.Add("$x,$y")
        }
        $polyLine = $coords -join ' '
        $areaPts  = "0,$h $polyLine $w,$h"
        $cpuSvg = @"
      <div class="chart-wrap">
        <svg viewBox="0 0 $w $h" preserveAspectRatio="none" class="chart-svg" aria-label="Idle CPU Utilization Chart">
          <polygon points="$areaPts" fill="rgba(56,189,248,0.16)" />
          <polyline points="$polyLine" fill="none" stroke="var(--accent)" stroke-width="2" stroke-linejoin="round" stroke-linecap="round" />
        </svg>
        <div class="chart-axis"><span>0s</span><span>Peak scale: $([math]::Round($maxVal,0))%</span><span>$(Esc $cpu.window_seconds)s</span></div>
      </div>
"@
    }

    # Inline SVG chart: Memory breakdown (Used vs Available)
    $memUsedMb = if ($null -ne $mem.total_ram_mb -and $null -ne $mem.available_mb) { [math]::Round([double]$mem.total_ram_mb - [double]$mem.available_mb, 1) } else { 0 }
    $memUsedPct = if ($mem.total_ram_mb -and $mem.total_ram_mb -gt 0) { [math]::Round(($memUsedMb / [double]$mem.total_ram_mb) * 100, 1) } else { 0 }

    # Inline SVG bar chart: Boot Time history
    $bootObj = $hm.boot
    $bootCardHtml = ''
    if ($bootObj) {
        $bootHist = @($bootObj.history)
        $bootBarsHtml = ''
        if ($bootHist.Count -gt 0) {
            $maxBoot = [math]::Max(10, [double](($bootHist | ForEach-Object { [double]$_.boot_s } | Measure-Object -Maximum).Maximum))
            $barItems = New-Object Text.StringBuilder
            foreach ($bh in $bootHist) {
                $bPct = [math]::Round(([double]$bh.boot_s / $maxBoot) * 100, 1)
                $lbl = if ($bh.timestamp) { $bh.timestamp } else { 'Boot' }
                [void]$barItems.AppendLine("<div class=`"v-bar-col`"><strong class=`"v-bar-val`">$(Esc $bh.boot_s)s</strong><div class=`"v-bar-track`"><div class=`"v-bar-fill`" style=`"height:${bPct}%`"></div></div><span class=`"v-bar-lbl`">$(Esc $lbl)</span></div>")
            }
            $bootBarsHtml = "<div class=`"v-bars`">$($barItems.ToString())</div>"
        } else {
            $bootBarsHtml = '<div class="card-foot">Boot duration history unavailable (Diagnostics-Performance Event ID 100 requires elevation or enabled log).</div>'
        }
        $latestTxt = if ($null -ne $bootObj.latest_boot_s) { "$($bootObj.latest_boot_s)s" } else { 'N/A' }
        $mainTxt   = if ($null -ne $bootObj.main_path_s)   { "$($bootObj.main_path_s)s" }   else { 'N/A' }
        $postTxt   = if ($null -ne $bootObj.post_boot_s)   { "$($bootObj.post_boot_s)s" }   else { 'N/A' }
        $bootCardHtml = @"
    <div class="card">
      <div class="card-head"><h3>Boot Time</h3><span class="chip">$(Esc $latestTxt)</span></div>
      <div class="metrics-row">
        <div class="mr"><span>Last Boot</span><strong>$(Esc $bootObj.last_boot_time)</strong></div>
        <div class="mr"><span>Uptime</span><strong>$(Esc $bootObj.uptime)</strong></div>
        <div class="mr"><span>Total Boot</span><strong>$(Esc $latestTxt)</strong></div>
        <div class="mr"><span>Main Path</span><strong>$(Esc $mainTxt)</strong></div>
        <div class="mr"><span>Post-Boot</span><strong>$(Esc $postTxt)</strong></div>
      </div>
      $bootBarsHtml
    </div>
"@
    }

    # Horizontal bars for Reliability counts
    $relMax = [math]::Max(1, [int]((@($rel.application_crashes, $rel.application_hangs, $rel.windows_crashes, $rel.unexpected_shutdowns, $rel.hardware_errors_whea, $rel.critical_sys_events) | Measure-Object -Maximum).Maximum))
    $relItems = @(
        @{ label='App Crashes'; val=[int]$rel.application_crashes; cls=if($rel.application_crashes -gt 0){'h-bar-warn'}else{''} },
        @{ label='Unexpected Off'; val=[int]$rel.unexpected_shutdowns; cls=if($rel.unexpected_shutdowns -gt 0){'h-bar-warn'}else{''} },
        @{ label='Critical System'; val=[int]$rel.critical_sys_events; cls=if($rel.critical_sys_events -gt 0){'h-bar-warn'}else{''} },
        @{ label='OS Crashes'; val=[int]$rel.windows_crashes; cls=if($rel.windows_crashes -gt 0){'h-bar-fail'}else{''} },
        @{ label='WHEA Hardware'; val=[int]$rel.hardware_errors_whea; cls=if($rel.hardware_errors_whea -gt 0){'h-bar-fail'}else{''} },
        @{ label='App Hangs'; val=[int]$rel.application_hangs; cls='' }
    )
    $relBarsSb = New-Object Text.StringBuilder
    foreach ($ri in $relItems) {
        $rp = [math]::Round(($ri.val / [double]$relMax) * 100, 1)
        [void]$relBarsSb.AppendLine("<div class=`"h-bar-row`"><span class=`"h-bar-lbl`">$(Esc $ri.label)</span><div class=`"h-bar-track`"><div class=`"h-bar-fill $($ri.cls)`" style=`"width:${rp}%`"></div></div><strong class=`"h-bar-val`">$($ri.val)</strong></div>")
    }

    $cpuWarnHtml = if ($cpu.workload_warning) {
        "<div class=`"card-foot`" style=`"color:var(--warn);margin-bottom:10px;`">$(Esc $cpu.workload_warning)</div>"
    } else { '' }

    $crashRows = if ($rel.crash_breakdown -and @($rel.crash_breakdown).Count -gt 0) {
        (@($rel.crash_breakdown) | Select-Object -First 10 | ForEach-Object {
            $recTxt = if ($_.recurring) { 'Yes' } else { 'No' }
            $instTxt = if ($_.installed) { 'Yes' } else { 'No' }
            "<tr><td><strong>$(Esc $_.executable)</strong></td><td class=`"muted`">$(Esc $_.publisher)</td><td class=`"num`">$(Esc $_.count)</td><td class=`"num muted`">$(Esc $_.latest)</td><td class=`"num`">$recTxt</td><td class=`"num`">$instTxt</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="6" class="muted">No application crashes recorded in this window.</td></tr>' }

    $therm = $hm.thermals
    $thermChip = if ($therm -and $therm.available) { 'Active' } else { 'N/A' }
    $cpuTempStr = if ($therm -and $null -ne $therm.cpu_temp_c) { "$($therm.cpu_temp_c) &deg;C" } else { 'N/A' }
    $gpuTempStr = if ($therm -and $null -ne $therm.gpu_temp_c) { "$($therm.gpu_temp_c) &deg;C" } else { 'N/A' }
    $cpuTempCls = if ($therm -and $null -ne $therm.cpu_temp_c) { if ([double]$therm.cpu_temp_c -ge 90) { 'fail' } elseif ([double]$therm.cpu_temp_c -ge 80) { 'warn' } else { 'ok' } } else { 'muted' }
    $gpuTempCls = if ($therm -and $null -ne $therm.gpu_temp_c) { if ([double]$therm.gpu_temp_c -ge 85) { 'fail' } elseif ([double]$therm.gpu_temp_c -ge 75) { 'warn' } else { 'ok' } } else { 'muted' }
    $thermBody = if ($therm -and $therm.available) {
        $tNote = if ($therm.note) { "<div class=`"muted`" style=`"font-size:0.75rem;margin-top:8px;`">$(Esc $therm.note)</div>" } else { '' }
        $tGpuUtil = if ($null -ne $therm.gpu_util_pct) { " &bull; $($therm.gpu_util_pct)% load" } else { '' }
        "<div class=`"mini-rows`">" +
        "<div class=`"mr`"><span>CPU</span><strong class=`"$cpuTempCls`">$cpuTempStr</strong></div>" +
        "<div class=`"mr`"><span>CPU Sensor</span><strong class=`"muted`" style=`"font-weight:400;font-size:0.76rem;`">$(if($therm.cpu_source){Esc $therm.cpu_source}else{'N/A'})</strong></div>" +
        "<div class=`"mr`"><span>GPU</span><strong class=`"$gpuTempCls`">$gpuTempStr$tGpuUtil</strong></div>" +
        "<div class=`"mr`"><span>GPU Model</span><strong class=`"muted`" style=`"font-weight:400;font-size:0.76rem;`">$(if($therm.gpu_name){Esc $therm.gpu_name}else{'N/A'})</strong></div>" +
        "<div class=`"mr`"><span>GPU Sensor</span><strong class=`"muted`" style=`"font-weight:400;font-size:0.76rem;`">$(if($therm.gpu_source){Esc $therm.gpu_source}else{'N/A'})</strong></div>" +
        "</div>$tNote"
    } else {
        '<div class="empty">No readable temperature sensors exposed (ACPI requires elevation; GPU needs nvidia-smi or LibreHardwareMonitor).</div>'
    }

    $healthMetricsSection = @"
  <h2>System Health Metrics</h2>
  <div class="stack">
    <div class="card">
      <div class="card-head"><h3>Memory Pressure</h3><span class="chip">$(Esc $mem.commit_pct)% commit</span></div>
      <div class="bar-wrap"><div class="bar-head"><span>Committed / Limit</span><strong>$(Esc $mem.committed_mb) / $(Esc $mem.commit_limit_mb) MB</strong></div><div class="bar"><div class="$commitBarCls" style="width:${commitPctNum}%"></div></div></div>
      <div class="metrics-row">
        <div class="mr"><span>Available RAM</span><strong>$(Esc $mem.available_mb) MB</strong></div>
        <div class="mr"><span>Total RAM</span><strong>$(Esc $mem.total_ram_mb) MB</strong></div>
        <div class="mr"><span>Pages / sec</span><strong>$(Esc $mem.pages_per_sec)</strong></div>
        <div class="mr"><span>Compression</span><strong>$(Esc $mem.memory_compression_mb) MB</strong></div>
        <div class="mr"><span>Pagefile</span><strong>$(Esc $pfText)</strong></div>
      </div>
      <details class="sub-details">
        <summary><span class="chev">&#9656;</span> Top Memory Processes</summary>
        <table class="mini"><thead><tr><th>Process</th><th class="num">PID</th><th class="num">Working Set</th><th class="num">Private</th></tr></thead><tbody>$topMemRows</tbody></table>
      </details>
    </div>

    <div class="card">
      <div class="card-head"><h3>Idle CPU Utilization</h3><span class="chip">$(Esc $cpu.window_seconds)s window</span></div>
      $cpuWarnHtml
      $cpuSvg
      <div class="metrics-row">
        <div class="mr"><span>Average CPU</span><strong>$(Esc $cpu.avg_cpu_pct)%</strong></div>
        <div class="mr"><span>Peak CPU</span><strong>$(Esc $cpu.peak_cpu_pct)%</strong></div>
        <div class="mr"><span>Samples</span><strong>$(Esc $cpu.sample_count)</strong></div>
        <div class="mr"><span>Window</span><strong>$(Esc $cpu.window_seconds)s</strong></div>
      </div>
      <details class="sub-details">
        <summary><span class="chev">&#9656;</span> Top Background Consumers</summary>
        <table class="mini"><thead><tr><th>Process</th><th class="num">PID</th><th class="num">CPU Time</th><th class="num">Avg %</th></tr></thead><tbody>$topCpuRows</tbody></table>
      </details>
    </div>

$bootCardHtml

    <div class="card">
      <div class="card-head"><h3>Reliability</h3><span class="chip">Last $(Esc $rel.days_back) days</span></div>
      <div class="metrics-row metrics-6">
        <div class="mr"><span>App Crashes</span><strong class="$(if($rel.application_crashes -gt 0){'warn'})">$(Esc $rel.application_crashes)</strong></div>
        <div class="mr"><span>App Hangs</span><strong>$(Esc $rel.application_hangs)</strong></div>
        <div class="mr"><span>OS Crashes</span><strong class="$(if($rel.windows_crashes -gt 0){'fail'})">$(Esc $rel.windows_crashes)</strong></div>
        <div class="mr"><span>Unexpected Off</span><strong class="$(if($rel.unexpected_shutdowns -gt 0){'warn'})">$(Esc $rel.unexpected_shutdowns)</strong></div>
        <div class="mr"><span>WHEA Errors</span><strong class="$(if($rel.hardware_errors_whea -gt 0){'fail'})">$(Esc $rel.hardware_errors_whea)</strong></div>
        <div class="mr"><span>Critical Sys</span><strong class="$(if($rel.critical_sys_events -gt 0){'warn'})">$(Esc $rel.critical_sys_events)</strong></div>
      </div>
      <details class="sub-details">
        <summary><span class="chev">&#9656;</span> Application Crash Breakdown</summary>
        <table class="mini"><thead><tr><th>Executable</th><th>Publisher</th><th class="num">Count</th><th class="num">Latest</th><th class="num">Recurring</th><th class="num">Installed</th></tr></thead><tbody>$crashRows</tbody></table>
      </details>
    </div>

    <div class="card">
      <div class="card-head"><h3>Battery Health</h3><span class="chip">$(if($bat -and $bat.present){Esc $bat.status}else{'N/A'})</span></div>
      $batBody
    </div>

    <div class="card">
      <div class="card-head"><h3>CPU &amp; GPU Thermals</h3><span class="chip">$thermChip</span></div>
      $thermBody
    </div>
  </div>
"@
}

$titleLabel = if ($isAuditOnly) { "Read-Only Audit &mdash; $(Esc $hostName)" } else { "Debloat Report &mdash; $(Esc $hostName)" }
$badgeText  = if ($isAuditOnly) { 'Read-only' } else { [string]$m.status }
$badgeClass = if ($isAuditOnly) { 'pill-ok' } elseif ($m.status -eq 'completed') { 'pill-ok' } else { 'pill-warn' }
$subDate    = if ($ap -and $ap.timestamp) { try { ([datetime]$ap.timestamp).ToString('yyyy-MM-dd HH:mm') } catch { Esc $ap.timestamp } } else { Get-Date -Format 'yyyy-MM-dd HH:mm' }
$subLine    = if ($isCombined) { "$(Esc $ap.os_version) &bull; Mode: $(Esc $m.mode) &bull; $subDate" } elseif ($ap) { "$(Esc $ap.os_version) &bull; Audit-only &bull; $subDate" } elseif ($m) { "Mode: $(Esc $m.mode) &bull; Target: $(Esc $m.target) &bull; $subDate" } else { "Audit-only &bull; $subDate" }

$auditOnlyBanner = ''

$auditFindingsSection = ''
if ($ap) {
    $groups = @($ap.findings) | Group-Object -Property category
    $grpSb = New-Object Text.StringBuilder
    if ($groups.Count -eq 0) {
        [void]$grpSb.AppendLine('<div class="card"><div class="empty">No issues flagged.</div></div>')
    } else {
        foreach ($g in $groups) {
            [void]$grpSb.AppendLine("  <h2>$(Esc $g.Name)</h2>")
            [void]$grpSb.AppendLine('  <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;"><table class="mini"><thead><tr><th>Severity</th><th>Finding</th><th>Type</th><th>Evidence</th><th>Recommendation</th></tr></thead><tbody>')
            foreach ($fi in $g.Group) {
                $sc = switch ($fi.severity) { 'high' { 'fail' } 'medium' { 'warn' } default { 'muted' } }
                $tempTxt = if ($fi.temporal) { [string]$fi.temporal } else { 'current' }
                [void]$grpSb.AppendLine("<tr><td><span class=`"$sc`" style=`"font-weight:600;`">$(Esc (([string]$fi.severity).ToUpper()))</span></td><td><strong>$(Esc $fi.title)</strong></td><td class=`"muted`">$(Esc $tempTxt)</td><td class=`"muted`">$(Esc $fi.evidence)</td><td>$(Esc $fi.recommendation)</td></tr>")
            }
            [void]$grpSb.AppendLine('</tbody></table></div>')
        }
    }

    $bnCount = @($ap.bottlenecks).Count
    $warnCount = @($ap.warnings).Count
    $failCount = @($ap.failed_checks).Count
    $bnHtml = if ($bnCount -gt 0) { (@($ap.bottlenecks) | ForEach-Object { "<li>$(Esc $_)</li>" }) -join "`n" } else { '<li class="muted">None detected</li>' }
    $warnHtml = if ($warnCount -gt 0) { (@($ap.warnings) | ForEach-Object { "<li>$(Esc $_)</li>" }) -join "`n" } else { '<li class="muted">None</li>' }
    $failHtml = if ($failCount -gt 0) { (@($ap.failed_checks) | ForEach-Object { "<li><code>$(Esc $_.check)</code> &mdash; $(Esc $_.error)</li>" }) -join "`n" } else { '<li class="muted">None</li>' }

    $apStepPills = New-Object Text.StringBuilder
    if ($ap.steps) {
        foreach ($sp in $ap.steps.PSObject.Properties) {
            $dc = switch ([string]$sp.Value) { 'done' { 'dot' } 'skipped' { 'dot dot-skip' } 'failed' { 'dot dot-fail' } default { 'dot dot-pend' } }
            [void]$apStepPills.AppendLine("    <div class=`"step`" title=`"$(Esc $sp.Value)`"><span class=`"$dc`"></span>$(Esc $sp.Name)</div>")
        }
    }

    $auditFindingsSection = @"
$($grpSb.ToString())
  <h2>Diagnostic Checks</h2>
  <div class="steps">
$($apStepPills.ToString())
  </div>
"@
}

$kpisHtml = if ($ap -and $isAuditOnly) {
    $kpiAoTemp = if ($hm -and $hm.thermals -and ($null -ne $hm.thermals.cpu_temp_c -or $null -ne $hm.thermals.gpu_temp_c)) {
        "$(if($null -ne $hm.thermals.cpu_temp_c){"$($hm.thermals.cpu_temp_c)&deg;"}else{'N/A'}) / $(if($null -ne $hm.thermals.gpu_temp_c){"$($hm.thermals.gpu_temp_c)&deg;"}else{'N/A'})"
    } else { 'N/A' }
    $kpiAoTempSub = if ($hm -and $hm.thermals -and $hm.thermals.available) { 'CPU / GPU (&deg;C)' } else { 'No sensors exposed' }
    @"
    <div class="kpi">
      <div class="k">Health Score</div>
      <div class="v">$(Esc $ap.health_score) / 100</div>
      <div class="d"></div>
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
      <div class="k">Thermals</div>
      <div class="v">$kpiAoTemp</div>
      <div class="d">$kpiAoTempSub</div>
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
    $kpiTempVal = if ($hm.thermals -and ($null -ne $hm.thermals.cpu_temp_c -or $null -ne $hm.thermals.gpu_temp_c)) {
        "$(if($null -ne $hm.thermals.cpu_temp_c){"$($hm.thermals.cpu_temp_c)&deg;"}else{'N/A'}) / $(if($null -ne $hm.thermals.gpu_temp_c){"$($hm.thermals.gpu_temp_c)&deg;"}else{'N/A'})"
    } else { 'N/A' }
    $kpiTempSub = if ($hm.thermals -and $hm.thermals.available) { 'CPU / GPU (&deg;C)' } else { 'No sensors exposed' }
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
      <div class="k">Thermals</div>
      <div class="v">$kpiTempVal</div>
      <div class="d">$kpiTempSub</div>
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

function Format-CmpDelta($prevVal, $currVal, [string]$Unit, [string]$Better) {
    if ($null -eq $prevVal -or $null -eq $currVal) { return '<span class="muted">&mdash;</span>' }
    $d = [math]::Round(([double]$currVal - [double]$prevVal), 1)
    if ($d -eq 0) { return "<span class=`"muted`">0 $Unit</span>" }
    $sign = if ($d -gt 0) { '+' } else { '' }
    $cls = if ($Better -eq 'higher') {
        if ($d -gt 0) { 'ok' } else { 'warn' }
    } elseif ($Better -eq 'lower') {
        if ($d -lt 0) { 'ok' } else { 'warn' }
    } else { 'muted' }
    return "<span class=`"$cls`" style=`"font-weight:600;`">${sign}${d} $Unit</span>"
}

function Format-CmpVal($val, [string]$Unit) {
    if ($null -eq $val) { return '&mdash;' }
    return "$val $Unit".Trim()
}

function Get-SnapStateArr($Snap, [string]$Field) {
    if ($null -eq $Snap) { return @() }
    $stProp = $Snap.PSObject.Properties['state']
    if (-not $stProp -or $null -eq $stProp.Value) { return @() }
    $fp = $stProp.Value.PSObject.Properties[$Field]
    if (-not $fp -or $null -eq $fp.Value) { return @() }
    return @($fp.Value | Where-Object { $null -ne $_ -and [string]$_ -ne '' })
}

function Format-DiffTableHtml($FromSnap, $ToSnap, [string]$Heading, [string]$SubLabel, $MetricDefs) {
    $pm = $FromSnap.metrics
    $cm = $ToSnap.metrics
    $rows = New-Object Text.StringBuilder
    foreach ($md in $MetricDefs) {
        $pv = if ($pm.PSObject.Properties[$md.Key]) { $pm.PSObject.Properties[$md.Key].Value } else { $null }
        $cv = if ($cm.PSObject.Properties[$md.Key]) { $cm.PSObject.Properties[$md.Key].Value } else { $null }
        if ($null -eq $pv -and $null -eq $cv) { continue }
        $dHtml = Format-CmpDelta $pv $cv $md.Unit $md.Better
        [void]$rows.AppendLine("<tr><td><strong>$(Esc $md.Label)</strong></td><td class=`"num muted`">$(Format-CmpVal $pv $md.Unit)</td><td class=`"num`">$(Format-CmpVal $cv $md.Unit)</td><td class=`"num`">$dHtml</td></tr>")
    }
    if ($rows.Length -eq 0) { return '' }
    return @"
      <h2>$(Esc $Heading) <span>$SubLabel</span></h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Metric</th><th class="num">Before / Prev</th><th class="num">Latest</th><th class="num">Delta</th></tr></thead>
          <tbody>
$($rows.ToString())
          </tbody>
        </table>
      </div>
"@
}

$netDiagSection = ''
if ($netDiag) {
    $ndStatus = [string]$netDiag.diagnosis.status
    $ndCls = if ($ndStatus -eq 'Healthy') { 'ok' } elseif ($ndStatus -match 'Degradation|ICMP|DNS') { 'warn' } else { 'fail' }
    $ndGwTxt  = if ($null -ne $netDiag.gateway_ping.avg_ms) { "$($netDiag.gateway_ping.avg_ms) ms" } else { 'N/A' }
    $ndExtTxt = if ($null -ne $netDiag.external_ping.avg_ms) { "$($netDiag.external_ping.avg_ms) ms" } else { 'N/A' }
    $ndDnsTxt = if ($null -ne $netDiag.dns_avg_ms) { "$($netDiag.dns_avg_ms) ms" } else { 'Failed' }

    $ndAdapterRows = if (@($netDiag.adapters).Count -gt 0) {
        (@($netDiag.adapters) | ForEach-Object {
            "<tr><td><strong>$(Esc $_.alias)</strong><div class=`"muted`" style=`"font-size:0.74rem;`">$(Esc $_.description)</div></td><td class=`"muted`">$(Esc $_.link_speed)</td><td>$(Esc $_.ipv4)</td><td class=`"muted`">$(Esc $_.gateway)</td><td class=`"muted`">$(Esc $_.dns)</td><td>$(Esc $_.profile)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="6" class="muted">No active adapters.</td></tr>' }

    $ndDnsRows = if (@($netDiag.dns_tests).Count -gt 0) {
        (@($netDiag.dns_tests) | ForEach-Object {
            $dCls = if ($_.ok) { 'ok' } else { 'fail' }
            "<tr><td><strong>$(Esc $_.name)</strong></td><td><span class=`"$dCls`">$(if($_.ok){'OK'}else{'Failed'})</span></td><td class=`"num`">$(Esc $_.latency_ms) ms</td><td class=`"muted`">$(Esc $_.ip)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="4" class="muted">None run.</td></tr>' }

    $ndTcpRows = if (@($netDiag.tcp_states).Count -gt 0) {
        (@($netDiag.tcp_states) | ForEach-Object {
            "<tr><td><strong>$(Esc $_.state)</strong></td><td class=`"num`">$(Esc $_.count)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="2" class="muted">Unavailable</td></tr>' }

    $ndWifiHtml = if ($netDiag.wifi) {
        "<div class=`"card`"><div class=`"card-head`"><h3>Wi-Fi Signal</h3><span class=`"chip`">$(Esc $netDiag.wifi.signal_pct)%</span></div><ul class=`"clean`"><li><strong>SSID:</strong> $(Esc $netDiag.wifi.ssid)</li><li><strong>Radio:</strong> $(Esc $netDiag.wifi.radio_type)</li><li><strong>Channel:</strong> $(Esc $netDiag.wifi.channel)</li></ul></div>"
    } else {
        "<div class=`"card`"><div class=`"card-head`"><h3>Wi-Fi Signal</h3><span class=`"chip`">N/A</span></div><ul class=`"clean`"><li class=`"muted`">No active Wi-Fi interface detected.</li></ul></div>"
    }

    $ndProxyTxt = if ($netDiag.proxy.enabled -or $netDiag.proxy.auto_config_url) {
        "Enabled (Server: $(Esc $netDiag.proxy.server) | PAC: $(Esc $netDiag.proxy.auto_config_url))"
    } else { 'Direct (no system proxy)' }

    $ndAnomHtml = if (@($netDiag.anomalies).Count -gt 0) {
        (@($netDiag.anomalies) | ForEach-Object { "<li class=`"warn`">$(Esc $_)</li>" }) -join "`n"
    } else { '<li class="muted">No anomalies detected.</li>' }

    $netDiagSection = @"
      <div class="notice"><strong class="$ndCls">Diagnosis: $(Esc $ndStatus)</strong> &mdash; $(Esc $netDiag.diagnosis.detail)</div>
      <section class="kpis">
        <div class="kpi"><div class="k">Gateway ($(Esc $netDiag.gateway_ping.target))</div><div class="v">$ndGwTxt</div><div class="d">$(Esc $netDiag.gateway_ping.loss_pct)% loss</div></div>
        <div class="kpi"><div class="k">External ($(Esc $netDiag.external_ping.target))</div><div class="v">$ndExtTxt</div><div class="d">$(Esc $netDiag.external_ping.loss_pct)% loss</div></div>
        <div class="kpi"><div class="k">DNS Avg</div><div class="v">$ndDnsTxt</div><div class="d">$(@($netDiag.dns_tests).Count) test(s)</div></div>
        <div class="kpi"><div class="k">Anomalies</div><div class="v $(if(@($netDiag.anomalies).Count -gt 0){'warn'}else{'ok'})">$(@($netDiag.anomalies).Count)</div><div class="d">$ndProxyTxt</div></div>
      </section>
      <h2>Active Network Adapters ($(@($netDiag.adapters).Count))</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Adapter</th><th>Speed</th><th>IPv4</th><th>Gateway</th><th>DNS</th><th>Profile</th></tr></thead>
          <tbody>$ndAdapterRows</tbody>
        </table>
      </div>
      <div class="grid-3" style="margin-bottom:16px;">
        <div class="card" style="padding:0;overflow:hidden;">
          <table class="mini"><thead><tr><th>DNS Test</th><th>Status</th><th class="num">Latency</th><th>IP</th></tr></thead><tbody>$ndDnsRows</tbody></table>
        </div>
        <div class="card" style="padding:0;overflow:hidden;">
          <table class="mini"><thead><tr><th>TCP State</th><th class="num">Count</th></tr></thead><tbody>$ndTcpRows</tbody></table>
        </div>
        $ndWifiHtml
      </div>
      <div class="card"><div class="card-head"><h3>Configuration Anomalies</h3><span class="chip">$(@($netDiag.anomalies).Count)</span></div><ul class="clean">$ndAnomHtml</ul></div>
"@
}

$storageDiagSection = ''
if ($stDiag) {
    $stDiskRows = if (@($stDiag.disks).Count -gt 0) {
        (@($stDiag.disks) | ForEach-Object {
            $hCls = if ($_.health_status -eq 'Healthy') { 'ok' } else { 'warn' }
            "<tr><td><strong>$(Esc $_.friendly_name)</strong><div class=`"muted`" style=`"font-size:0.74rem;`">$(Esc $_.media_type) &bull; $(Esc $_.bus_type) &bull; $(Esc $_.size_gb) GB</div></td><td><span class=`"$hCls`">$(Esc $_.health_status)</span></td><td class=`"muted`">$(Esc $_.temperature_c)</td><td class=`"muted`">$(Esc $_.power_on_hours)</td><td class=`"muted`">$(Esc $_.read_errors_uncor)</td><td>$(Esc $_.ssd_life)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="6" class="muted">No physical disks reported.</td></tr>' }

    $stPerfRows = if (@($stDiag.performance).Count -gt 0) {
        (@($stDiag.performance) | ForEach-Object {
            "<tr><td><strong>$(Esc $_.name)</strong></td><td class=`"num`">$(Esc $_.avg_read_ms) ms</td><td class=`"num`">$(Esc $_.avg_write_ms) ms</td><td class=`"num`">$(Esc $_.read_mb_s) MB/s</td><td class=`"num`">$(Esc $_.write_mb_s) MB/s</td><td class=`"num`">$(Esc $_.avg_pct)%</td><td class=`"num`">$(Esc $_.max_queue)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="7" class="muted">Performance counters unavailable.</td></tr>' }

    $stVolRows = if (@($stDiag.volumes).Count -gt 0) {
        (@($stDiag.volumes) | ForEach-Object {
            $fCls = if ($null -ne $_.free_pct -and [double]$_.free_pct -lt 15) { 'warn' } else { 'ok' }
            "<tr><td><strong>$(Esc $_.drive)</strong> $(Esc $_.label)</td><td>$(Esc $_.filesystem)</td><td class=`"num`">$(Esc $_.size_gb) GB</td><td class=`"num`">$(Esc $_.free_gb) GB</td><td class=`"num $fCls`">$(Esc $_.free_pct)%</td><td class=`"muted`">$(Esc $_.health)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="6" class="muted">No volumes reported.</td></tr>' }

    $stEvtRows = if (@($stDiag.events).Count -gt 0) {
        (@($stDiag.events) | ForEach-Object {
            $eCls = if ($_.provider -eq 'Ntfs' -or $_.id -in @(7, 11, 51, 55)) { 'warn' } else { 'muted' }
            "<tr><td class=`"muted`">$(Esc $_.time)</td><td><span class=`"$eCls`" style=`"font-weight:600;`">$(Esc $_.provider)</span></td><td class=`"num`">$(Esc $_.id)</td><td class=`"muted`" style=`"font-size:0.75rem;`">$(Esc $_.message)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="4" class="muted">No NTFS or storage warning/error events in window.</td></tr>' }

    $stNote = if ($stDiag.note) { Esc $stDiag.note } else { 'SMART and vendor-specific health indicators are best-effort signals, not guarantees against sudden drive failure.' }
    $storageDiagSection = @"
      <div class="notice"><strong>Disclaimer:</strong> $stNote</div>
      <section class="kpis">
        <div class="kpi"><div class="k">Physical Disks</div><div class="v">$(Esc $stDiag.summary.disk_count)</div><div class="d">$(Esc $stDiag.summary.volume_count) volume(s)</div></div>
        <div class="kpi"><div class="k">NTFS Events ($(Esc $stDiag.days_back)d)</div><div class="v $(if([int]$stDiag.summary.ntfs_event_count -gt 0){'warn'}else{'ok'})">$(Esc $stDiag.summary.ntfs_event_count)</div><div class="d">filesystem log entries</div></div>
        <div class="kpi"><div class="k">Storage Events ($(Esc $stDiag.days_back)d)</div><div class="v $(if([int]$stDiag.summary.storage_event_count -gt 0){'warn'}else{'ok'})">$(Esc $stDiag.summary.storage_event_count)</div><div class="d">disk/controller/volsnap</div></div>
        <div class="kpi"><div class="k">Total Events</div><div class="v">$(Esc $stDiag.summary.total_events)</div><div class="d">last $(Esc $stDiag.days_back) days</div></div>
      </section>
      <h2>Physical Disks, SMART &amp; SSD Life</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Disk</th><th>Status</th><th>Temp</th><th>Power-On</th><th>Uncorr. Read Err</th><th>SSD Remaining Life</th></tr></thead>
          <tbody>$stDiskRows</tbody>
        </table>
      </div>
      <h2>Disk Response Times &amp; Throughput (Live Sample)</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Disk</th><th class="num">Avg Read</th><th class="num">Avg Write</th><th class="num">Read MB/s</th><th class="num">Write MB/s</th><th class="num">% Time</th><th class="num">Max Queue</th></tr></thead>
          <tbody>$stPerfRows</tbody>
        </table>
      </div>
      <h2>Partitions &amp; Filesystems</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Volume</th><th>FS</th><th class="num">Size</th><th class="num">Free</th><th class="num">Free %</th><th>Health</th></tr></thead>
          <tbody>$stVolRows</tbody>
        </table>
      </div>
      <h2>NTFS &amp; Storage Reliability Events (last $(Esc $stDiag.days_back) days)</h2>
      <div class="card" style="padding:0;overflow:hidden;">
        <table class="mini">
          <thead><tr><th>Time</th><th>Provider</th><th class="num">ID</th><th>Message</th></tr></thead>
          <tbody>$stEvtRows</tbody>
        </table>
      </div>
"@
}

$networkExposureSection = ''
if ($ne) {
    $neFlagRows = if (@($ne.flagged_listeners).Count -gt 0) {
        (@($ne.flagged_listeners) | ForEach-Object {
            $scCls = if ($_.scope -eq 'All-Interfaces') { 'fail' } elseif ($_.scope -eq 'LAN-Bound') { 'warn' } else { 'muted' }
            "<tr><td>$(Esc $_.protocol)</td><td class=`"num`"><strong>$(Esc $_.port)</strong></td><td>$(Esc $_.service_hint)</td><td><span class=`"$scCls`" style=`"font-weight:600;`">$(Esc $_.scope)</span></td><td class=`"muted`">$(Esc $_.address)</td><td>$(Esc $_.process) ($(Esc $_.pid))</td><td class=`"muted`">$(Esc $_.service)</td><td class=`"warn`">$(Esc ($_.flags -join ', '))</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="8" class="muted">No flagged management or unexpected listeners.</td></tr>' }

    $neTcpRows = if (@($ne.tcp_listeners).Count -gt 0) {
        (@($ne.tcp_listeners) | ForEach-Object {
            $scCls = if ($_.scope -eq 'All-Interfaces') { 'warn' } elseif ($_.scope -eq 'LAN-Bound') { 'warn' } else { 'ok' }
            "<tr><td class=`"num`"><strong>$(Esc $_.port)</strong></td><td>$(Esc $_.service_hint)</td><td><span class=`"$scCls`">$(Esc $_.scope)</span></td><td class=`"muted`">$(Esc $_.address)</td><td>$(Esc $_.process) ($(Esc $_.pid))</td><td class=`"muted`">$(Esc $_.service)</td><td class=`"muted`" style=`"font-size:0.74rem;word-break:break-all;`">$(Esc $_.path)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="7" class="muted">None observed.</td></tr>' }

    $neUdpRows = if (@($ne.udp_endpoints).Count -gt 0) {
        (@($ne.udp_endpoints) | ForEach-Object {
            $scCls = if ($_.scope -eq 'Localhost') { 'ok' } else { 'muted' }
            "<tr><td class=`"num`"><strong>$(Esc $_.port)</strong></td><td>$(Esc $_.service_hint)</td><td><span class=`"$scCls`">$(Esc $_.scope)</span></td><td class=`"muted`">$(Esc $_.address)</td><td>$(Esc $_.process) ($(Esc $_.pid))</td><td class=`"muted`">$(Esc $_.service)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="6" class="muted">None observed.</td></tr>' }

    $neFwRows = if ($ne.PSObject.Properties['fw_error'] -and $ne.fw_error) {
        "<tr><td colspan=`"5`" class=`"warn`">$(Esc $ne.fw_error) &mdash; run elevated to inspect inbound Allow rules.</td></tr>"
    } elseif (@($ne.inbound_fw_rules).Count -gt 0) {
        (@($ne.inbound_fw_rules) | Select-Object -First 100 | ForEach-Object {
            "<tr><td><strong>$(Esc $_.name)</strong></td><td class=`"muted`">$(Esc $_.profile)</td><td>$(Esc $_.protocol)</td><td class=`"num`">$(Esc $_.local_port)</td><td class=`"muted`">$(Esc $_.remote_address)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="5" class="muted">None observed.</td></tr>' }

    $neFwCountTxt = if ($ne.PSObject.Properties['fw_error'] -and $ne.fw_error) { 'N/A' } else { Esc $ne.summary.inbound_allow_rules }
    $neFwSubTxt   = if ($ne.PSObject.Properties['fw_error'] -and $ne.fw_error) { 'admin required' } else { 'enabled FW rules' }
    $neNote = if ($ne.note) { Esc $ne.note } else { 'A listening port is not automatically externally accessible. Firewall rules, network profiles, routing, and NAT affect actual exposure.' }
    $networkExposureSection = @"
      <div class="notice"><strong>Exposure Note:</strong> $neNote</div>
      <section class="kpis" style="grid-template-columns:repeat(5,minmax(0,1fr));">
        <div class="kpi"><div class="k">TCP Listeners</div><div class="v">$(Esc $ne.summary.tcp_listen_count)</div><div class="d">$(Esc $ne.summary.non_localhost_tcp) non-localhost</div></div>
        <div class="kpi"><div class="k">UDP Endpoints</div><div class="v">$(Esc $ne.summary.udp_endpoint_count)</div><div class="d">observable</div></div>
        <div class="kpi"><div class="k">Flagged</div><div class="v $(if([int]$ne.summary.flagged_count -gt 0){'warn'}else{'ok'})">$(Esc $ne.summary.flagged_count)</div><div class="d">mgmt / unexpected</div></div>
        <div class="kpi"><div class="k">Inbound Allow</div><div class="v">$neFwCountTxt</div><div class="d">$neFwSubTxt</div></div>
        <div class="kpi"><div class="k">Net Profiles</div><div class="v">$(@($ne.network_profiles).Count)</div><div class="d">active interface(s)</div></div>
      </section>
      <h2>Flagged Listeners (Management / Unexpected)</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Proto</th><th class="num">Port</th><th>Service Hint</th><th>Scope</th><th>Address</th><th>Process (PID)</th><th>Service</th><th>Flags</th></tr></thead>
          <tbody>$neFlagRows</tbody>
        </table>
      </div>
      <h2>Listening TCP Ports ($(@($ne.tcp_listeners).Count))</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th class="num">Port</th><th>Hint</th><th>Scope</th><th>Address</th><th>Process (PID)</th><th>Service</th><th>Executable Path</th></tr></thead>
          <tbody>$neTcpRows</tbody>
        </table>
      </div>
      <details style="margin-bottom:16px;">
        <summary style="cursor:pointer;padding:8px 0;font-size:0.78rem;font-weight:600;text-transform:uppercase;letter-spacing:0.06em;color:var(--muted);">Listening UDP Endpoints ($(@($ne.udp_endpoints).Count))</summary>
        <div class="card" style="padding:0;overflow:hidden;margin-top:6px;">
          <table class="mini">
            <thead><tr><th class="num">Port</th><th>Hint</th><th>Scope</th><th>Address</th><th>Process (PID)</th><th>Service</th></tr></thead>
            <tbody>$neUdpRows</tbody>
          </table>
        </div>
      </details>
      <details>
        <summary style="cursor:pointer;padding:8px 0;font-size:0.78rem;font-weight:600;text-transform:uppercase;letter-spacing:0.06em;color:var(--muted);">Enabled Inbound Allow Firewall Rules ($(@($ne.inbound_fw_rules).Count), showing up to 100)</summary>
        <div class="card" style="padding:0;overflow:hidden;margin-top:6px;">
          <table class="mini">
            <thead><tr><th>Rule Name</th><th>Profile</th><th>Protocol</th><th class="num">Local Port</th><th>Remote Address</th></tr></thead>
            <tbody>$neFwRows</tbody>
          </table>
        </div>
      </details>
"@
}

$securityConfigSection = ''
if ($secCfg) {
    $scRows = if (@($secCfg.checks).Count -gt 0) {
        (@($secCfg.checks) | ForEach-Object {
            $cls = switch ([string]$_.status) { 'OK' { 'ok' } 'Warn' { 'warn' } 'Info' { 'muted' } default { 'muted' } }
            "<tr><td><strong>$(Esc $_.name)</strong></td><td><span class=`"$cls`" style=`"font-weight:600;`">$(Esc $_.status)</span></td><td>$(Esc $_.value)</td><td class=`"muted`">$(Esc $_.detail)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="4" class="muted">No checks recorded.</td></tr>' }

    $epRows = if ($secCfg.execution_policy -and @($secCfg.execution_policy).Count -gt 0) {
        (@($secCfg.execution_policy) | ForEach-Object {
            "<tr><td><strong>$(Esc $_.scope)</strong></td><td class=`"muted`">$(Esc $_.policy)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="2" class="muted">Unavailable</td></tr>' }

    $scNote = if ($secCfg.note) { Esc $secCfg.note } else { 'PowerShell execution policy is reported for informational purposes only and is not treated as a security boundary.' }
    $securityConfigSection = @"
      <div class="notice"><strong>Note:</strong> $scNote</div>
      <section class="kpis">
        <div class="kpi"><div class="k">OK</div><div class="v ok">$(Esc $secCfg.summary.ok_count)</div><div class="d">checks passed</div></div>
        <div class="kpi"><div class="k">Warnings</div><div class="v $(if([int]$secCfg.summary.warn_count -gt 0){'warn'}else{'ok'})">$(Esc $secCfg.summary.warn_count)</div><div class="d">review recommended</div></div>
        <div class="kpi"><div class="k">Info</div><div class="v">$(Esc $secCfg.summary.info_count)</div><div class="d">informational</div></div>
        <div class="kpi"><div class="k">Unavailable</div><div class="v">$(Esc $secCfg.summary.unavailable_count)</div><div class="d">admin / unsupported</div></div>
      </section>
      <h2>Windows Security Configuration ($(Esc $secCfg.summary.total_checks) checks)</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Check</th><th>Status</th><th>Value</th><th>Detail</th></tr></thead>
          <tbody>$scRows</tbody>
        </table>
      </div>
      <details>
        <summary style="cursor:pointer;padding:8px 0;font-size:0.78rem;font-weight:600;text-transform:uppercase;letter-spacing:0.06em;color:var(--muted);">PowerShell Execution Policy Scopes (Informational)</summary>
        <div class="card" style="padding:0;overflow:hidden;margin-top:6px;">
          <table class="mini">
            <thead><tr><th>Scope</th><th>Policy</th></tr></thead>
            <tbody>$epRows</tbody>
          </table>
        </div>
      </details>
"@
}

$persistSection = ''
if ($persistData) {
    $psFlagRows = if (@($persistData.flagged).Count -gt 0) {
        (@($persistData.flagged) | ForEach-Object {
            "<tr><td>$(Esc $_.source)</td><td><strong>$(Esc $_.name)</strong></td><td class=`"warn`">$(Esc $_.signature)</td><td class=`"fail`">$(Esc $_.flags)</td><td class=`"muted`" style=`"font-size:0.74rem;word-break:break-all;`">$(Esc $_.command)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="5" class="ok">No unsigned, missing, WMI, or unusual-path persistence items flagged.</td></tr>' }

    $psAll = @($persistData.run_entries) + @($persistData.startup_files) + @($persistData.scheduled_tasks) + @($persistData.auto_services) + @($persistData.wmi_entries)
    $psAllRows = if ($psAll.Count -gt 0) {
        ($psAll | Select-Object -First 150 | ForEach-Object {
            $sigCls = if ($_.signature -eq 'Valid') { 'ok' } elseif ($_.signature -in @('NotSigned', 'HashMismatch', 'NotTrusted', 'Missing')) { 'warn' } else { 'muted' }
            "<tr><td>$(Esc $_.source)</td><td><strong>$(Esc $_.name)</strong></td><td><span class=`"$sigCls`">$(Esc $_.signature)</span></td><td class=`"muted`" style=`"font-size:0.74rem;word-break:break-all;`">$(Esc $_.command)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="4" class="muted">None observed.</td></tr>' }

    $wl = $persistData.winlogon
    $wlHtml = if ($wl -and @($wl.anomalies).Count -gt 0) {
        (@($wl.anomalies) | ForEach-Object { "<li class=`"warn`">$(Esc $_)</li>" }) -join "`n"
    } else {
        "<li class=`"ok`">Shell=$(Esc $wl.shell) | Userinit=$(Esc $wl.userinit) (defaults intact)</li>"
    }

    $persistSection = @"
      <section class="kpis" style="grid-template-columns:repeat(5,minmax(0,1fr));">
        <div class="kpi"><div class="k">Flagged</div><div class="v $(if([int]$persistData.summary.flagged_count -gt 0){'warn'}else{'ok'})">$(Esc $persistData.summary.flagged_count)</div><div class="d">review recommended</div></div>
        <div class="kpi"><div class="k">Run / Startup</div><div class="v">$([int]$persistData.summary.run_entries_count + [int]$persistData.summary.startup_files_count)</div><div class="d">$(Esc $persistData.summary.run_entries_count) Run, $(Esc $persistData.summary.startup_files_count) folder</div></div>
        <div class="kpi"><div class="k">Tasks / Services</div><div class="v">$([int]$persistData.summary.scheduled_tasks + [int]$persistData.summary.auto_services)</div><div class="d">$(Esc $persistData.summary.scheduled_tasks) tasks, $(Esc $persistData.summary.auto_services) svcs</div></div>
        <div class="kpi"><div class="k">WMI Subs</div><div class="v $(if([int]$persistData.summary.wmi_subscriptions -gt 0){'warn'}else{'ok'})">$(Esc $persistData.summary.wmi_subscriptions)</div><div class="d">event consumers/filters</div></div>
        <div class="kpi"><div class="k">Signatures Checked</div><div class="v">$(Esc $persistData.summary.signatures_checked)</div><div class="d">Winlogon anom: $(Esc $persistData.summary.winlogon_anomalies)</div></div>
      </section>
      <h2>Flagged Persistence Items</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Source</th><th>Name</th><th>Signature</th><th>Flags</th><th>Command / Target</th></tr></thead>
          <tbody>$psFlagRows</tbody>
        </table>
      </div>
      <div class="card" style="margin-bottom:16px;"><div class="card-head"><h3>Winlogon Configuration</h3><span class="chip">$(Esc $persistData.summary.winlogon_anomalies) anomalies</span></div><ul class="clean">$wlHtml</ul></div>
      <details>
        <summary style="cursor:pointer;padding:8px 0;font-size:0.78rem;font-weight:600;text-transform:uppercase;letter-spacing:0.06em;color:var(--muted);">Full Persistence Inventory ($($psAll.Count) entries, showing up to 150)</summary>
        <div class="card" style="padding:0;overflow:hidden;margin-top:6px;">
          <table class="mini">
            <thead><tr><th>Source</th><th>Name</th><th>Signature</th><th>Command / Target</th></tr></thead>
            <tbody>$psAllRows</tbody>
          </table>
        </div>
      </details>
"@
}

$appHygSection = ''
if ($appHyg) {
    $ahFlagItems = @($appHyg.known_risks) + @($appHyg.remote_access) + @($appHyg.pups)
    $ahFlagRows = if ($ahFlagItems.Count -gt 0) {
        ($ahFlagItems | ForEach-Object {
            $cls = if ($_.category -in @('EOL', 'KnownCVE', 'PUP')) { 'warn' } else { 'muted' }
            "<tr><td><span class=`"$cls`" style=`"font-weight:600;`">$(Esc $_.category)</span></td><td><strong>$(Esc $_.name)</strong></td><td class=`"muted`">$(Esc $_.version)</td><td class=`"muted`">$(Esc $_.reason)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="4" class="ok">No remote access tools, PUPs, or EOL/known-risk apps flagged.</td></tr>' }

    $ahUnsRows = if (@($appHyg.unsigned_sensitive).Count -gt 0) {
        (@($appHyg.unsigned_sensitive) | ForEach-Object {
            "<tr><td>$(Esc $_.location)</td><td><strong>$(Esc $_.name)</strong></td><td class=`"warn`">$(Esc $_.signature)</td><td class=`"num`">$(Esc $_.size_mb) MB</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="4" class="ok">No unsigned executables found in top-level Temp/Downloads/Public.</td></tr>' }

    $ahExtRows = if (@($appHyg.extensions).Count -gt 0) {
        (@($appHyg.extensions) | ForEach-Object {
            "<tr><td>$(Esc $_.browser)</td><td class=`"muted`">$(Esc $_.profile)</td><td><strong>$(Esc $_.name)</strong></td><td class=`"muted`">$(Esc $_.version)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="4" class="muted">No Chromium extensions detected.</td></tr>' }

    $ahAppRows = if (@($appHyg.installed_apps).Count -gt 0) {
        (@($appHyg.installed_apps) | Select-Object -First 150 | ForEach-Object {
            "<tr><td><strong>$(Esc $_.name)</strong></td><td class=`"muted`">$(Esc $_.version)</td><td class=`"muted`">$(Esc $_.publisher)</td><td class=`"muted`">$(Esc $_.scope)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="4" class="muted">None found.</td></tr>' }

    $ahNote = if ($appHyg.note) { Esc $appHyg.note } else { 'Vulnerability checks use an offline heuristic and are NOT a complete live CVE database scan.' }
    $appHygSection = @"
      <div class="notice"><strong>Note:</strong> $ahNote</div>
      <section class="kpis" style="grid-template-columns:repeat(5,minmax(0,1fr));">
        <div class="kpi"><div class="k">Installed Apps</div><div class="v">$(Esc $appHyg.summary.installed_count)</div><div class="d">$(Esc $appHyg.outdated_status)</div></div>
        <div class="kpi"><div class="k">EOL / Known Risk</div><div class="v $(if([int]$appHyg.summary.risk_count -gt 0){'warn'}else{'ok'})">$(Esc $appHyg.summary.risk_count)</div><div class="d">offline heuristic</div></div>
        <div class="kpi"><div class="k">Remote Access</div><div class="v">$(Esc $appHyg.summary.remote_access)</div><div class="d">VPN / SSH / remote</div></div>
        <div class="kpi"><div class="k">PUPs</div><div class="v $(if([int]$appHyg.summary.pup_count -gt 0){'warn'}else{'ok'})">$(Esc $appHyg.summary.pup_count)</div><div class="d">flagged matches</div></div>
        <div class="kpi"><div class="k">Unsigned Sensitive</div><div class="v $(if([int]$appHyg.summary.unsigned_sensitive -gt 0){'warn'}else{'ok'})">$(Esc $appHyg.summary.unsigned_sensitive)</div><div class="d">$(Esc $appHyg.summary.extensions_count) browser ext(s)</div></div>
      </section>
      <h2>Flagged Applications (Known Risk / Remote Access / PUPs)</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Category</th><th>Application</th><th>Version</th><th>Reason</th></tr></thead>
          <tbody>$ahFlagRows</tbody>
        </table>
      </div>
      <h2>Unsigned Executables in Sensitive Locations</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Location</th><th>File</th><th>Signature</th><th class="num">Size</th></tr></thead>
          <tbody>$ahUnsRows</tbody>
        </table>
      </div>
      <details style="margin-bottom:16px;">
        <summary style="cursor:pointer;padding:8px 0;font-size:0.78rem;font-weight:600;text-transform:uppercase;letter-spacing:0.06em;color:var(--muted);">Browser Extensions ($(@($appHyg.extensions).Count))</summary>
        <div class="card" style="padding:0;overflow:hidden;margin-top:6px;">
          <table class="mini">
            <thead><tr><th>Browser</th><th>Profile</th><th>Name</th><th>Version</th></tr></thead>
            <tbody>$ahExtRows</tbody>
          </table>
        </div>
      </details>
      <details>
        <summary style="cursor:pointer;padding:8px 0;font-size:0.78rem;font-weight:600;text-transform:uppercase;letter-spacing:0.06em;color:var(--muted);">Installed Software Inventory ($(@($appHyg.installed_apps).Count), showing up to 150)</summary>
        <div class="card" style="padding:0;overflow:hidden;margin-top:6px;">
          <table class="mini">
            <thead><tr><th>Name</th><th>Version</th><th>Publisher</th><th>Scope</th></tr></thead>
            <tbody>$ahAppRows</tbody>
          </table>
        </div>
      </details>
"@
}

$secEvtSection = ''
if ($secEvt) {
    $seLogRows = if (@($secEvt.inspected_logs).Count -gt 0) {
        (@($secEvt.inspected_logs) | ForEach-Object {
            $cls = if ($_.status -eq 'Unavailable') { 'warn' } else { 'ok' }
            "<tr><td><strong>$(Esc $_.log_name)</strong></td><td><span class=`"$cls`">$(Esc $_.status)</span></td><td class=`"muted`">$(Esc $_.start_time) &rarr; $(Esc $_.end_time)</td><td class=`"num`">$(Esc $_.events_read)</td><td class=`"muted`">$(Esc $_.error)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="5" class="muted">No logs reported.</td></tr>' }

    $seCatRows = if (@($secEvt.categories).Count -gt 0) {
        (@($secEvt.categories) | ForEach-Object {
            $cls = switch ([string]$_.status) { 'OK' { 'ok' } 'Warn' { 'warn' } 'Unavailable' { 'warn' } default { 'muted' } }
            $cntTxt = if ($null -ne $_.count) { Esc "$($_.count)" } else { '&mdash;' }
            "<tr><td><strong>$(Esc $_.category)</strong></td><td><span class=`"$cls`" style=`"font-weight:600;`">$(Esc $_.status)</span></td><td class=`"num`">$cntTxt</td><td class=`"muted`">$(Esc $_.detail)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="4" class="muted">No categories.</td></tr>' }

    $seEvRows = if (@($secEvt.events).Count -gt 0) {
        (@($secEvt.events) | ForEach-Object {
            "<tr><td class=`"muted`">$(Esc $_.time)</td><td>$(Esc $_.log)</td><td class=`"num`">$(Esc $_.id)</td><td><strong>$(Esc $_.type)</strong></td><td class=`"muted`" style=`"font-size:0.74rem;`">$(Esc $_.detail)</td></tr>"
        }) -join "`n"
    } else { '<tr><td colspan="5" class="muted">No matching events captured in window.</td></tr>' }

    $secEvtSection = @"
      <div class="notice"><strong>Time Window:</strong> $(Esc $secEvt.start_time) &rarr; $(Esc $secEvt.end_time) ($(Esc $secEvt.days_back) days)</div>
      <section class="kpis">
        <div class="kpi"><div class="k">Logs Inspected</div><div class="v">$(Esc $secEvt.summary.logs_inspected)</div><div class="d">Security / Defender / FW</div></div>
        <div class="kpi"><div class="k">Warnings</div><div class="v $(if([int]$secEvt.summary.warn_count -gt 0){'warn'}else{'ok'})">$(Esc $secEvt.summary.warn_count)</div><div class="d">review recommended</div></div>
        <div class="kpi"><div class="k">Unavailable</div><div class="v $(if([int]$secEvt.summary.unavailable_count -gt 0){'warn'}else{'ok'})">$(Esc $secEvt.summary.unavailable_count)</div><div class="d">admin / disabled log</div></div>
        <div class="kpi"><div class="k">Events Captured</div><div class="v">$(Esc $secEvt.summary.events_captured)</div><div class="d">bounded sample</div></div>
      </section>
      <h2>Event Categories</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Category</th><th>Status</th><th class="num">Count</th><th>Detail</th></tr></thead>
          <tbody>$seCatRows</tbody>
        </table>
      </div>
      <h2>Inspected Event Logs &amp; Time Ranges</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Log</th><th>Status</th><th>Time Range</th><th class="num">Read</th><th>Note / Error</th></tr></thead>
          <tbody>$seLogRows</tbody>
        </table>
      </div>
      <details>
        <summary style="cursor:pointer;padding:8px 0;font-size:0.78rem;font-weight:600;text-transform:uppercase;letter-spacing:0.06em;color:var(--muted);">Captured Events ($(@($secEvt.events).Count), up to 100)</summary>
        <div class="card" style="padding:0;overflow:hidden;margin-top:6px;">
          <table class="mini">
            <thead><tr><th>Time</th><th>Log</th><th class="num">ID</th><th>Type</th><th>Detail</th></tr></thead>
            <tbody>$seEvRows</tbody>
          </table>
        </div>
      </details>
"@
}

$compareSection = ''
if ($historySnapshots.Count -gt 0) {
    $cmpRowsSb = New-Object Text.StringBuilder
    $metricDefs = @(
        @{ Label = 'Health Score';         Key = 'health_score';            Unit = 'pts'; Better = 'higher' }
        @{ Label = 'Free RAM';             Key = 'free_ram_mb';             Unit = 'MB';  Better = 'higher' }
        @{ Label = 'Memory Commit';        Key = 'commit_pct';              Unit = '%';   Better = 'lower'  }
        @{ Label = 'Idle CPU Avg';         Key = 'idle_cpu_avg_pct';        Unit = '%';   Better = 'lower'  }
        @{ Label = 'Idle CPU Peak';        Key = 'idle_cpu_peak_pct';       Unit = '%';   Better = 'lower'  }
        @{ Label = 'Free C: Space';        Key = 'c_free_gb';               Unit = 'GB';  Better = 'higher' }
        @{ Label = 'Free C: %';            Key = 'c_free_pct';              Unit = '%';   Better = 'higher' }
        @{ Label = 'Boot Time';            Key = 'boot_time_s';             Unit = 's';   Better = 'lower'  }
        @{ Label = 'Post-Boot Time';       Key = 'post_boot_s';             Unit = 's';   Better = 'lower'  }
        @{ Label = 'App Crashes';          Key = 'app_crashes';             Unit = '';    Better = 'lower'  }
        @{ Label = 'Unexpected Shutdowns'; Key = 'unexpected_shutdowns';    Unit = '';    Better = 'lower'  }
        @{ Label = 'WHEA Errors';          Key = 'whea_errors';             Unit = '';    Better = 'lower'  }
        @{ Label = 'Battery Capacity';     Key = 'battery_full_charge_mwh'; Unit = 'mWh'; Better = 'higher' }
    )

    if ($historySnapshots.Count -ge 2) {
        $prevSnap = $historySnapshots[$historySnapshots.Count - 2]
        $currSnap = $historySnapshots[$historySnapshots.Count - 1]
        $prevLbl = try { ([datetime]$prevSnap.timestamp).ToString('yyyy-MM-dd HH:mm') } catch { Esc ([string]$prevSnap.timestamp) }
        $currLbl = try { ([datetime]$currSnap.timestamp).ToString('yyyy-MM-dd HH:mm') } catch { Esc ([string]$currSnap.timestamp) }
        [void]$cmpRowsSb.AppendLine((Format-DiffTableHtml $prevSnap $currSnap 'Latest vs. Previous Run' "$(Esc $prevSnap.kind) ($prevLbl) &rarr; $(Esc $currSnap.kind) ($currLbl)" $metricDefs))

        # Dedicated "Last Debloat Impact" section when a prior debloat-before snapshot exists
        $lastDebloatBefore = @($historySnapshots | Where-Object { [string]$_.kind -eq 'debloat-before' -and $_.snapshot_id -ne $currSnap.snapshot_id }) | Select-Object -Last 1
        if ($lastDebloatBefore -and $lastDebloatBefore.snapshot_id -ne $prevSnap.snapshot_id) {
            $dbLbl = try { ([datetime]$lastDebloatBefore.timestamp).ToString('yyyy-MM-dd HH:mm') } catch { Esc ([string]$lastDebloatBefore.timestamp) }
            [void]$cmpRowsSb.AppendLine((Format-DiffTableHtml $lastDebloatBefore $currSnap 'Last Debloat Impact' "debloat-before ($dbLbl) &rarr; $(Esc $currSnap.kind) ($currLbl)" $metricDefs))
        }

        # State diffs: startup items, automatic services, and hardware/PnP errors
        $pStart = @(Get-SnapStateArr $prevSnap 'startup_items' | ForEach-Object { [string]$_ })
        $cStart = @(Get-SnapStateArr $currSnap 'startup_items' | ForEach-Object { [string]$_ })
        $pSvc   = @(Get-SnapStateArr $prevSnap 'auto_services' | ForEach-Object { [string]$_ })
        $cSvc   = @(Get-SnapStateArr $currSnap 'auto_services' | ForEach-Object { [string]$_ })
        $pErr   = @(Get-SnapStateArr $prevSnap 'error_devices' | ForEach-Object { [string]$_ })
        $cErr   = @(Get-SnapStateArr $currSnap 'error_devices' | ForEach-Object { [string]$_ })

        $hasStatePair = ($pStart.Count -gt 0 -or $cStart.Count -gt 0 -or $pSvc.Count -gt 0 -or $cSvc.Count -gt 0 -or $pErr.Count -gt 0 -or $cErr.Count -gt 0)
        if ($hasStatePair) {
            $startAdded   = @($cStart | Where-Object { $pStart -notcontains $_ })
            $startRemoved = @($pStart | Where-Object { $cStart -notcontains $_ })
            $svcAdded     = @($cSvc   | Where-Object { $pSvc   -notcontains $_ })
            $svcRemoved   = @($pSvc   | Where-Object { $cSvc   -notcontains $_ })
            $errNew       = @($cErr   | Where-Object { $pErr   -notcontains $_ })
            $errResolved  = @($pErr   | Where-Object { $cErr   -notcontains $_ })

            $fmtList = {
                param($arr, $cls, $prefix)
                if (@($arr).Count -eq 0) { return '<li class="muted">None</li>' }
                return (@($arr | ForEach-Object { "<li class=`"$cls`">$prefix $(Esc $_)</li>" }) -join "`n")
            }

            $wheaPrev = if ($prevSnap.metrics.PSObject.Properties['whea_errors']) { $prevSnap.metrics.whea_errors } else { $null }
            $wheaCurr = if ($currSnap.metrics.PSObject.Properties['whea_errors']) { $currSnap.metrics.whea_errors } else { $null }
            $wheaWarnHtml = if ($null -ne $wheaPrev -and $null -ne $wheaCurr -and [int]$wheaCurr -gt [int]$wheaPrev) {
                "<div class=`"notice`"><strong class=`"fail`">New WHEA hardware errors detected:</strong> $wheaPrev &rarr; $wheaCurr</div>"
            } else { '' }

            [void]$cmpRowsSb.AppendLine(@"
      <h2>Startup, Service &amp; Hardware Changes <span>$(Esc $prevLbl) &rarr; $(Esc $currLbl)</span></h2>
      $wheaWarnHtml
      <div class="grid-3" style="margin-bottom:16px;">
        <div class="card">
          <div class="card-head"><h3>Startup Items</h3><span class="chip">+$($startAdded.Count) / -$($startRemoved.Count)</span></div>
          <ul class="clean">$(& $fmtList $startAdded 'warn' '+')
$(& $fmtList $startRemoved 'ok' '-')</ul>
        </div>
        <div class="card">
          <div class="card-head"><h3>Auto Services</h3><span class="chip">+$($svcAdded.Count) / -$($svcRemoved.Count)</span></div>
          <ul class="clean">$(& $fmtList $svcAdded 'warn' '+')
$(& $fmtList $svcRemoved 'ok' '-')</ul>
        </div>
        <div class="card">
          <div class="card-head"><h3>Hardware / PnP Errors</h3><span class="chip">+$($errNew.Count) / -$($errResolved.Count)</span></div>
          <ul class="clean">$(& $fmtList $errNew 'fail' '+')
$(& $fmtList $errResolved 'ok' '-')</ul>
        </div>
      </div>
"@)
        }
    } else {
        [void]$cmpRowsSb.AppendLine('<div class="notice"><strong>Baseline saved.</strong> Run another audit or debloat later to see side-by-side deltas here.</div>')
    }

    # Recurring problems across all saved snapshots
    $recMap = @{}
    $latestSnap = $historySnapshots[$historySnapshots.Count - 1]
    $latestKeys = @(Get-SnapStateArr $latestSnap 'findings' | ForEach-Object { [string]$_.key })
    foreach ($sn in $historySnapshots) {
        $fList = Get-SnapStateArr $sn 'findings'
        $tsStr = try { ([datetime]$sn.timestamp).ToString('yyyy-MM-dd') } catch { [string]$sn.timestamp }
        $seenInRun = @{}
        foreach ($fi in $fList) {
            $fk = [string]$fi.key
            if (-not $fk -or $seenInRun.ContainsKey($fk)) { continue }
            $seenInRun[$fk] = $true
            if (-not $recMap.ContainsKey($fk)) {
                $recMap[$fk] = @{ title = [string]$fi.title; category = [string]$fi.category; severity = [string]$fi.severity; count = 0; first = $tsStr; last = $tsStr }
            }
            $recMap[$fk].count++
            $recMap[$fk].last = $tsStr
            if ($fi.severity) { $recMap[$fk].severity = [string]$fi.severity }
        }
    }
    $recurring = @($recMap.Values | Where-Object { $_.count -ge 2 } | Sort-Object @{ Expression = 'count'; Descending = $true }, 'title')
    if ($recurring.Count -gt 0) {
        $recRows = New-Object Text.StringBuilder
        foreach ($r in $recurring) {
            $isAct = $latestKeys -contains ("{0}|{1}" -f $r.category.Trim().ToLowerInvariant(), $r.title.Trim().ToLowerInvariant())
            $stHtml = if ($isAct) { '<span class="warn" style="font-weight:600;">Active</span>' } else { '<span class="ok">Resolved</span>' }
            $sevCls = switch ($r.severity) { 'high' { 'fail' } 'medium' { 'warn' } default { 'muted' } }
            [void]$recRows.AppendLine("<tr><td><span class=`"$sevCls`" style=`"font-weight:600;`">$(Esc (([string]$r.severity).ToUpper()))</span></td><td><strong>$(Esc $r.title)</strong></td><td class=`"muted`">$(Esc $r.category)</td><td class=`"num`">$($r.count) / $($historySnapshots.Count)</td><td class=`"muted`">$(Esc $r.first) &rarr; $(Esc $r.last)</td><td>$stHtml</td></tr>")
        }
        [void]$cmpRowsSb.AppendLine(@"
      <h2>Recurring Problems <span>Seen in 2+ saved audits</span></h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Severity</th><th>Finding</th><th>Category</th><th class="num">Seen</th><th>Span</th><th>Status</th></tr></thead>
          <tbody>
$($recRows.ToString())
          </tbody>
        </table>
      </div>
"@)
    }

    $histRows = New-Object Text.StringBuilder
    $revSnaps = @($historySnapshots)
    [array]::Reverse($revSnaps)
    foreach ($sn in $revSnaps) {
        $sm = $sn.metrics
        $tsStr = try { ([datetime]$sn.timestamp).ToString('yyyy-MM-dd HH:mm') } catch { [string]$sn.timestamp }
        $kindCls = switch ([string]$sn.kind) {
            'debloat-after'  { 'ok' }
            'debloat-before' { 'warn' }
            default          { 'muted' }
        }
        $scVal   = if ($null -ne $sm.health_score)     { Esc "$($sm.health_score)" } else { '&mdash;' }
        $ramVal  = if ($null -ne $sm.free_ram_mb)      { Esc "$($sm.free_ram_mb) MB" } else { '&mdash;' }
        $comVal  = if ($null -ne $sm.commit_pct)       { Esc "$($sm.commit_pct)%" } else { '&mdash;' }
        $cpuVal  = if ($null -ne $sm.idle_cpu_avg_pct) { Esc "$($sm.idle_cpu_avg_pct)%" } else { '&mdash;' }
        $diskVal = if ($null -ne $sm.c_free_gb)        { Esc "$($sm.c_free_gb) GB" } else { '&mdash;' }
        $bootVal = if ($null -ne $sm.boot_time_s)      { Esc "$($sm.boot_time_s)s" } else { '&mdash;' }
        $crVal   = if ($null -ne $sm.app_crashes)      { Esc "$($sm.app_crashes)" } else { '&mdash;' }
        $rpProp  = $sn.PSObject.Properties['report_path']
        $rpHtml  = if ($rpProp -and $rpProp.Value) {
            $rawRp = [string]$rpProp.Value
            $parsedUri = $null
            if ([Uri]::TryCreate($rawRp, [UriKind]::Absolute, [ref]$parsedUri)) {
                if ($parsedUri.Scheme -eq 'file') {
                    "<a href=`"$(Esc $parsedUri.AbsoluteUri)`" style=`"color:var(--accent);text-decoration:none;`">View</a>"
                } else {
                    '<span class="muted">Blocked URI</span>'
                }
            } else {
                $safeFileUri = 'file:///' + [Uri]::EscapeUriString(($rawRp -replace '\\', '/'))
                "<a href=`"$(Esc $safeFileUri)`" style=`"color:var(--accent);text-decoration:none;`">View</a>"
            }
        } else { '<span class="muted">&mdash;</span>' }
        [void]$histRows.AppendLine("<tr><td>$(Esc $tsStr)</td><td><span class=`"$kindCls`" style=`"font-weight:600;`">$(Esc $sn.kind)</span></td><td class=`"num`">$scVal</td><td class=`"num`">$ramVal</td><td class=`"num`">$comVal</td><td class=`"num`">$cpuVal</td><td class=`"num`">$diskVal</td><td class=`"num`">$bootVal</td><td class=`"num`">$crVal</td><td class=`"num`">$rpHtml</td></tr>")
    }

    $compareSection = @"
$($cmpRowsSb.ToString())
      <h2>Run History ($($historySnapshots.Count) saved snapshots)</h2>
      <div class="card" style="padding:0;overflow:hidden;">
        <table class="mini">
          <thead><tr><th>Date</th><th>Snapshot</th><th class="num">Score</th><th class="num">Free RAM</th><th class="num">Commit</th><th class="num">Idle CPU</th><th class="num">C: Free</th><th class="num">Boot</th><th class="num">Crashes</th><th class="num">Report</th></tr></thead>
          <tbody>
$($histRows.ToString())
          </tbody>
        </table>
      </div>
"@
}

$html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>$titleLabel</title>
<style>
  :root {
    --bg:#0b1120; --surface:#111a2e; --card:#152036; --card-alt:#0f182a; --border:#25334d;
    --text:#e6edf7; --muted:#8fa2bd; --accent:#38bdf8; --ok:#22c55e; --warn:#f59e0b; --fail:#ef4444;
    --shadow:0 1px 2px rgba(0,0,0,0.28), 0 8px 24px rgba(0,0,0,0.2);
  }
  @media (prefers-color-scheme: light) {
    :root {
      --bg:#f4f7fb; --surface:#eef2f7; --card:#ffffff; --card-alt:#f8fafc; --border:#dfe6f0;
      --text:#0f172a; --muted:#5c6d84; --accent:#0284c7; --ok:#16a34a; --warn:#d97706; --fail:#dc2626;
      --shadow:0 1px 2px rgba(15,23,42,0.05), 0 8px 24px rgba(15,23,42,0.05);
    }
  }
  * { box-sizing:border-box; }
  body { margin:0; padding:24px 24px 36px; font-family:system-ui,-apple-system,Segoe UI,sans-serif; background:var(--bg); color:var(--text); line-height:1.45; -webkit-font-smoothing:antialiased; }
  .wrap { max-width:1080px; margin:0 auto; }
  header { display:flex; justify-content:space-between; align-items:center; gap:16px; margin-bottom:16px; }
  h1 { margin:0; font-size:1.35rem; font-weight:600; letter-spacing:-0.02em; }
  .sub { color:var(--muted); font-size:0.82rem; margin-top:2px; }
  .notice { margin:14px 0; padding:9px 14px; border-radius:8px; border:1px solid var(--border); background:var(--card); font-size:0.8rem; color:var(--muted); }
  .notice strong { color:var(--text); }
  .tabs { display:flex; flex-wrap:wrap; }
  .tab-radio { display:none; }
  .tab-lbl { padding:8px 14px; font-size:0.82rem; font-weight:500; color:var(--muted); cursor:pointer; border-bottom:2px solid transparent; margin-right:4px; user-select:none; }
  .tab-lbl:hover { color:var(--text); }
  .tab-bar-line { width:100%; height:1px; background:var(--border); margin-bottom:16px; }
  .tab-panel { display:none; width:100%; }
  #tab-overview:checked ~ label[for="tab-overview"],
  #tab-perf:checked ~ label[for="tab-perf"],
  #tab-findings:checked ~ label[for="tab-findings"],
  #tab-sysnet:checked ~ label[for="tab-sysnet"],
  #tab-security:checked ~ label[for="tab-security"],
  #tab-compare:checked ~ label[for="tab-compare"] { color:var(--accent); border-bottom-color:var(--accent); font-weight:600; background:rgba(56,189,248,0.07); border-radius:6px 6px 0 0; }
  #tab-overview:checked ~ #panel-overview,
  #tab-perf:checked ~ #panel-perf,
  #tab-findings:checked ~ #panel-findings,
  #tab-sysnet:checked ~ #panel-sysnet,
  #tab-security:checked ~ #panel-security,
  #tab-compare:checked ~ #panel-compare { display:block; }
  .ov-grid { display:grid; grid-template-columns:1fr 1fr; gap:14px; align-items:stretch; }
  .ov-grid > div { display:flex; flex-direction:column; }
  .ov-grid > div > .card { flex:1; }
  .ov-grid > .card, .grid-3 > .card, .cols > .card { display:flex; flex-direction:column; height:100%; }
  .ov-list { margin:0; padding:0; list-style:none; }
  .ov-list li { display:flex; gap:10px; align-items:flex-start; padding:9px 0; border-bottom:1px solid var(--border); font-size:0.84rem; }
  .ov-list li:last-child { border-bottom:none; padding-bottom:0; }
  h2 { margin:24px 0 10px; font-size:0.74rem; font-weight:600; text-transform:uppercase; letter-spacing:0.06em; color:var(--muted); display:flex; justify-content:space-between; align-items:center; gap:12px; }
  h2 span { color:var(--muted); font-size:0.75rem; text-transform:none; letter-spacing:0; font-weight:400; }
  .banner { margin:18px 0 0; padding:11px 16px; border-radius:10px; border:1px solid var(--border); background:var(--card); font-size:0.86rem; color:var(--muted); }
  .banner strong { color:var(--text); }
  .kpis { display:grid; grid-template-columns:repeat(auto-fit,minmax(160px,1fr)); gap:14px; align-items:stretch; margin-bottom:14px; }
  .kpi { background:var(--card); border:1px solid var(--border); border-radius:10px; padding:16px 18px; }
  .kpi .k { color:var(--muted); font-size:0.74rem; font-weight:500; }
  .kpi .v { font-size:1.45rem; font-weight:600; letter-spacing:-0.02em; margin:6px 0 2px; font-variant-numeric:tabular-nums; color:var(--text); }
  .kpi:first-child .v { color:var(--accent); }
  .kpi .d { font-size:0.8rem; color:var(--ok); font-weight:500; }
  .chart-wrap { margin-bottom:14px; }
  .chart-svg { width:100%; height:72px; display:block; background:var(--card-alt); border:1px solid var(--border); border-radius:8px; }
  .chart-axis { display:flex; justify-content:space-between; font-size:0.72rem; color:var(--muted); margin-top:5px; font-variant-numeric:tabular-nums; }
  .v-bars { display:flex; align-items:flex-end; gap:14px; margin-top:14px; padding-top:14px; border-top:1px solid var(--border); }
  .v-bar-col { flex:1; min-width:0; display:flex; flex-direction:column; align-items:center; gap:6px; }
  .v-bar-val { font-size:0.78rem; font-weight:600; font-variant-numeric:tabular-nums; }
  .v-bar-track { width:100%; max-width:56px; height:96px; background:var(--surface); border-radius:6px; display:flex; align-items:flex-end; overflow:hidden; }
  .v-bar-fill { width:100%; background:var(--accent); border-radius:6px 6px 0 0; min-height:4px; }
  .v-bar-lbl { font-size:0.7rem; color:var(--muted); text-align:center; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; max-width:100%; font-variant-numeric:tabular-nums; }
  .h-bars { display:flex; flex-direction:column; gap:8px; margin-top:12px; padding-top:12px; border-top:1px solid var(--border); }
  .h-bar-row { display:grid; grid-template-columns:130px 1fr 56px; gap:12px; align-items:center; font-size:0.8rem; }
  .h-bar-lbl { color:var(--muted); white-space:nowrap; overflow:hidden; text-overflow:ellipsis; font-variant-numeric:tabular-nums; }
  .h-bar-track { height:7px; background:var(--surface); border-radius:999px; overflow:hidden; }
  .h-bar-fill { height:100%; background:var(--accent); border-radius:999px; }
  .h-bar-fill.h-bar-warn { background:var(--warn); }
  .h-bar-fill.h-bar-fail { background:var(--fail); }
  .h-bar-val { text-align:right; font-weight:600; font-variant-numeric:tabular-nums; }
  .stack { display:flex; flex-direction:column; gap:14px; }
  .metrics-row { display:grid; grid-template-columns:repeat(auto-fit,minmax(130px,1fr)); gap:12px 20px; padding-top:12px; border-top:1px solid var(--border); }
  .metrics-6 { grid-template-columns:repeat(6,minmax(0,1fr)); }
  .mr span { display:block; font-size:0.72rem; color:var(--muted); }
  .mr strong { display:block; margin-top:2px; font-size:0.95rem; font-weight:600; font-variant-numeric:tabular-nums; word-break:break-word; }
  .mr strong.warn { color:var(--warn); }
  .mr strong.fail { color:var(--fail); }
  .grid-2 { display:grid; grid-template-columns:repeat(2,minmax(0,1fr)); gap:14px; align-items:stretch; }
  .grid-3 { display:grid; grid-template-columns:repeat(3,minmax(0,1fr)); gap:14px; align-items:stretch; }
  .cols { display:grid; grid-template-columns:repeat(2,minmax(0,1fr)); gap:14px; align-items:stretch; }
  .card { background:var(--card); border:1px solid var(--border); border-radius:10px; padding:18px 20px; }
  .card-head { display:flex; justify-content:space-between; align-items:center; gap:10px; margin-bottom:14px; }
  .card h3 { margin:0; font-size:0.88rem; font-weight:600; color:var(--text); }
  .chip { display:inline-block; padding:2px 8px; border-radius:6px; font-size:0.72rem; font-weight:500; background:rgba(148,163,184,0.12); color:var(--muted); white-space:nowrap; }
  .bar-wrap { margin-bottom:14px; }
  .bar-head { display:flex; justify-content:space-between; font-size:0.8rem; color:var(--muted); margin-bottom:6px; font-variant-numeric:tabular-nums; }
  .bar-head strong { color:var(--text); font-weight:600; }
  .bar { height:6px; background:var(--surface); border-radius:999px; overflow:hidden; }
  .bar-fill { height:100%; border-radius:999px; }
  .bar-ok { background:var(--ok); }
  .bar-warn { background:var(--warn); }
  .bar-fail { background:var(--fail); }
  .kv-grid { display:grid; grid-template-columns:repeat(2,minmax(0,1fr)); gap:8px; }
  .kv { background:var(--card-alt); border:1px solid var(--border); border-radius:8px; padding:9px 12px; }
  .kv-span { grid-column:1 / -1; }
  .kv span { display:block; font-size:0.72rem; color:var(--muted); }
  .kv strong { display:block; margin-top:2px; font-size:0.86rem; font-weight:600; font-variant-numeric:tabular-nums; word-break:break-word; }
  .stat-grid { display:grid; grid-template-columns:repeat(3,minmax(0,1fr)); gap:8px; }
  .stat { background:var(--card-alt); border:1px solid var(--border); border-radius:8px; padding:12px 10px; text-align:center; }
  .stat .sv { font-size:1.3rem; font-weight:600; font-variant-numeric:tabular-nums; }
  .stat .sv.warn { color:var(--warn); }
  .stat .sv.fail { color:var(--fail); }
  .stat .sk { font-size:0.72rem; color:var(--muted); margin-top:2px; }
  .card-foot { margin-top:12px; font-size:0.76rem; color:var(--muted); }
  .empty { color:var(--muted); font-size:0.86rem; padding:4px 0; }
  .sub-details { margin-top:14px; border:1px solid var(--border); border-radius:8px; overflow:hidden; background:var(--card-alt); }
  .sub-details summary { cursor:pointer; list-style:none; padding:9px 12px; font-size:0.8rem; font-weight:500; color:var(--muted); display:flex; align-items:center; gap:7px; }
  .sub-details summary::-webkit-details-marker { display:none; }
  .sub-details summary:hover { color:var(--text); }
  .sub-details[open] .chev { transform:rotate(90deg); color:var(--text); }
  table.mini { width:100%; border-collapse:collapse; font-size:0.8rem; border-top:1px solid var(--border); }
  table.mini th, table.mini td { padding:7px 12px; border-bottom:1px solid var(--border); text-align:left; font-variant-numeric:tabular-nums; }
  table.mini tr:last-child td { border-bottom:none; }
  table.mini th { color:var(--accent); font-size:0.7rem; font-weight:600; text-transform:uppercase; letter-spacing:0.05em; background:rgba(56,189,248,0.06); }
  .finding-group { margin-bottom:18px; }
  .group-title { font-size:0.84rem; font-weight:600; margin-bottom:8px; display:flex; align-items:center; gap:8px; }
  .finding { background:var(--card); border:1px solid var(--border); border-radius:10px; padding:14px 16px; margin-bottom:10px; }
  .finding-head { display:flex; align-items:center; gap:10px; margin-bottom:10px; }
  .finding-title { font-weight:600; font-size:0.9rem; }
  .sev-pill { display:inline-block; padding:2px 7px; border-radius:5px; font-size:0.68rem; font-weight:600; letter-spacing:0.04em; }
  .sev-pill-high { background:rgba(239,68,68,0.14); color:var(--fail); }
  .sev-pill-medium { background:rgba(245,158,11,0.14); color:var(--warn); }
  .sev-pill-low { background:rgba(148,163,184,0.14); color:var(--muted); }
  .finding-meta { display:grid; grid-template-columns:repeat(2,minmax(0,1fr)); gap:12px; background:var(--card-alt); border:1px solid var(--border); border-radius:8px; padding:10px 12px; }
  .finding-meta p { margin:3px 0 0; font-size:0.83rem; color:var(--text); }
  .meta-label { display:block; font-size:0.7rem; font-weight:500; color:var(--muted); }
  ul.clean { margin:0; padding-left:18px; font-size:0.86rem; }
  ul.clean li { margin:6px 0; }
  .tbl { background:var(--card); border:1px solid var(--border); border-radius:10px; overflow:hidden; font-size:0.88rem; }
  .tbl-head, .row summary { display:grid; grid-template-columns:1.5fr 1fr 1fr 1fr; gap:12px; padding:11px 16px; align-items:center; }
  .tbl-head { color:var(--muted); font-size:0.72rem; font-weight:500; border-bottom:1px solid var(--border); background:var(--card-alt); }
  .row { border-bottom:1px solid var(--border); }
  .row:last-child { border-bottom:none; }
  .row summary { list-style:none; cursor:pointer; user-select:none; }
  .row summary::-webkit-details-marker { display:none; }
  .row summary:hover { background:rgba(148,163,184,0.05); }
  .metric { display:flex; align-items:center; gap:8px; font-weight:500; }
  .chev { display:inline-block; color:var(--muted); font-size:0.75rem; transition:transform 0.16s ease; }
  .row[open] .chev { transform:rotate(90deg); color:var(--text); }
  .detail { padding:10px 16px 14px 34px; background:var(--card-alt); border-top:1px solid var(--border); color:var(--muted); font-size:0.84rem; }
  .num { text-align:right; font-variant-numeric:tabular-nums; }
  .fail { color:var(--fail); font-weight:600; }
  .warn { color:var(--warn); font-weight:600; }
  .ok { color:var(--ok); font-weight:600; }
  .muted { color:var(--muted); }
  .pill { display:inline-block; padding:4px 10px; border-radius:6px; font-size:0.75rem; font-weight:500; white-space:nowrap; border:1px solid var(--border); }
  .pill-ok { background:rgba(34,197,94,0.12); color:var(--ok); border-color:rgba(34,197,94,0.25); }
  .pill-warn { background:rgba(245,158,11,0.12); color:var(--warn); border-color:rgba(245,158,11,0.25); }
  ul { margin:0; padding-left:18px; font-size:0.88rem; }
  li { margin:6px 0; }
  code { font-family:inherit; background:rgba(148,163,184,0.12); padding:1px 6px; border-radius:4px; font-size:0.92em; font-weight:500; }
  .steps { display:flex; flex-wrap:wrap; gap:8px; }
  .step { background:var(--card); border:1px solid var(--border); border-radius:6px; padding:5px 10px; font-size:0.78rem; font-weight:500; display:flex; align-items:center; gap:7px; }
  .dot { width:8px; height:8px; border-radius:50%; background:var(--ok); }
  .dot-skip { background:var(--muted); }
  .dot-warn { background:var(--warn); }
  .dot-fail { background:var(--fail); }
  .dot-pend { background:var(--accent); }
  footer { margin-top:42px; padding-top:16px; border-top:1px solid var(--border); color:var(--muted); font-size:0.78rem; display:flex; justify-content:space-between; }
  @media (max-width: 820px) {
    .kpis, .grid-2, .grid-3, .cols, .finding-meta, .metrics-6 { grid-template-columns:repeat(2,minmax(0,1fr)); }
    header { flex-direction:column; }
  }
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

  $(if ($ap) {
      $ovFindingsRows = if (@($ap.findings).Count -gt 0) {
          (@($ap.findings) | Select-Object -First 8 | ForEach-Object {
              $sc = switch ($_.severity) { 'high' { 'fail' } 'medium' { 'warn' } default { 'muted' } }
              "<tr><td><span class=`"$sc`" style=`"font-weight:600;`">$(Esc (([string]$_.severity).ToUpper()))</span></td><td><strong>$(Esc $_.title)</strong></td><td class=`"muted`">$(Esc $_.category)</td></tr>"
          }) -join "`n"
      } else { '<tr><td colspan="3" class="muted">No issues flagged.</td></tr>' }
      $ovCpu = if ($hm) { "$($hm.idle_cpu.avg_cpu_pct)% avg / $($hm.idle_cpu.peak_cpu_pct)% peak" } else { 'N/A' }
      $ovRam = if ($hm) { "$($hm.memory.commit_pct)% ($($hm.memory.available_mb) MB free)" } else { 'N/A' }
      $ovBoot = if ($hm -and $hm.boot -and $null -ne $hm.boot.latest_boot_s) { "$($hm.boot.latest_boot_s)s (main $($hm.boot.main_path_s)s)" } else { 'N/A' }
      $ovCrashes = if ($hm) { "$($hm.reliability.application_crashes) in $($hm.reliability.days_back)d" } else { 'N/A' }
      $ovBat = if ($hm -and $hm.battery -and $hm.battery.present) { "$($hm.battery.charge_pct)% ($($hm.battery.status))" } else { 'AC / Desktop' }
      $ovCpuTemp = if ($hm -and $hm.thermals -and $null -ne $hm.thermals.cpu_temp_c) { "$($hm.thermals.cpu_temp_c) &deg;C" } else { 'N/A' }
      $ovGpuTemp = if ($hm -and $hm.thermals -and $null -ne $hm.thermals.gpu_temp_c) { "$($hm.thermals.gpu_temp_c) &deg;C" } else { 'N/A' }
      $ovDiskPct = [math]::Min(100, [math]::Max(0, 100 - [double]$ap.c_free_pct))
      $hasSysNet = [bool]($storageDiagSection -or $netDiagSection)
      $hasSecurity = [bool]($securityConfigSection -or $networkExposureSection -or $persistSection -or $appHygSection -or $secEvtSection)
      $secFlags = 0
      if ($ne -and $ne.summary) { $secFlags += [int]$ne.summary.flagged_count }
      if ($secCfg -and $secCfg.summary) { $secFlags += [int]$secCfg.summary.warn_count }
      if ($persistData -and $persistData.summary) { $secFlags += [int]$persistData.summary.flagged_count }
      if ($appHyg -and $appHyg.summary) { $secFlags += [int]$appHyg.summary.risk_count + [int]$appHyg.summary.pup_count }
      if ($secEvt -and $secEvt.summary) { $secFlags += [int]$secEvt.summary.warn_count }
      $secLabel = if ($secFlags -gt 0) { "Security ($secFlags)" } else { 'Security' }
      $ovDebloatExtra = if ($isCombined) {
          "`n$beforeAfterSection`n$highlightsSection`n$notesSection`n$stepsSection"
      } else { '' }
      @"
  <div class="tabs">
    <input class="tab-radio" type="radio" name="tab" id="tab-overview" checked>
    <label class="tab-lbl" for="tab-overview">Overview</label>
    <input class="tab-radio" type="radio" name="tab" id="tab-perf">
    <label class="tab-lbl" for="tab-perf">Performance</label>
    <input class="tab-radio" type="radio" name="tab" id="tab-findings">
    <label class="tab-lbl" for="tab-findings">Findings ($(@($ap.findings).Count))</label>$(if ($hasSysNet) { "`n    <input class=`"tab-radio`" type=`"radio`" name=`"tab`" id=`"tab-sysnet`">`n    <label class=`"tab-lbl`" for=`"tab-sysnet`">System &amp; Network</label>" } else { '' })$(if ($hasSecurity) { "`n    <input class=`"tab-radio`" type=`"radio`" name=`"tab`" id=`"tab-security`">`n    <label class=`"tab-lbl`" for=`"tab-security`">$secLabel</label>" } else { '' })$(if ($compareSection) { "`n    <input class=`"tab-radio`" type=`"radio`" name=`"tab`" id=`"tab-compare`">`n    <label class=`"tab-lbl`" for=`"tab-compare`">Compare ($($historySnapshots.Count))</label>" } else { '' })
    <div class="tab-bar-line"></div>

    <div class="tab-panel" id="panel-overview">
      <section class="kpis">
$kpisHtml
      </section>
      <div class="ov-grid">
        <div>
          <h2>Key Findings</h2>
          <div class="card" style="padding:0;overflow:hidden;">
            <table class="mini">
              <thead><tr><th>Severity</th><th>Finding</th><th>Category</th></tr></thead>
              <tbody>$ovFindingsRows</tbody>
            </table>
          </div>
        </div>
        <div>
          <h2>System Snapshot</h2>
          <div class="card" style="padding:0;overflow:hidden;">
            <table class="mini">
              <thead><tr><th>Metric</th><th class="num">Value</th></tr></thead>
              <tbody>
                <tr><td><strong>Disk C: Used</strong></td><td class="num">$([math]::Round($ovDiskPct,1))% ($(Esc $ap.c_free_gb) GB free)</td></tr>
                <tr><td><strong>Memory Commit</strong></td><td class="num">$ovRam</td></tr>
                <tr><td><strong>Idle CPU</strong></td><td class="num">$ovCpu</td></tr>
                <tr><td><strong>CPU Temp</strong></td><td class="num">$ovCpuTemp</td></tr>
                <tr><td><strong>GPU Temp</strong></td><td class="num">$ovGpuTemp</td></tr>
                <tr><td><strong>Boot Time</strong></td><td class="num">$ovBoot</td></tr>
                <tr><td><strong>App Crashes</strong></td><td class="num">$ovCrashes</td></tr>
                <tr><td><strong>Battery</strong></td><td class="num">$ovBat</td></tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>

      <h2>Audit Coverage</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Check</th><th>Status</th><th>Detail</th></tr></thead>
          <tbody>$(if ($ap.coverage -and @($ap.coverage).Count -gt 0) {
              (@($ap.coverage) | ForEach-Object {
                  $sc = switch ($_.status) { 'Passed' { 'ok' } 'Warning' { 'warn' } 'Failed' { 'fail' } default { 'muted' } }
                  "<tr><td><strong>$(Esc $_.check)</strong></td><td><span class=`"$sc`">$(Esc $_.status)</span></td><td class=`"muted`">$(Esc $_.detail)</td></tr>"
              }) -join "`n"
          } else { '<tr><td colspan="3" class="muted">No coverage data</td></tr>' })</tbody>
        </table>
      </div>

      <h2>Health Score Breakdown</h2>
      <div class="card" style="padding:0;overflow:hidden;margin-bottom:16px;">
        <table class="mini">
          <thead><tr><th>Category</th><th>Reason</th><th>Severity</th><th>Type</th><th class="num">Points</th></tr></thead>
          <tbody>$(if ($ap.score_deductions -and @($ap.score_deductions).Count -gt 0) {
              (@($ap.score_deductions) | ForEach-Object {
                  "<tr><td><strong>$(Esc $_.category)</strong></td><td>$(Esc $_.reason)</td><td class=`"muted`">$(Esc $_.severity)</td><td class=`"muted`">$(Esc $_.temporal)</td><td class=`"num warn`">$(Esc $_.points)</td></tr>"
              }) -join "`n"
          } else { '<tr><td colspan="5" class="muted">No deductions (100/100)</td></tr>' })</tbody>
        </table>
      </div>

      <h2>Posture Summary</h2>
      <div class="grid-3">
        <div class="card"><div class="card-head"><h3>Hardware Bottlenecks</h3><span class="chip">$(@($ap.bottlenecks).Count)</span></div><ul class="clean">$(if(@($ap.bottlenecks).Count -gt 0){(@($ap.bottlenecks)|ForEach-Object{"<li>$(Esc $_)</li>"})-join"`n"}else{'<li class="muted">None detected</li>'})</ul></div>
        <div class="card"><div class="card-head"><h3>Warnings</h3><span class="chip">$(@($ap.warnings).Count)</span></div><ul class="clean">$(if(@($ap.warnings).Count -gt 0){(@($ap.warnings)|ForEach-Object{"<li>$(Esc $_)</li>"})-join"`n"}else{'<li class="muted">None</li>'})</ul></div>
        <div class="card"><div class="card-head"><h3>Unavailable Metrics</h3><span class="chip">$(@($ap.unavailable_metrics).Count)</span></div><ul class="clean">$(if($ap.unavailable_metrics -and @($ap.unavailable_metrics).Count -gt 0){(@($ap.unavailable_metrics)|ForEach-Object{"<li>$(Esc $_)</li>"})-join"`n"}else{'<li class="muted">None</li>'})</ul></div>
      </div>$ovDebloatExtra
    </div>

    <div class="tab-panel" id="panel-perf">
$healthMetricsSection
    </div>

    <div class="tab-panel" id="panel-findings">
$auditFindingsSection
    </div>$(if ($hasSysNet) { @"

    <div class="tab-panel" id="panel-sysnet">
$storageDiagSection
$netDiagSection
    </div>
"@ } else { '' })$(if ($hasSecurity) { @"

    <div class="tab-panel" id="panel-security">
$securityConfigSection
$networkExposureSection
$persistSection
$appHygSection
$secEvtSection
    </div>
"@ } else { '' })$(if ($compareSection) { @"

    <div class="tab-panel" id="panel-compare">
$compareSection
    </div>
"@ } else { '' })
  </div>
"@
  } else {
      $allCleanRows = if ($m -and @($m.plan.targets).Count -gt 0) {
          (@($m.plan.targets) | ForEach-Object { "<tr><td>$(Esc $_)</td></tr>" }) -join "`n"
      } else { '<tr><td class="muted">None</td></tr>' }
      $allKeptRows = if ($m -and @($m.plan.keep).Count -gt 0) {
          (@($m.plan.keep) | ForEach-Object { "<tr><td>$(Esc $_)</td></tr>" }) -join "`n"
      } else { '<tr><td class="muted">None</td></tr>' }
      @"
  <section class="kpis">
$kpisHtml
  </section>
$beforeAfterSection
  <div class="ov-grid">
    <div>
      <h2>Removed &amp; Cleaned</h2>
      <div class="card" style="padding:0;overflow:hidden;"><table class="mini"><thead><tr><th>Target</th></tr></thead><tbody>$allCleanRows</tbody></table></div>
    </div>
    <div>
      <h2>Kept</h2>
      <div class="card" style="padding:0;overflow:hidden;"><table class="mini"><thead><tr><th>Preserved</th></tr></thead><tbody>$allKeptRows</tbody></table></div>
    </div>
  </div>
$healthMetricsSection
$compareSection
$notesSection
$stepsSection
"@
  })

  <footer>
    <span>winspect</span>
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
