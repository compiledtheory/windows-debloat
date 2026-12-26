# winspect

A read-first agent skill and PowerShell toolkit for auditing, diagnosing 100% disk usage, and safely debloating Windows 10/11 PCs **locally** or **over plain SSH** — hardened for low-spec hardware (dual-core CPUs, 4 GB RAM, 5400 RPM HDDs).

## Quick Start

### Audit-Only Mode (Zero System Changes)

`run-audit-only.ps1` sets `WINSPECT_AUDIT_ONLY=1` to block all backup/cleanup/driver-install scripts and generates a 4-tab standalone HTML report in `Documents\winspect-reports\`.

```powershell
.\scripts\run-audit-only.ps1 -AuditOnly -IncludeDiskSpace -IncludeDrivers -IncludeDiskDiag -CpuSampleSeconds 30 -DaysBack 30
```

![Sample HTML report — System Health Metrics preview](docs/report-preview.png)

### Local Debloat (Elevated PowerShell)

```powershell
.\scripts\audit-system.ps1
.\scripts\audit-extended.ps1
.\scripts\backup-state.ps1
.\scripts\backup-browsers.ps1

# Preview first, then run approved switches with exclusions
.\scripts\cleanup-bloat.ps1 -Tier1PUPs -Tier2OEM -Tier3UWPAndTelemetry -ThrottleDefenderAndHDD -ClearTemp -Exclude HPPrinterControl,OneNote -DryRun
```

### Remote SSH (Linux/macOS → Windows)

After enabling OpenSSH Server on the target (see [references/ssh-setup.md](./references/ssh-setup.md)):

```bash
ssh -MNf -o ControlPath=/tmp/ssh-win-audit.sock <user>@<host>
./scripts/run-remote-ps1.sh <user>@<host> ./scripts/audit-system.ps1
ssh -O exit -o ControlPath=/tmp/ssh-win-audit.sock <user>@<host>
```

*(On a Windows controller, follow the `-EncodedCommand` key setup in [references/ssh-setup.md](./references/ssh-setup.md).)*

### As an Agent Skill

Clone into your skills directory (e.g., `~/.gemini/config/skills/winspect`). The agent follows [SKILL.md](./SKILL.md): asks **local or remote**, whether to run **audit-only**, audits before changing anything, saves a resumable manifest, and waits for approval.

## Safety Boundaries

- **Never touched:** Windows Defender real-time protection, Windows Update core, browser profiles/passwords/bookmarks, OneDrive files, Spotlight/lock screen backgrounds, essential Store apps, personal files, and working hardware drivers.
- **Hardened execution:** No recursive `C:\` scans or `Win32_Product` queries; uninstaller timeouts; normalized `-Exclude` checks with pre/post verification; SHA-256 checked run manifests.
- **Opt-in only:** Disk-space deletions, Microsoft Update driver installs (`update-drivers.ps1`), and browser migration (`migrate-browser.ps1`).

## Layout

| Path | Purpose |
|---|---|
| `SKILL.md` | Agent runbook (pre-flight, safety rules, 6-step workflow) |
| `references/` | On-demand docs: `ssh-setup.md`, `manifest-schema.md`, `cleanup-reference.md`, `browser-migration.md` |
| `scripts/run-audit-only.ps1` | Read-only-by-construction audit orchestrator + HTML report |
| `scripts/audit-*.ps1`, `diagnose-disk.ps1` | System, extended, health metrics, network/storage diagnostics (default), disk space, driver, network exposure, security config/events, persistence, app hygiene, and 100% disk audits |
| `scripts/backup-*.ps1` | System Restore Point / state JSON + cache-free browser backup |
| `scripts/cleanup-bloat.ps1` | Tiered cleanup with `-DryRun` and verified `-Exclude` protection |
| `scripts/manage-manifest.ps1` | Atomic, resumable run manifest manager (`runs/*.json`) |
| `scripts/manage-history.ps1` | Saves comparable metric/state/finding snapshots per machine (`runs/history_<host>.json`) |
| `scripts/generate-report.ps1` | Standalone HTML report with **Compare** tab (CPU/RAM/disk deltas, startup/service diffs, new hardware errors, last debloat impact, recurring issues, retained report links) |
| `scripts/update-drivers.ps1`, `migrate-browser.ps1` | Opt-in driver updater and browser migration tools |
| `scripts/run-remote-ps1.sh` | SSH ControlMaster helper for Linux/macOS |

## Tests

```powershell
.\tests\run-tests.ps1
.\tests\run-tests.ps1 -Filter exclusions
```
