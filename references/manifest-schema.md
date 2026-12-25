# Run Manifest Schema & Resume Rules

Load this reference when creating, updating, verifying, or resuming a run manifest in `runs/<target>_<run_id>.json` (git-ignored).

Create a manifest via [manage-manifest.ps1](../scripts/manage-manifest.ps1) (or write the JSON directly into `./runs/` when running from Linux/macOS):

```powershell
# Choose -Mode based on the user's pre-flight answer ('local' or 'remote')
.\scripts\manage-manifest.ps1 -Action new -Mode local -Target $env:COMPUTERNAME
```

Update the active manifest after every completed step (especially after plan approval and before a reboot, so a resumed session immediately knows what was approved and which steps remain).

[manage-manifest.ps1](../scripts/manage-manifest.ps1) enforces:
- **Atomic writes** (temp file + atomic replace)
- **Per-step states & attempt metadata** (`pending`, `in_progress`, `done`, `failed`, `skipped`, `interrupted`)
- **Interrupted-operation detection** on `-Action resume`
- **Approved-plan SHA-256 integrity validation** (`plan.plan_sha256`)
- **Machine-identity protection** (`machine_id.hostname` + `machine_id.bios_uuid` so a run cannot accidentally be resumed against the wrong PC)

## Schema (`runs/<target>_<run_id>.json`)

```json
{
  "run_id": "20261225_113000",
  "mode": "local",
  "target": "MY-LAPTOP",
  "machine_id": {
    "hostname": "MY-LAPTOP",
    "bios_uuid": "00000000-0000-0000-0000-000000000000",
    "user_sid": "S-1-5-21-..."
  },
  "status": "in_progress",
  "created_at": "2026-12-25T11:30:00+01:00",
  "updated_at": "2026-12-25T11:45:00+01:00",
  "plan": {
    "approved": false,
    "plan_file": "runs/MY-LAPTOP_20261225_113000_plan.md",
    "plan_sha256": null,
    "switches": ["-Tier1PUPs", "-Tier2OEM", "-Tier3UWPAndTelemetry", "-ThrottleDefenderAndHDD", "-ClearTemp"],
    "targets": ["Restoro", "CCleaner 7", "Lenovo Vantage Service"],
    "keep": ["Microsoft 365", "Google Chrome", "HPPrinterControl"]
  },
  "steps": {
    "openssh_setup": "skipped",
    "audit_system": "done",
    "audit_extended": "done",
    "audit_disk_space": "skipped",
    "audit_drivers": "skipped",
    "diagnose_disk": "skipped",
    "create_plan": "pending",
    "backup_state": "pending",
    "backup_browsers": "pending",
    "cleanup_tier1_pups": "pending",
    "cleanup_tier2_oem": "pending",
    "cleanup_tier3_uwp": "pending",
    "throttle_defender_hdd": "pending",
    "verify_health": "pending"
  },
  "step_details": {},
  "metrics": {
    "before": { "free_ram_mb": null, "c_free_gb": null, "health_score": null },
    "after":  { "free_ram_mb": null, "c_free_gb": null, "health_score": null }
  },
  "notes": []
}
```

## Resuming an Existing Run

Run `manage-manifest.ps1 -Action resume` (passing `-Hostname` / `-MachineUuid` in Remote Mode). All `-ManifestPath` and `-RunsDir` arguments are resolved through PowerShell's provider-aware `GetUnresolvedProviderPathFromPSPath()` before any .NET file I/O (supporting relative paths, absolute paths, spaces, and invocation from any working directory).

- Verifies that the target PC matches `machine_id`.
- Checks `plan.plan_sha256` to confirm the approved plan has not drifted from its stored hash.
- Flags any stale `in_progress` steps as `interrupted` for idempotent re-verification.
- Skips already-`done` steps.

*(Note: SHA-256 verification detects accidental or partial edits relative to the stored hash; it does not protect against an attacker who can modify both the plan file and the manifest JSON.)*

## Completion Semantics

- Set `status = "completed"` **only** when every non-skipped step is `done` and zero steps are `failed`, `interrupted`, or unresolved `in_progress`.
- If any cleanup or verification step is `failed` or `interrupted`, keep `status = "failed"` (or `"in_progress"` while actively remediating) and list the unresolved step(s) in `notes` and in the report.
