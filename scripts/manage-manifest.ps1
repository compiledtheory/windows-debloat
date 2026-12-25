#Requires -Version 5.1
<#
.SYNOPSIS
    Creates, lists, inspects, and updates windows-debloat run manifests.
.DESCRIPTION
    Persists per-machine debloat run state in runs/<target>_<run_id>.json so
    a session can be resumed after a reboot or interrupted SSH connection.
.EXAMPLE
    .\manage-manifest.ps1 -Action list
.EXAMPLE
    .\manage-manifest.ps1 -Action new -Mode local -Target $env:COMPUTERNAME
.EXAMPLE
    .\manage-manifest.ps1 -Action update -ManifestPath .\runs\KRAJEWSKI_20261225_113000.json -Step audit_system -StepStatus done -Note "48/100 initial score"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('list','new','show','update')]
    [string]$Action,

    [ValidateSet('local','remote')]
    [string]$Mode = 'local',

    [string]$Target = $env:COMPUTERNAME,
    [string]$RunsDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'runs'),
    [string]$ManifestPath,
    [string]$Step,
    [ValidateSet('pending','in_progress','done','skipped')]
    [string]$StepStatus = 'done',
    [ValidateSet('in_progress','completed')]
    [string]$RunStatus,
    [string]$Note,
    [switch]$ApprovePlan,
    [string[]]$PlanSwitches
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
New-Item -Path $RunsDir -ItemType Directory -Force | Out-Null

switch ($Action) {
    'list' {
        $files = Get-ChildItem -Path $RunsDir -Filter '*.json' -File | Sort-Object LastWriteTime -Descending
        if (-not $files) {
            Write-Output "No existing run manifests found in $RunsDir."
            break
        }
        $files | ForEach-Object {
            $m = Get-Content $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            $done = @($m.steps.PSObject.Properties | Where-Object { $_.Value -eq 'done' }).Count
            $total = @($m.steps.PSObject.Properties).Count
            [PSCustomObject]@{
                RunId    = $m.run_id
                Mode     = $m.mode
                Target   = $m.target
                Status   = $m.status
                Progress = "$done/$total"
                Updated  = $m.updated_at
                File     = $_.FullName
            }
        } | Format-Table -AutoSize | Out-String -Width 250
    }

    'new' {
        $runId = Get-Date -Format 'yyyyMMdd_HHmmss'
        $safeTarget = ($Target -replace '[^a-zA-Z0-9._-]', '_')
        $path = Join-Path $RunsDir "${safeTarget}_${runId}.json"
        $now = (Get-Date).ToString('o')
        $sshState = if ($Mode -eq 'local') { 'skipped' } else { 'pending' }

        $manifest = [ordered]@{
            run_id     = $runId
            mode       = $Mode
            target     = $Target
            status     = 'in_progress'
            created_at = $now
            updated_at = $now
            plan       = [ordered]@{
                approved  = $false
                plan_file = (Join-Path $RunsDir "${safeTarget}_${runId}_plan.md")
                switches  = @()
                targets   = @()
                keep      = @()
            }
            steps      = [ordered]@{
                openssh_setup         = $sshState
                audit_system          = 'pending'
                audit_extended        = 'pending'
                audit_disk_space      = 'pending'
                audit_drivers         = 'pending'
                diagnose_disk         = 'pending'
                create_plan           = 'pending'
                backup_state          = 'pending'
                backup_browsers       = 'pending'
                cleanup_tier1_pups    = 'pending'
                cleanup_tier2_oem     = 'pending'
                cleanup_tier3_uwp     = 'pending'
                throttle_defender_hdd = 'pending'
                verify_health         = 'pending'
            }
            metrics    = [ordered]@{
                before = [ordered]@{ free_ram_mb = $null; c_free_gb = $null; health_score = $null }
                after  = [ordered]@{ free_ram_mb = $null; c_free_gb = $null; health_score = $null }
            }
            notes      = @()
        }

        $manifest | ConvertTo-Json -Depth 5 | Out-File -FilePath $path -Encoding UTF8
        Write-Output "CREATED_MANIFEST: $path"
    }

    'show' {
        if (-not $ManifestPath -or -not (Test-Path $ManifestPath)) {
            throw "Manifest not found: $ManifestPath"
        }
        Get-Content $ManifestPath -Raw -Encoding UTF8
    }

    'update' {
        if (-not $ManifestPath -or -not (Test-Path $ManifestPath)) {
            throw "Manifest not found: $ManifestPath"
        }
        $m = Get-Content $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($Step) {
            if ($null -eq $m.steps.PSObject.Properties[$Step]) {
                $m.steps | Add-Member -NotePropertyName $Step -NotePropertyValue $StepStatus
            } else {
                $m.steps.$Step = $StepStatus
            }
        }
        if ($RunStatus) { $m.status = $RunStatus }
        if ($ApprovePlan) { $m.plan.approved = $true }
        if ($PlanSwitches) { $m.plan.switches = @($PlanSwitches) }
        if ($Note) { $m.notes = @($m.notes) + "[$((Get-Date).ToString('HH:mm:ss'))] $Note" }
        $m.updated_at = (Get-Date).ToString('o')
        $m | ConvertTo-Json -Depth 5 | Out-File -FilePath $ManifestPath -Encoding UTF8
        Write-Output "UPDATED_MANIFEST: $ManifestPath ($Step=$StepStatus)"
    }
}
