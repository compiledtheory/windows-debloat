# windows-debloat

An agent skill and standalone PowerShell toolkit for **read-only auditing**, diagnosing 100% disk usage, and safely debloating Windows 10/11 machines—either **locally** or **remotely over plain SSH**.

Built for constrained hardware (dual-core CPUs, 4 GB RAM, 5400 RPM mechanical HDDs) where aggressive scripts, `Win32_Product` queries, or recursive `C:\` scans stall the system.

## Quick Start

### Audit-Only Mode (Zero System Changes)

`run-audit-only.ps1` enforces read-only execution by construction (`WINDEBLOAT_AUDIT_ONLY=1` blocks all backup/remediation/driver-install scripts), runs full system + deep health diagnostics (`audit-health-metrics.ps1`), and writes a standalone tabbed HTML report to `Documents\windows-debloat-reports\`.

```powershell
# Run locally in elevated PowerShell (zero changes to your PC)
.\scripts\run-audit-only.ps1 -AuditOnly -IncludeDiskSpace -IncludeDrivers -IncludeDiskDiag -CpuSampleSeconds 30 -DaysBack 30
```

> **Sample HTML Report:** Add a screenshot here (e.g., `docs/report-preview.png`) showing the 4 tabs — **Overview**, **Performance & Graphs**, **Findings**, and **Checks & Posture**. Both Audit-Only reports and combined Debloat + Audit reports use the same standalone, zero-JS HTML template.

### Standard Debloat (Local, Elevated PowerShell)

```powershell
.\scripts\audit-system.ps1
.\scripts\audit-extended.ps1
.\scripts\backup-state.ps1
.\scripts\backup-browsers.ps1

