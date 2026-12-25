#Requires -Version 5.1
<#
.SYNOPSIS
    Creates, lists, inspects, verifies, resumes, and atomically updates windows-debloat run manifests.
.DESCRIPTION
    Persists per-machine debloat run state in runs/<target>_<run_id>.json with:
    - Per-operation states (pending, in_progress, done, failed, skipped, interrupted) + step_details
    - Atomic JSON writes (temp file + atomic replace) so crashes/reboots never corrupt state
    - Interrupted-operation detection on resume (flags stale in_progress steps)
    - Idempotent step updates
    - Approved-plan SHA-256 integrity validation (detects edits to plan file or switches after approval)
    - Machine-identity guard (hostname + BIOS UUID) to prevent resuming against the wrong PC
.EXAMPLE
    .\manage-manifest.ps1 -Action list
.EXAMPLE
    .\manage-manifest.ps1 -Action new -Mode local -Target $env:COMPUTERNAME
.EXAMPLE
    .\manage-manifest.ps1 -Action resume -ManifestPath .\runs\LAPTOP_20261225.json
.EXAMPLE
    .\manage-manifest.ps1 -Action verify -ManifestPath .\runs\LAPTOP_20261225.json -MachineUuid "<uuid>"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('list','new','show','update','verify','resume')]
    [string]$Action,

    [ValidateSet('local','remote')]
    [string]$Mode = 'local',

    [string]$Target = $env:COMPUTERNAME,
    [string]$Hostname,
    [string]$MachineUuid,
    [string]$UserSid,
    [string]$RunsDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'runs'),
    [string]$ManifestPath,
    [string]$Step,
    [ValidateSet('pending','in_progress','done','failed','skipped','interrupted')]
    [string]$StepStatus = 'done',
    [string]$ErrorMessage,
    [ValidateSet('in_progress','completed','failed')]
    [string]$RunStatus,
    [string]$Note,
    [switch]$ApprovePlan,
    [string[]]$PlanSwitches,
    [string[]]$PlanTargets,
    [string[]]$PlanKeep,
    [Nullable[int]]$BeforeFreeRamMb,
    [Nullable[double]]$BeforeCFreeGb,
    [Nullable[int]]$BeforeHealthScore,
    [Nullable[int]]$AfterFreeRamMb,
    [Nullable[double]]$AfterCFreeGb,
    [Nullable[int]]$AfterHealthScore
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Resolve-FsPath([string]$Path) {
    if (-not $Path) { return $Path }
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

$RunsDir = Resolve-FsPath $RunsDir
if ($ManifestPath) {
    $ManifestPath = Resolve-FsPath $ManifestPath
}
New-Item -Path $RunsDir -ItemType Directory -Force | Out-Null

function Get-LocalMachineIdentity {
    $uuid = $null
    try { $uuid = (Get-CimInstance Win32_ComputerSystemProduct -ErrorAction Stop).UUID } catch {}
    $sid = $null
    try { $sid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value } catch {}
    return [ordered]@{
        hostname  = $env:COMPUTERNAME
        bios_uuid = $uuid
        user_sid  = $sid
    }
}

function Write-ManifestAtomic($Obj, $Path) {
    $resolved = Resolve-FsPath $Path
    $parent = Split-Path -Parent $resolved
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -Path $parent -ItemType Directory -Force | Out-Null
    }
    $json = $Obj | ConvertTo-Json -Depth 6
    $tmp  = "$resolved.tmp.$PID"
    $bak  = "$resolved.bak"
    try {
        [IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $resolved) {
            [IO.File]::Replace($tmp, $resolved, $bak)
            if (Test-Path -LiteralPath $bak) { Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue }
        } else {
            [IO.File]::Move($tmp, $resolved)
        }
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        throw
    }
}

