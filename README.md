# windows-debloat

An agent skill and standalone PowerShell toolkit for auditing, diagnosing 100% disk usage, and safely debloating Windows 10/11 machines—either **locally** or **remotely over plain SSH**.

Built for constrained hardware (dual-core CPUs, 4 GB RAM, 5400 RPM mechanical HDDs) where aggressive scripts, `Win32_Product` queries, or recursive `C:\` scans stall the system.

## What It Does

- **Read-only audit first:** Inspects top CPU/RAM processes, disk health (`Get-PhysicalDisk` / SMART), Registry uninstall keys (`HKLM` + `HKCU`), startup/Run keys, UWP startup tasks, scheduled tasks, running services, `%TEMP%`/Startup folders, browser extensions, proxy/`hosts`/DNS hygiene, power plan, and RAM/SSD upgrade specs.
- **100% disk diagnostics:** Uses locale-independent WMI performance classes (works on non-English Windows) to identify live per-process disk I/O, pagefile pressure, Defender scan/signature state, and SMART/Event Log disk errors.
- **Pre-cleanup snapshots:** Saves a Windows System Restore Point (when enabled), exports original service startup types and `Run` keys to JSON, and backs up browser bookmarks/preferences (plus ready-to-import UTF-8 `bookmarks_import.html` exports for Chromium browsers).
- **Tiered, opt-in cleanup:** Removes common PUPs/scareware, OEM bloat (e.g. Lenovo Vantage/Companion, CyberLink, HP Smart), unused Microsoft Store apps (Phone Link, Cortana, Bing, Xbox, etc.), and telemetry tasks; throttles Defender background scans (15% CPU, idle-only) without disabling real-time protection; optionally disables `SysMain`, `DiagTrack`, `WSearch`, OneDrive auto-start, and UI animations.
- **Resumable runs:** Stores per-machine progress and the approved cleanup plan in git-ignored `runs/*.json` manifests so sessions can resume cleanly after reboots.

## What It Does Not Touch

- Personal files, browser history/passwords/bookmarks, and OneDrive files
- Hardware drivers (audio, touchpad, graphics, Wi-Fi/Bluetooth, camera)
- Windows Defender real-time protection and core Windows Update functionality
- Essential Store apps (Microsoft Store, Calculator, Photos, Paint, Snipping Tool, Camera, Sticky Notes, Language Packs, media codecs)

*Note: Legacy InstallShield wrappers occasionally ignore silent flags over non-interactive SSH; all uninstallers run with a timeout guard and flag anything that requires a manual click in Settings → Apps.*

## Repository Layout

| File | Purpose |
|---|---|
| `SKILL.md` | Agent runbook (OpenSSH bootstrap, pre-flight mode/manifest prompt, audit → plan → backup → cleanup → verify) |
| `scripts/audit-system.ps1` | Read-only system, startup, service, task, temp, and UWP audit |
| `scripts/audit-extended.ps1` | Read-only browser extension, proxy/`hosts`/DNS, disk-space, power/visual FX, and RAM/SSD upgrade check |
| `scripts/diagnose-disk.ps1` | Read-only live disk I/O, pagefile, Defender, and SMART/Event Log diagnostic |
| `scripts/backup-state.ps1` | Creates a System Restore Point and exports services + `Run` keys to JSON |
| `scripts/backup-browsers.ps1` | Auto-detects Chromium/Gecko browsers, backs up profiles (skipping caches), and exports `bookmarks_import.html` |
| `scripts/cleanup-bloat.ps1` | Parameterized cleanup (`-Tier1PUPs`, `-Tier2OEM`, `-Tier3UWPAndTelemetry`, `-ThrottleDefenderAndHDD`, `-DisableOneDriveStartup`, `-DisableWSearch`, `-OptimizeVisualFX`, `-CleanUpdateCache`, `-ClearTemp`, `-Exclude`, `-DryRun`) |
| `scripts/manage-manifest.ps1` | Creates, lists, inspects, and updates resumable run manifests under `runs/` |
| `scripts/run-remote-ps1.sh` | Runs any `.ps1` over an SSH ControlMaster socket (uses `-EncodedCommand` when small, or uploads/executes/deletes via `%USERPROFILE%`) |

## Usage

### As an Agent Skill
Clone into your global or workspace skills directory (for example `~/.gemini/config/skills/windows-debloat`). The agent reads `SKILL.md`, asks whether to run locally or over SSH, checks `runs/` for an existing manifest to resume, audits first, and asks for approval before modifying anything.

### Locally on Windows (Elevated PowerShell)
```powershell
.\scripts\audit-system.ps1
.\scripts\audit-extended.ps1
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
