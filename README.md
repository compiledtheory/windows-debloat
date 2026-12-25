# windows-debloat

An agent skill and standalone PowerShell toolkit for auditing, diagnosing 100% disk usage, and safely debloating Windows 10/11 machines—either **locally** or **remotely over plain SSH**.

Built for constrained hardware (dual-core CPUs, 4 GB RAM, 5400 RPM mechanical HDDs) where aggressive scripts, `Win32_Product` queries, or recursive `C:\` scans stall the system.

## What It Does

- **Read-only audit first:** Inspects top CPU/RAM processes, disk health (`Get-PhysicalDisk` / SMART), Registry uninstall keys (`HKLM` + `HKCU`), startup/Run keys, UWP startup tasks, scheduled tasks, running services, `%TEMP%`/Startup folders, browser extensions, proxy/`hosts`/DNS hygiene, power plan, and RAM/SSD upgrade specs.
- **Optional targeted disk-space analysis:** Scans the largest user/program directories, `Steam\steamapps\downloading`, old Roblox/game caches, NVIDIA `DXCache`, browser caches, `hiberfil.sys`, Recycle Bin, Shadow Storage, and user files > 500 MB (without a blind recursive `C:\` scan) to identify safe ways to reclaim disk space.
- **Optional driver health & age audit:** Read-only check for errored/corrupted PnP devices (`ConfigManagerErrorCode != 0`), unsigned drivers, outdated key hardware drivers (> 3 years old), cached pending Windows Update drivers, and recent driver/display/BSOD System Event Log errors.
- **100% disk diagnostics:** Uses locale-independent WMI performance classes (works on non-English Windows) to identify live per-process disk I/O, pagefile pressure, Defender scan/signature state, and SMART/Event Log disk errors.
- **Pre-cleanup snapshots:** Saves a Windows System Restore Point (when enabled), exports original service startup types, `Run` keys, `MachineUuid`, and Windows Defender scan preferences to JSON, and backs up browser bookmarks/preferences (plus ready-to-import UTF-8 `bookmarks_import.html` exports for Chromium browsers).
- **Tiered, opt-in cleanup:** Distinguishes universally beneficial cleanups (PUPs/scareware, telemetry/`DiagTrack`, Delivery Optimization P2P, temp caches) from workload/hardware-dependent opt-ins (`SysMain` auto-disabled only on rotational HDDs or via `-DisableSysMain`; `WSearch`; OneDrive auto-start; UI animations). Throttles Defender background scans (15% CPU, idle-only) with read-back verification and a `-RestoreDefenderDefaults` switch while keeping real-time protection ON.
- **Resumable, tamper-checked runs & HTML report:** Checks for repo updates pre-run (when installed as a git clone), stores per-machine progress and the approved cleanup plan in git-ignored `runs/*.json` manifests using atomic writes, per-step success/failure/interrupted tracking, SHA-256 plan integrity verification, and hostname + BIOS UUID guards to prevent resuming against the wrong PC — then generates a standalone Before/After HTML report in `Documents\windows-debloat-reports\` (with collision-safe naming; `-OutPath` to override).
- **Hardened exclusions:** `cleanup-bloat.ps1` normalizes `-Exclude` (including comma-joined strings from `powershell.exe -File`) and `-ExcludeFile`, performs segment/exact matching (no accidental substring matches), snapshots excluded UWP apps/services/apps before cleanup, and fails with a non-zero exit code if any excluded item is missing or disabled afterward.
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
| `SKILL.md` | Agent runbook (OpenSSH bootstrap, pre-flight mode/manifest prompt, audit → plan → backup → cleanup → verify) |
| `scripts/audit-system.ps1` | Read-only system, startup, service, task, temp, and UWP audit |
| `scripts/audit-extended.ps1` | Read-only browser extension, proxy/`hosts`/DNS, disk-space, power/visual FX, and RAM/SSD upgrade check |
| `scripts/audit-disk-space.ps1` | Optional read-only targeted scan of largest directories, game/browser/GPU caches, `hiberfil.sys`, and user files > 500 MB |
| `scripts/audit-drivers.ps1` | Optional read-only check for errored/corrupted, unsigned, or outdated (> 3 yr) drivers and driver/BSOD event errors |
| `scripts/update-drivers.ps1` | Universal Windows/Microsoft Update driver updater (runs via a short-lived local `SYSTEM` scheduled task so it works over SSH; AC-power guarded `-IncludeFirmware`, pre/post driver snapshot & Before → After JSON report, `-DryRun`, `-IncludePattern`/`-ExcludePattern`) |
| `scripts/diagnose-disk.ps1` | Read-only live disk I/O, pagefile, Defender, and SMART/Event Log diagnostic |
| `scripts/backup-state.ps1` | Creates a System Restore Point and exports services, `Run` keys, `MachineUuid`, and Defender preferences to JSON |
| `scripts/backup-browsers.ps1` | Auto-detects Chromium/Gecko browsers, backs up profiles (skipping caches), and exports `bookmarks_import.html` |
| `scripts/cleanup-bloat.ps1` | Parameterized cleanup (`-Tier1PUPs`, `-Tier2OEM`, `-Tier3UWPAndTelemetry`, `-ThrottleDefenderAndHDD`, `-RestoreDefenderDefaults`, `-DisableSysMain`, `-DisableOneDriveStartup`, `-DisableWSearch`, `-OptimizeVisualFX`, `-CleanUpdateCache`, `-ClearTemp`, `-Exclude`, `-ExcludeFile`, `-DryRun`) with normalized exclusions and independent pre/post verification |
| `scripts/migrate-browser.ps1` | Optional opt-in browser installer (`Brave`, `LibreWolf`, `Firefox`), optional Brave debloat policies, guided native password/bookmark migration, and `-ConfirmMigrationComplete`-gated old-browser removal |
| `scripts/manage-manifest.ps1` | Atomic run manifest manager (`list`, `new`, `show`, `update`, `verify`, `resume`) with per-step states, interrupted-step detection, SHA-256 plan integrity checks, and hostname + BIOS UUID machine guards |
| `scripts/generate-report.ps1` | Generates a standalone, printable Before/After HTML summary report (`Documents\windows-debloat-reports\*_report.html`, collision-safe; `-OutPath` override) from a run manifest |
| `scripts/run-remote-ps1.sh` | Runs any `.ps1` over an SSH ControlMaster socket (uses `-EncodedCommand` when small, or uploads/executes/deletes via `%USERPROFILE%`) |
| `tests/run-tests.ps1` | Modular, non-destructive test runner supporting `-Filter <name>` across `*.tests.ps1` modules (`syntax`, `exclusions`, `manifest`, `report`, `migrate-browser`, `integration`) |

## Usage

### As an Agent Skill
Clone into your global or workspace skills directory (for example `~/.gemini/config/skills/windows-debloat`). The agent reads `SKILL.md`, asks whether to run locally or over SSH (and whether to include optional disk-space and driver analyses), checks `runs/` for an existing manifest to resume, audits first, and asks for approval before modifying anything.

### Locally on Windows (Elevated PowerShell)
```powershell
.\scripts\audit-system.ps1
.\scripts\audit-extended.ps1
# Optional: targeted disk-space & driver health audits
.\scripts\audit-disk-space.ps1
.\scripts\audit-drivers.ps1
# Optional: install pending Microsoft Update drivers (preview first; add -IncludeFirmware only on AC power)
.\scripts\update-drivers.ps1 -DryRun -IncludeFirmware
.\scripts\backup-state.ps1
.\scripts\backup-browsers.ps1

# Preview first, then run approved tiers
.\scripts\cleanup-bloat.ps1 -Tier1PUPs -Tier2OEM -Tier3UWPAndTelemetry -ThrottleDefenderAndHDD -ClearTemp -DryRun
```

### Remotely Over Plain SSH (Linux/macOS → Windows)
1. Enable OpenSSH Server on the target Windows PC (see **Step 0** in `SKILL.md` for both `Add-WindowsCapability` and the GitHub MSI fallback).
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

### Running Tests
The test suite is modular and non-destructive (checks AST syntax, approved PowerShell verbs, exclusion normalization/verification, manifest atomicity, report naming, browser-removal safety gate, and `-File -DryRun` integration when elevated):
```powershell
.\tests\run-tests.ps1
.\tests\run-tests.ps1 -Filter exclusions
```