# Preview first, then run approved tiers with exclusions
.\scripts\cleanup-bloat.ps1 -Tier1PUPs -Tier2OEM -Tier3UWPAndTelemetry -ThrottleDefenderAndHDD -ClearTemp -Exclude HPPrinterControl,OneNote -DryRun
```

### As an Agent Skill

Clone into your skills directory (e.g., `~/.gemini/config/skills/windows-debloat`). The agent follows `SKILL.md`: checks for repo updates, asks **mode first** (Local / Remote SSH / Audit-Only) before creating a manifest, audits first, drafts a plan, and waits for your explicit approval before modifying anything.

---

## What It Does

- **Audit-Only Mode (`run-audit-only.ps1`):** Strict read-only mode requiring explicit `-AuditOnly`. Produces a separate `audit-only` manifest, transparent score deductions, coverage table, and a 4-tab standalone HTML report.
- **Deep Health Metrics (`audit-health-metrics.ps1`):** Locale-independent before/after snapshots of memory pressure (committed/limit, available, Pages/sec, pagefile, Memory Compression), idle CPU utilization over a configurable window, 30-day reliability crashes/hangs/WHEA errors (baseline context only), laptop battery wear/charge status, and boot duration history.
- **Read-only system & extended audits:** Inspects top CPU/RAM processes, disk health (`Get-PhysicalDisk` / SMART), Registry uninstall keys (`HKLM` + `HKCU`), startup/Run keys, UWP startup tasks, scheduled tasks, running services, `%TEMP%`/Startup folders, browser extensions, proxy/`hosts`/DNS hygiene, power plan, and RAM/SSD upgrade specs.
- **Optional targeted disk-space analysis:** Scans the largest user/program directories, `Steam\steamapps\downloading`, old Roblox/game caches, NVIDIA `DXCache`, browser caches, `hiberfil.sys`, Recycle Bin, Shadow Storage, and user files > 500 MB (without a blind recursive `C:\` scan).
- **Optional driver health & age audit:** Read-only check for errored/corrupted PnP devices (`ConfigManagerErrorCode != 0`), unsigned drivers, outdated key hardware drivers (> 3 years old), cached pending Windows Update drivers, and recent driver/display/BSOD System Event Log errors.
- **100% disk diagnostics:** Uses locale-independent WMI performance classes (works on non-English Windows) to identify live per-process disk I/O, pagefile pressure, Defender scan/signature state, and SMART/Event Log disk errors.
- **Pre-cleanup snapshots:** Saves a Windows System Restore Point (when enabled), exports original service startup types, `Run` keys, `MachineUuid`, and Windows Defender scan preferences to JSON, and backs up browser bookmarks/preferences (plus ready-to-import UTF-8 `bookmarks_import.html` exports for Chromium browsers).
- **Tiered, opt-in cleanup:** Distinguishes universally beneficial cleanups (PUPs/scareware, telemetry/`DiagTrack`, Delivery Optimization P2P, temp caches) from workload/hardware-dependent opt-ins (`SysMain` auto-disabled only on rotational HDDs or via `-DisableSysMain`; `WSearch`; OneDrive auto-start; UI animations). Throttles Defender background scans (15% CPU, idle-only) with read-back verification and `-RestoreDefenderDefaults` while keeping real-time protection ON.
- **Resumable, tamper-checked runs & combined HTML reports:** Stores per-machine progress and the approved plan in git-ignored `runs/*.json` manifests using atomic writes, SHA-256 plan integrity verification, and hostname + BIOS UUID guards — then generates a standalone Before/After HTML report (or combined Before/After + Audit-Only tabbed report when passing `-AuditPayloadPath`) in `Documents\windows-debloat-reports\`.
- **Hardened exclusions:** `cleanup-bloat.ps1` normalizes `-Exclude` (including comma-joined strings from `powershell.exe -File`) and `-ExcludeFile`, performs segment/exact matching, snapshots excluded UWP apps/services/apps before cleanup, and fails with a non-zero exit code if any excluded item is missing or disabled afterward.
- **Optional browser migration (`migrate-browser.ps1`):** Opt-in workflow to install **Brave** (with optional debloat policies), **LibreWolf**, or **Firefox** via `winget`, guide native password CSV + bookmark HTML migration (never bypassing browser encryption), and remove the old browser only after explicit `-ConfirmMigrationComplete`.

## Safety Boundaries (What It Preserves)

- **Never touched:** Windows Defender real-time protection, core Windows Update functionality, browser passwords/history/bookmarks, OneDrive cloud/local files, lock screen / Windows Spotlight backgrounds, and essential Store apps (Microsoft Store, Calculator, Photos, Paint, Snipping Tool, Camera, Sticky Notes, Language Packs, media codecs).
- **Never touched by default cleanup (`cleanup-bloat.ps1`):** Personal files (Documents, Desktop, Downloads, Videos, Pictures), installed games/mods, and working hardware drivers (audio, touchpad, graphics, Wi-Fi/Bluetooth, camera).
- **Opt-in with explicit approval only:**
  - **Disk-space cleanup:** `audit-disk-space.ps1` is strictly read-only; caches, stalled Steam/game downloads, old app versions, or large user files are only removed if you explicitly approve each item.
  - **Driver updates:** `audit-drivers.ps1` is strictly read-only; `update-drivers.ps1` only installs official Windows/Microsoft Update drivers (with an AC-power guard for `-IncludeFirmware`) when explicitly run, and never uninstalls working hardware drivers.

*Note: Legacy InstallShield wrappers occasionally ignore silent flags over non-interactive SSH; all uninstallers run with a timeout guard and flag anything that requires a manual click in Settings → Apps.*

## Repository Layout

| File | Purpose |
|---|---|
| `SKILL.md` | Concise agent runbook (pre-flight, core safety rules, numbered workflow) |
| `references/ssh-setup.md` | Remote Mode OpenSSH bootstrap (Capability + signature/hash-verified MSI fallback), `-EncodedCommand` Windows key setup, ControlMaster, teardown |
| `references/manifest-schema.md` | Run manifest JSON schema, resume rules, SHA-256 verification, completion semantics |
| `references/cleanup-reference.md` | `cleanup-bloat.ps1` switch table, exclusion integrity gate, and `chkdsk` modes |
| `references/browser-migration.md` | Optional `migrate-browser.ps1` workflow reference |
| `scripts/run-audit-only.ps1` | Read-only-by-construction orchestrator (`-AuditOnly`, `WINDEBLOAT_AUDIT_ONLY=1`) producing an audit manifest, payload JSON, and tabbed HTML report |
| `scripts/audit-health-metrics.ps1` | Read-only memory pressure, idle CPU, 30-day reliability crashes, laptop battery health, and boot duration audit (`-JsonOut`) |
| `scripts/audit-system.ps1` | Read-only system, startup, service, task, temp, and UWP audit |
| `scripts/audit-extended.ps1` | Read-only browser extension, proxy/`hosts`/DNS, disk-space, power/visual FX, and RAM/SSD upgrade check |
| `scripts/audit-disk-space.ps1` | Optional read-only targeted scan of largest directories, game/browser/GPU caches, `hiberfil.sys`, and user files > 500 MB |
| `scripts/audit-drivers.ps1` | Optional read-only check for errored/corrupted, unsigned, or outdated (> 3 yr) drivers and driver/BSOD event errors |
| `scripts/update-drivers.ps1` | Universal Windows/Microsoft Update driver updater (AC-power guarded `-IncludeFirmware`, pre/post snapshot & JSON report, `-DryRun`, `-IncludePattern`/`-ExcludePattern`) |
| `scripts/diagnose-disk.ps1` | Read-only live disk I/O, pagefile, Defender, and SMART/Event Log diagnostic |
| `scripts/backup-state.ps1` | Creates a System Restore Point and exports services, `Run` keys, `MachineUuid`, and Defender preferences to JSON |
| `scripts/backup-browsers.ps1` | Auto-detects Chromium/Gecko browsers, backs up profiles (skipping caches), and exports `bookmarks_import.html` |
| `scripts/cleanup-bloat.ps1` | Parameterized cleanup with normalized exclusions and independent pre/post verification |
| `scripts/migrate-browser.ps1` | Optional opt-in browser installer (`Brave`, `LibreWolf`, `Firefox`), policies, guided migration, and `-ConfirmMigrationComplete`-gated removal |
| `scripts/manage-manifest.ps1` | Atomic run manifest manager (`list`, `new`, `show`, `update`, `verify`, `resume`) |
| `scripts/generate-report.ps1` | Generates standalone HTML reports: Before/After (`-ManifestPath`), Audit-Only (`-AuditPayloadPath -AuditOnly`), or combined tabbed (`-ManifestPath -AuditPayloadPath -HealthMetricsPath`) |
| `scripts/run-remote-ps1.sh` | Runs any `.ps1` over an SSH ControlMaster socket (uses `-EncodedCommand` when small, or uploads/executes/deletes via `%USERPROFILE%`) |
| `tests/run-tests.ps1` | Modular, non-destructive test runner supporting `-Filter <name>` across `*.tests.ps1` modules |

## Remote Usage (Plain SSH, Linux/macOS → Windows)

1. Enable OpenSSH Server on the target Windows PC (see [references/ssh-setup.md](./references/ssh-setup.md) for both `Add-WindowsCapability` and the signature/hash-verified GitHub MSI fallback).
2. Open a reusable ControlMaster socket in your local terminal:
   ```bash
   ssh -MNf -o ControlPath=/tmp/ssh-win-audit.sock <user>@<host>
   ```
3. Run any script through the helper:
   ```bash
   ./scripts/run-remote-ps1.sh <user>@<host> ./scripts/audit-system.ps1
   ./scripts/run-remote-ps1.sh <user>@<host> ./scripts/cleanup-bloat.ps1 -Tier1PUPs -DryRun
   ```
4. Close the socket when done:
   ```bash
   ssh -O exit -o ControlPath=/tmp/ssh-win-audit.sock <user>@<host>
   ```

*(On a Windows controller, follow the `-EncodedCommand` SSH key setup in [references/ssh-setup.md](./references/ssh-setup.md) — never use `\"` escaping over PowerShell + `ssh`.)*

## Running Tests

The test suite is modular and non-destructive (checks AST syntax, approved PowerShell verbs, exclusion normalization/verification, manifest atomicity, report naming, browser-removal safety gate, and `-File -DryRun` integration when elevated):

```powershell
.\tests\run-tests.ps1
.\tests\run-tests.ps1 -Filter exclusions
```