function Get-PlanSha256($Manifest) {
    $planContent = ''
    if ($Manifest.plan.plan_file) {
        $resolvedPlan = Resolve-FsPath $Manifest.plan.plan_file
        if (Test-Path -LiteralPath $resolvedPlan) {
            $planContent = [IO.File]::ReadAllText($resolvedPlan, [Text.Encoding]::UTF8)
        }
    }
    $canonical = [ordered]@{
        switches = @($Manifest.plan.switches)
        targets  = @($Manifest.plan.targets)
        keep     = @($Manifest.plan.keep)
        content  = $planContent
    } | ConvertTo-Json -Depth 4 -Compress
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($canonical)
        $hash  = $sha.ComputeHash($bytes)
        return ([BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Assert-MachineMatch($Manifest) {
    if (-not $Manifest.machine_id) { return }
    $expectedHost = $Manifest.machine_id.hostname
    $expectedUuid = $Manifest.machine_id.bios_uuid

    $actualHost = $Hostname
    $actualUuid = $MachineUuid
    if ($Manifest.mode -eq 'local' -and -not $actualHost -and -not $actualUuid) {
        $loc = Get-LocalMachineIdentity
        $actualHost = $loc.hostname
        $actualUuid = $loc.bios_uuid
    }

    if ($expectedUuid -and $actualUuid -and ($expectedUuid -ine $actualUuid)) {
        throw "MACHINE_MISMATCH: Manifest belongs to UUID '$expectedUuid' ($expectedHost), but current target reports UUID '$actualUuid' ($actualHost). Refusing to resume against the wrong machine."
    }
    if ($expectedHost -and $actualHost -and ($expectedHost -ine $actualHost)) {
        throw "MACHINE_MISMATCH: Manifest belongs to host '$expectedHost', but current target reports host '$actualHost'. Refusing to resume against the wrong machine."
    }
}

function Assert-PlanIntegrity($Manifest) {
    if (-not $Manifest.plan.approved) { return }
    if (-not $Manifest.plan.plan_sha256) { return }
    $currentHash = Get-PlanSha256 $Manifest
    if ($currentHash -ine $Manifest.plan.plan_sha256) {
        throw "PLAN_INTEGRITY_FAILED: Approved plan hash mismatch (expected $($Manifest.plan.plan_sha256), got $currentHash). Re-review and re-approve the plan before continuing."
    }
}

function Initialize-StepDetail($Manifest, $StepName) {
    if (-not $Manifest.PSObject.Properties['step_details']) {
        $Manifest | Add-Member -NotePropertyName 'step_details' -NotePropertyValue ([PSCustomObject]@{})
    }
    if (-not $Manifest.step_details.PSObject.Properties[$StepName]) {
        $Manifest.step_details | Add-Member -NotePropertyName $StepName -NotePropertyValue ([PSCustomObject]@{
            status      = 'pending'
            attempts    = 0
            started_at  = $null
            finished_at = $null
            error       = $null
        })
    }
    return $Manifest.step_details.$StepName
}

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
            $interrupted = @($m.steps.PSObject.Properties | Where-Object { $_.Value -in @('in_progress','interrupted','failed') }).Count
            [PSCustomObject]@{
                RunId       = $m.run_id
                Mode        = $m.mode
                Target      = $m.target
                Host        = if ($m.machine_id) { $m.machine_id.hostname } else { '' }
                Status      = $m.status
                Progress    = "$done/$total"
                Alerts      = $interrupted
                Updated     = $m.updated_at
                File        = $_.FullName
            }
        } | Format-Table -AutoSize | Out-String -Width 280
    }

    'new' {
        $runId = Get-Date -Format 'yyyyMMdd_HHmmss'
        $safeTarget = ($Target -replace '[^a-zA-Z0-9._-]', '_')
        $path = Join-Path $RunsDir "${safeTarget}_${runId}.json"
        $now = (Get-Date).ToString('o')
        $sshState = if ($Mode -eq 'local') { 'skipped' } else { 'pending' }

        $machId = if ($Mode -eq 'local') {
            Get-LocalMachineIdentity
        } else {
            [ordered]@{
                hostname  = $Hostname
                bios_uuid = $MachineUuid
                user_sid  = $UserSid
            }
        }

        $manifest = [ordered]@{
            run_id       = $runId
            mode         = $Mode
            target       = $Target
            machine_id   = $machId
            status       = 'in_progress'
            created_at   = $now
            updated_at   = $now
            plan         = [ordered]@{
                approved    = $false
                plan_file   = (Join-Path $RunsDir "${safeTarget}_${runId}_plan.md")
                plan_sha256 = $null
                switches    = @()
                targets     = @()
                keep        = @()
            }
            steps        = [ordered]@{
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
            step_details = [ordered]@{}
            metrics      = [ordered]@{
                before = [ordered]@{ free_ram_mb = $null; c_free_gb = $null; health_score = $null; boot_time_s = $null }
                after  = [ordered]@{ free_ram_mb = $null; c_free_gb = $null; health_score = $null; boot_time_s = $null }
            }
            notes        = @()
        }

        Write-ManifestAtomic $manifest $path
        Write-Output "CREATED_MANIFEST: $path"
    }

    'show' {
        if (-not $ManifestPath -or -not (Test-Path -LiteralPath $ManifestPath)) {
            throw "Manifest not found: $ManifestPath"
        }
        Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8
    }

    'verify' {
        if (-not $ManifestPath -or -not (Test-Path -LiteralPath $ManifestPath)) {
            throw "Manifest not found: $ManifestPath"
        }
        $m = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-MachineMatch $m
        Assert-PlanIntegrity $m
        $stale = @($m.steps.PSObject.Properties | Where-Object { $_.Value -eq 'in_progress' } | Select-Object -ExpandProperty Name)
        $failed = @($m.steps.PSObject.Properties | Where-Object { $_.Value -eq 'failed' } | Select-Object -ExpandProperty Name)
        Write-Output ("VERIFY_OK: {0} | Approved={1} | InProgress={2} | Failed={3}" -f $ManifestPath, $m.plan.approved, ($stale -join ','), ($failed -join ','))
    }

    'resume' {
        if (-not $ManifestPath -or -not (Test-Path -LiteralPath $ManifestPath)) {
            throw "Manifest not found: $ManifestPath"
        }
        $m = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-MachineMatch $m
        Assert-PlanIntegrity $m

        $now = (Get-Date).ToString('o')
        $interrupted = New-Object System.Collections.Generic.List[string]
        foreach ($prop in $m.steps.PSObject.Properties) {
            if ($prop.Value -eq 'in_progress') {
                $prop.Value = 'interrupted'
                $det = Initialize-StepDetail $m $prop.Name
                $det.status = 'interrupted'
                $det.error  = 'Detected in_progress across session/reboot boundary'
                [void]$interrupted.Add($prop.Name)
            }
        }
        if ($interrupted.Count -gt 0) {
            $m.notes = @($m.notes) + "[$((Get-Date).ToString('HH:mm:ss'))] Interrupted step(s) detected on resume: $($interrupted -join ', ')"
            $m.updated_at = $now
            Write-ManifestAtomic $m $ManifestPath
        }
        $pending = @($m.steps.PSObject.Properties | Where-Object { $_.Value -in @('interrupted','failed','pending') } | Select-Object -ExpandProperty Name)
        Write-Output ("RESUME_READY: {0} | Host={1} | PlanApproved={2}" -f $ManifestPath, $m.machine_id.hostname, $m.plan.approved)
        if ($interrupted.Count -gt 0) { Write-Output ("INTERRUPTED_STEPS: {0}" -f ($interrupted -join ', ')) }
        Write-Output ("REMAINING_STEPS: {0}" -f ($pending -join ', '))
    }

    'update' {
        if (-not $ManifestPath -or -not (Test-Path -LiteralPath $ManifestPath)) {
            throw "Manifest not found: $ManifestPath"
        }
        $m = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-MachineMatch $m
        if (-not $ApprovePlan) { Assert-PlanIntegrity $m }

        $now = (Get-Date).ToString('o')

        # Record machine_id if discovered during audit (e.g., Remote Mode after Step 2)
        if ($Hostname -or $MachineUuid -or $UserSid) {
            if (-not $m.PSObject.Properties['machine_id']) {
                $m | Add-Member -NotePropertyName 'machine_id' -NotePropertyValue ([PSCustomObject]@{ hostname=$null; bios_uuid=$null; user_sid=$null })
            }
            if ($Hostname -and -not $m.machine_id.hostname) { $m.machine_id.hostname = $Hostname }
            if ($MachineUuid -and -not $m.machine_id.bios_uuid) { $m.machine_id.bios_uuid = $MachineUuid }
            if ($UserSid -and -not $m.machine_id.user_sid) { $m.machine_id.user_sid = $UserSid }
        }

        if ($Step) {
            $prevState = if ($m.steps.PSObject.Properties[$Step]) { $m.steps.$Step } else { $null }
            # Idempotency guard: re-marking an already-done step as done preserves original completion timestamp
            if ($prevState -eq 'done' -and $StepStatus -eq 'done') {
                Write-Output "IDEMPOTENT_SKIP: $Step is already done."
            } else {
                if ($null -eq $m.steps.PSObject.Properties[$Step]) {
                    $m.steps | Add-Member -NotePropertyName $Step -NotePropertyValue $StepStatus
                } else {
                    $m.steps.$Step = $StepStatus
                }
                $det = Initialize-StepDetail $m $Step
                $det.status = $StepStatus
                if ($StepStatus -eq 'in_progress') {
                    $det.attempts = [int]$det.attempts + 1
                    $det.started_at = $now
                    $det.error = $null
                } elseif ($StepStatus -in @('done','failed','skipped','interrupted')) {
                    $det.finished_at = $now
                    if ($ErrorMessage) { $det.error = $ErrorMessage }
                }
            }
        }
        if ($PlanSwitches -or $PlanTargets -or $PlanKeep) {
            if ($m.plan.approved -and -not $ApprovePlan) {
                throw "PLAN_APPROVAL_INVALIDATED: Modifying plan switches/targets/keep on an approved plan requires re-approval (pass -ApprovePlan)."
            }
            if ($PlanSwitches) { $m.plan.switches = @($PlanSwitches) }
            if ($PlanTargets)  { $m.plan.targets  = @($PlanTargets) }
            if ($PlanKeep)     { $m.plan.keep     = @($PlanKeep) }
        }
        if ($null -ne $BeforeFreeRamMb)   { $m.metrics.before.free_ram_mb  = $BeforeFreeRamMb }
        if ($null -ne $BeforeCFreeGb)     { $m.metrics.before.c_free_gb    = $BeforeCFreeGb }
        if ($null -ne $BeforeHealthScore) { $m.metrics.before.health_score = $BeforeHealthScore }
        if ($null -ne $AfterFreeRamMb)    { $m.metrics.after.free_ram_mb   = $AfterFreeRamMb }
        if ($null -ne $AfterCFreeGb)      { $m.metrics.after.c_free_gb     = $AfterCFreeGb }
        if ($null -ne $AfterHealthScore)  { $m.metrics.after.health_score  = $AfterHealthScore }
        if ($RunStatus) {
            if ($RunStatus -eq 'completed') {
                $blocking = @($m.steps.PSObject.Properties | Where-Object { $_.Value -in @('failed','interrupted','in_progress') } | ForEach-Object { "$($_.Name)=$($_.Value)" })
                if ($blocking.Count -gt 0) {
                    throw "COMPLETION_GATE_FAILED: Cannot mark manifest completed with unresolved step(s): $($blocking -join ', ')"
                }
            }
            $m.status = $RunStatus
        }
        if ($ApprovePlan) {
            $m.plan.approved = $true
            $hash = Get-PlanSha256 $m
            if (-not $m.plan.PSObject.Properties['plan_sha256']) {
                $m.plan | Add-Member -NotePropertyName 'plan_sha256' -NotePropertyValue $hash
            } else {
                $m.plan.plan_sha256 = $hash
            }
        }
        if ($Note) { $m.notes = @($m.notes) + "[$((Get-Date).ToString('HH:mm:ss'))] $Note" }
        $m.updated_at = $now
        Write-ManifestAtomic $m $ManifestPath
        Write-Output "UPDATED_MANIFEST: $ManifestPath ($Step=$StepStatus)"
    }
}
