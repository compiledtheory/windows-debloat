# Report default path collision safety tests
$reportPath = Join-Path $ScriptsDir 'generate-report.ps1'
Import-ScriptFunctions -Path $reportPath -Names @('Get-UniqueReportPath')

$repDir = Join-Path $TmpRoot 'windows-debloat-reports'
New-Item -Path $repDir -ItemType Directory -Force | Out-Null

$p1 = Get-UniqueReportPath -Directory $repDir -BaseName 'PC_1'
Set-Content -LiteralPath $p1 -Value 'existing' -Encoding UTF8
$p2 = Get-UniqueReportPath -Directory $repDir -BaseName 'PC_1'
Assert-True ($p1 -ne $p2 -and $p2 -like '*PC_1_report_2.html') 'Report: Collision-safe naming avoids overwrite'
