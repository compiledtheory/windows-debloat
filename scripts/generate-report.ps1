#Requires -Version 5.1
<#
.SYNOPSIS
    Generates a standalone, self-contained HTML summary report from a windows-debloat run manifest.
.DESCRIPTION
    Reads a completed (or in-progress) run manifest JSON created by manage-manifest.ps1
    and renders a clean, printable HTML report showing Before/After metrics, health score
    improvement, per-step execution status, approved plan targets & exclusions, and notes.
.EXAMPLE
    .\generate-report.ps1 -ManifestPath .\runs\MY-LAPTOP_20261225_113000.json
.EXAMPLE
    .\generate-report.ps1 -ManifestPath .\runs\MY-LAPTOP_20261225_113000.json -OutPath "$env:USERPROFILE\Desktop\DebloatReport.html"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ManifestPath,

    [string]$OutPath
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
if (-not (Test-Path -LiteralPath $ManifestPath)) {
    throw "Manifest not found: $ManifestPath"
}

$m = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
if (-not $OutPath) {
    $OutPath = [IO.Path]::ChangeExtension($ManifestPath, $null).TrimEnd('.') + '_report.html'
}

function Esc($s) {
    if ($null -eq $s) { return '' }
    return [System.Net.WebUtility]::HtmlEncode([string]$s)
}

function Format-Delta($before, $after, $unit) {
    if ($null -eq $before -or $null -eq $after) { return '&mdash;' }
    $d = [math]::Round(([double]$after - [double]$before), 2)
    $sign = if ($d -gt 0) { '+' } else { '' }
    return "${sign}${d} $unit"
}

$hostName = if ($m.machine_id -and $m.machine_id.hostname) { $m.machine_id.hostname } elseif ($m.hostname) { $m.hostname } else { $m.target }
$biosUuid = if ($m.machine_id -and $m.machine_id.bios_uuid) { $m.machine_id.bios_uuid } else { 'N/A' }

$hsBefore  = $m.metrics.before.health_score
$hsAfter   = $m.metrics.after.health_score
$ramBefore = $m.metrics.before.free_ram_mb
$ramAfter  = $m.metrics.after.free_ram_mb
$cBefore   = $m.metrics.before.c_free_gb
$cAfter    = $m.metrics.after.c_free_gb

$doneCount  = @($m.steps.PSObject.Properties | Where-Object { $_.Value -eq 'done' }).Count
$totalSteps = @($m.steps.PSObject.Properties).Count

$stepRows = New-Object Text.StringBuilder
foreach ($prop in $m.steps.PSObject.Properties) {
    $name = $prop.Name
    $st   = [string]$prop.Value
    $badgeClass = switch ($st) {
        'done'        { 'badge-done' }
        'skipped'     { 'badge-skip' }
        'failed'      { 'badge-fail' }
        'interrupted' { 'badge-warn' }
        'in_progress' { 'badge-warn' }
        default       { 'badge-pend' }
    }
    $attempts = '&mdash;'; $finished = '&mdash;'; $err = ''
    if ($m.PSObject.Properties['step_details'] -and $m.step_details -and $m.step_details.PSObject.Properties[$name]) {
        $d = $m.step_details.$name
        if ($d.attempts)    { $attempts = [string]$d.attempts }
        if ($d.finished_at) { $finished = Esc $d.finished_at }
        if ($d.error)       { $err = Esc $d.error }
    }
    [void]$stepRows.AppendLine("<tr><td><code>$(Esc $name)</code></td><td><span class=`"badge $badgeClass`">$(Esc $st)</span></td><td>$attempts</td><td>$finished</td><td>$err</td></tr>")
}

$switchesHtml = if (@($m.plan.switches).Count -gt 0) {
    (@($m.plan.switches) | ForEach-Object { "<code>$(Esc $_)</code>" }) -join ' '
} else { '<span class="muted">None recorded</span>' }

$targetsHtml = if (@($m.plan.targets).Count -gt 0) {
    (@($m.plan.targets) | ForEach-Object { "<li>$(Esc $_)</li>" }) -join "`n"
} else { '<li class="muted">None recorded</li>' }

$keepHtml = if (@($m.plan.keep).Count -gt 0) {
    (@($m.plan.keep) | ForEach-Object { "<li>$(Esc $_)</li>" }) -join "`n"
} else { '<li class="muted">None recorded</li>' }

$notesHtml = if (@($m.notes).Count -gt 0) {
    (@($m.notes) | ForEach-Object { "<li>$(Esc $_)</li>" }) -join "`n"
} else { '<li class="muted">No additional notes.</li>' }

$planHash = if ($m.plan.PSObject.Properties['plan_sha256'] -and $m.plan.plan_sha256) {
    $h = [string]$m.plan.plan_sha256
    if ($h.Length -gt 16) { $h.Substring(0,16) + '&hellip;' } else { $h }
} else { 'N/A' }

$html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Windows Debloat Report &mdash; $(Esc $hostName)</title>
<style>
  :root { --bg:#0f172a; --card:#1e293b; --border:#334155; --text:#e2e8f0; --muted:#94a3b8; --accent:#38bdf8; --ok:#22c55e; --warn:#f59e0b; --fail:#ef4444; }
  @media (prefers-color-scheme: light) {
    :root { --bg:#f8fafc; --card:#ffffff; --border:#e2e8f0; --text:#0f172a; --muted:#64748b; --accent:#0284c7; --ok:#16a34a; --warn:#d97706; --fail:#dc2626; }
  }
  * { box-sizing:border-box; }
  body { margin:0; padding:32px 20px; font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif; background:var(--bg); color:var(--text); line-height:1.5; }
  .wrap { max-width:980px; margin:0 auto; }
  header { display:flex; flex-wrap:wrap; justify-content:space-between; align-items:flex-end; gap:12px; border-bottom:1px solid var(--border); padding-bottom:16px; margin-bottom:24px; }
  h1 { margin:0; font-size:1.6rem; }
  h2 { margin:28px 0 12px; font-size:1.15rem; color:var(--accent); }
  .meta { color:var(--muted); font-size:0.88rem; }
  .grid { display:grid; grid-template-columns:repeat(auto-fit,minmax(200px,1fr)); gap:14px; margin-bottom:24px; }
  .card { background:var(--card); border:1px solid var(--border); border-radius:10px; padding:16px; }
  .card .label { color:var(--muted); font-size:0.8rem; text-transform:uppercase; letter-spacing:.04em; }
  .card .val { font-size:1.45rem; font-weight:700; margin:6px 0 2px; }
  .card .delta { font-size:0.9rem; color:var(--ok); font-weight:600; }
  table { width:100%; border-collapse:collapse; background:var(--card); border:1px solid var(--border); border-radius:10px; overflow:hidden; font-size:0.92rem; }
  th, td { padding:10px 12px; text-align:left; border-bottom:1px solid var(--border); }
  th { color:var(--muted); font-weight:600; font-size:0.82rem; text-transform:uppercase; }
  tr:last-child td { border-bottom:none; }
  code { background:rgba(148,163,184,0.15); padding:2px 6px; border-radius:4px; font-size:0.86em; }
  .badge { display:inline-block; padding:2px 8px; border-radius:999px; font-size:0.78rem; font-weight:600; }
  .badge-done { background:rgba(34,197,94,0.18); color:var(--ok); }
  .badge-skip { background:rgba(148,163,184,0.18); color:var(--muted); }
  .badge-warn { background:rgba(245,158,11,0.18); color:var(--warn); }
  .badge-fail { background:rgba(239,68,68,0.18); color:var(--fail); }
  .badge-pend { background:rgba(56,189,248,0.15); color:var(--accent); }
  .two-col { display:grid; grid-template-columns:repeat(auto-fit,minmax(280px,1fr)); gap:16px; }
  ul { margin:8px 0 0; padding-left:20px; }
  li { margin:4px 0; }
  .muted { color:var(--muted); }
  footer { margin-top:32px; padding-top:14px; border-top:1px solid var(--border); color:var(--muted); font-size:0.82rem; display:flex; justify-content:space-between; flex-wrap:wrap; gap:8px; }
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div>
      <h1>Windows Debloat Report &mdash; $(Esc $hostName)</h1>
      <div class="meta">Run ID: <code>$(Esc $m.run_id)</code> &bull; Mode: <code>$(Esc $m.mode)</code> &bull; Target: <code>$(Esc $m.target)</code> &bull; UUID: <code>$(Esc $biosUuid)</code></div>
    </div>
    <div><span class="badge $(if($m.status -eq 'completed'){'badge-done'}else{'badge-warn'})">$(Esc $m.status)</span></div>
  </header>

  <section class="grid">
    <div class="card">
      <div class="label">Health Score</div>
      <div class="val">$(if($null -ne $hsBefore){$hsBefore}else{'?'}) &rarr; $(if($null -ne $hsAfter){$hsAfter}else{'?'}) / 100</div>
      <div class="delta">$(Format-Delta $hsBefore $hsAfter 'pts')</div>
    </div>
    <div class="card">
      <div class="label">Free RAM</div>
      <div class="val">$(if($null -ne $ramBefore){"$ramBefore MB"}else{'?'}) &rarr; $(if($null -ne $ramAfter){"$ramAfter MB"}else{'?'})</div>
      <div class="delta">$(Format-Delta $ramBefore $ramAfter 'MB')</div>
    </div>
    <div class="card">
      <div class="label">Free C: Disk Space</div>
      <div class="val">$(if($null -ne $cBefore){"$cBefore GB"}else{'?'}) &rarr; $(if($null -ne $cAfter){"$cAfter GB"}else{'?'})</div>
      <div class="delta">$(Format-Delta $cBefore $cAfter 'GB')</div>
    </div>
    <div class="card">
      <div class="label">Steps Completed</div>
      <div class="val">$doneCount / $totalSteps</div>
      <div class="delta">Plan Hash: <code>$planHash</code></div>
    </div>
  </section>

  <h2>Execution Steps</h2>
  <table>
    <thead><tr><th>Step</th><th>Status</th><th>Attempts</th><th>Finished At</th><th>Notes / Error</th></tr></thead>
    <tbody>
$($stepRows.ToString())
    </tbody>
  </table>

  <h2>Approved Plan &amp; Preserved Items</h2>
  <div class="card" style="margin-bottom:14px;">
    <div class="label">Switches Applied</div>
    <div style="margin-top:8px;">$switchesHtml</div>
  </div>
  <div class="two-col">
    <div class="card">
      <div class="label">Targets Cleaned / Disabled</div>
      <ul>$targetsHtml</ul>
    </div>
    <div class="card">
      <div class="label">Explicitly Preserved</div>
      <ul>$keepHtml</ul>
    </div>
  </div>

  <h2>Session Notes &amp; Follow-Ups</h2>
  <div class="card">
    <ul>$notesHtml</ul>
  </div>

  <footer>
    <span>Generated by <strong>windows-debloat</strong> on $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')</span>
    <span>Created: $(Esc $m.created_at) &bull; Updated: $(Esc $m.updated_at)</span>
  </footer>
</div>
</body>
</html>
"@

[IO.File]::WriteAllText($OutPath, $html, (New-Object Text.UTF8Encoding($false)))
Write-Output "REPORT_GENERATED: $OutPath"
