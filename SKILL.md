---
name: windows-debloat
description: >-
  Read-only auditing, 100% disk diagnostics, and safe tiered debloating of
  Windows 10/11 PCs (especially low-spec laptops with 4 GB RAM or mechanical
  HDDs) over plain SSH or locally via PowerShell. Use when the user asks to
  audit, speed up, diagnose 100% disk/CPU usage, remove PUPs/bloatware/telemetry,
  or clean startup items on a Windows machine.
---

# Windows PC Audit & Debloat Skill

A safe, read-first workflow for diagnosing and debloating Windows 10/11 machines
**either directly on the current PC (Local Mode) or over plain SSH (Remote Mode)**,
hardened for low-spec hardware (slow CPUs, 4 GB RAM, 5400 RPM mechanical HDDs).

## Pre-Flight: Mode Selection, Optional Checks & Run Manifest (Always Ask First)

Before running any script, **always check and ask the user three things**:

1. **Check for existing runs in `./runs/`** (git-ignored):
   - If one or more manifests (`runs/<target>_<run_id>.json`) exist, show their
     target, mode, status, and completed/pending steps, and ask whether to
     **continue an existing run** or **start a new run**.
   - If starting a new run, create a manifest via
     [manage-manifest.ps1](./scripts/manage-manifest.ps1) (or write the JSON
     manifest directly into `./runs/` when running from Linux/macOS):
     ```powershell
     .\scripts\manage-manifest.ps1 -Action new -Mode local -Target $env:COMPUTERNAME
     ```
2. **Ask which execution mode to use** (unless the user already specified it):
   - **Local Mode (Current PC):** Runs the PowerShell scripts directly in an
     elevated PowerShell session on the current Windows machine. **Skip Step 0
     and Step 1** (mark `openssh_setup` as `skipped` in the manifest).
   - **Remote Mode (SSH):** Connects to another Windows PC over plain SSH using
     a ControlMaster socket (`/tmp/ssh-win-audit.sock`) and
     [run-remote-ps1.sh](./scripts/run-remote-ps1.sh).
3. **Ask whether to include optional analyses up front:**
   - **Targeted Disk-Space Analysis (`audit-disk-space.ps1`):** Read-only scan
     of the largest directories (`AppData`, `Program Files`, Steam `downloading`
     / game libraries, old Roblox/game caches, NVIDIA `DXCache`, browser disk
     caches, `hiberfil.sys`, Recycle Bin, Shadow Storage, and user files > 500 MB)
     to identify safe ways to reclaim disk space.
   - **Driver Health & Age Analysis (`audit-drivers.ps1`):** Read-only check for
     errored/corrupted PnP devices (`ConfigManagerErrorCode != 0`), unsigned
     drivers, outdated key hardware drivers (> 3 years old for GPU, Wi-Fi/Net,
     Audio, Storage, Bluetooth), cached pending Windows Update drivers, and
     recent driver/display/BSOD System Event Log errors.
   - Mark `audit_disk_space` and/or `audit_drivers` as `skipped` in the manifest
     if the user declines them.

### Run Manifest Schema (`runs/<target>_<run_id>.json`)

Update the active manifest after every completed step (especially after plan
approval and before a reboot, so a resumed session immediately knows what was
approved and which steps remain). [manage-manifest.ps1](./scripts/manage-manifest.ps1)
enforces **atomic writes** (temp file + atomic replace), **per-step states &
attempt metadata** (`pending`, `in_progress`, `done`, `failed`, `skipped`,
`interrupted`), **interrupted-operation detection** on `-Action resume`,
**approved-plan SHA-256 integrity validation** (`plan.plan_sha256`), and
**machine-identity protection** (`machine_id.hostname` + `machine_id.bios_uuid`
so a run cannot accidentally be resumed against the wrong PC):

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

**When resuming an existing run:** Run `manage-manifest.ps1 -Action resume` (passing
`-Hostname` / `-MachineUuid` in Remote Mode). This verifies that the target PC
matches `machine_id`, checks `plan.plan_sha256` to confirm the approved plan has
not been modified, flags any stale `in_progress` steps as `interrupted` for
idempotent re-verification, and skips already-`done` steps.

## Core Safety Rules

1. **Audit first, never modify without approval:** Always run the read-only
   audit first, summarize findings and a health score, and get user confirmation
   before uninstalling or disabling anything.
2. **Protect constrained hardware:** Never run recursive `C:\` scans, never query
   `Win32_Product` (triggers MSI repair storms), never trigger full antivirus
   scans, and avoid `winget list` if its source index sync stalls on a slow HDD.
3. **Safety boundaries:**
   - **Never touch:** Windows Defender real-time protection, Windows Update core, browser profiles/bookmarks/passwords, OneDrive files, lock screen / Windows Spotlight backgrounds (do **not** set `BackgroundAccessApplications\GlobalUserDisabled = 1`), or essential Store apps (Store, Calculator, Photos, Paint, Snipping Tool, Camera, Sticky Notes, Language Packs, codecs).
   - **Never touch during standard cleanup (opt-in with explicit approval only):** Personal files (only surface large files in `audit-disk-space.ps1` and delete only if explicitly approved) and hardware drivers (never uninstall working drivers; only install official Microsoft Update drivers via `update-drivers.ps1` or remove confirmed errored ghost devices when explicitly approved).
4. **Prevent SSH hangs:**
   - Do **not** pipe scripts to `powershell -Command -` over Windows OpenSSH
     (can hang waiting for stdin EOF). Use UTF-16LE Base64 `-EncodedCommand`
     (keep each command under Windows's 8191-char limit) or run a local `.ps1`.
   - Always wrap uninstallers with a per-process timeout (`WaitForExit`) so a
     hidden GUI prompt in Session 0 never hangs the session.
   - Prefer `Disable-ScheduledTask` / `Unregister-ScheduledTask` over
     `schtasks.exe /Change` (which can stall waiting for credentials).

---

## Step 0: First-Time Remote PC Setup (Remote Mode Only — Skip in Local Mode)

If the target Windows PC does not have OpenSSH Server installed yet, run one of
the options below in an **elevated PowerShell** window on the target PC.

> [!WARNING]
> **Third-party antivirus / firewall suites (Avast, AVG, McAfee, Norton, Kaspersky, Bitdefender)**
> frequently block `Invoke-WebRequest`, `msiexec`, `sshd.exe`, or inbound TCP port 22
> with their own firewall—even when Windows Firewall allows port 22.
> **Pause/disable their shields (or uninstall the 3rd-party AV first)** before
> installing OpenSSH or connecting over SSH.

### Option A — Built-in Windows Capability (Preferred when Windows Update works)

```powershell
# Install OpenSSH Server
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0

# Start sshd and set startup type (use Manual for one-off maintenance)
Start-Service sshd
Set-Service -Name sshd -StartupType Automatic

# Verify or create inbound TCP port 22 firewall rule
if (!(Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (sshd)" `
        -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22
}
```

### Option B — Win32-OpenSSH MSI from GitHub (Fallback if `Add-WindowsCapability` fails)

```powershell
# Download OpenSSH-Win64 MSI from GitHub (check releases for latest version)
Invoke-WebRequest -Uri "https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/OpenSSH-Win64-v10.4.0.0.msi" `
    -OutFile "$env:TEMP\OpenSSH-Win64.msi"

# Install silently and wait
Start-Process msiexec.exe -ArgumentList "/i `"$env:TEMP\OpenSSH-Win64.msi`" /quiet /norestart" -Wait

# Start sshd and allow TCP port 22 through Windows Firewall
Start-Service sshd
Set-Service -Name sshd -StartupType Automatic
if (!(Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (sshd)" `
        -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22
}
```

### Get Connection Info & Set a Temporary Password (If Account Has No Password)

Windows OpenSSH blocks blank-password logins by default. If the user account has
no password, set a temporary one and check the IP + username:

```powershell
# Check IP address and exact username
ipconfig
whoami

# Set a temporary password (if account currently has no password)
net user "<username>" "<temp-password>"
```

---

## Step 1: Connect Over Plain SSH (Remote Mode Only — Skip in Local Mode)

If password auth is required, have the user open a reusable SSH ControlMaster
socket in their local terminal (so credentials are never pasted in chat):

```bash
ssh -MNf -o ControlPath=/tmp/ssh-win-audit.sock <user>@<host>
```

Use [run-remote-ps1.sh](./scripts/run-remote-ps1.sh) to execute any script in
`scripts/` over that socket, or run the `.ps1` scripts directly on the Windows
machine as Administrator.

---

## Step 2: Read-Only System & Extended Audit

Run [audit-system.ps1](./scripts/audit-system.ps1) and
[audit-extended.ps1](./scripts/audit-extended.ps1) to collect:
1. System specs, free RAM, and admin status
2. Top 15 processes by CPU and RAM
3. Disk health (`Get-PhysicalDisk`, `Win32_DiskDrive`, `Win32_LogicalDisk`)
4. Installed programs from Registry (`HKLM64`, `HKLM32`, `HKCU`) + uninstall strings
5. Startup items (`Win32_StartupCommand`, `Run` keys, and UWP `AppModel\SystemAppData` tasks)
6. Non-Microsoft scheduled tasks and running services
7. Temp folder executables/scripts (depth 2 only) and Startup folder targets
8. Background Apps global toggle, Taskbar Feeds/News & Interests, and removable UWP apps
9. **Extended checks (`audit-extended.ps1`):** Browser extensions (all profiles across Chrome/Edge/Brave/Vivaldi/Opera/Firefox), WinINET proxy / `hosts` / DNS hygiene, targeted disk-space breakdown (`Windows.old`, `SoftwareDistribution\Download`, `hiberfil.sys`, `pagefile.sys`), active Power Plan & Visual FX settings, and RAM/SSD hardware upgrade readiness (`Win32_PhysicalMemory`, empty slots, DDR type/speed, bus type)
10. **Optional 100% Disk Diagnostic (`diagnose-disk.ps1`):** If 100% disk/CPU usage is reported, run [diagnose-disk.ps1](./scripts/diagnose-disk.ps1) right here (still 100% read-only, locale-independent WMI counters) to inspect live per-process Disk Read/Write KB/s & IOPS, key disk-heavy services (`SysMain`, `WSearch`, `wuauserv`, `TrustedInstaller`, `DoSvc`, `DiagTrack`, `WinDefend`, `ClickToRunSvc`, `BITS`), Pagefile pressure, Defender scan/signature age, SMART reliability counters, and System Event Log `disk`/`storahci`/`atapi`/`Ntfs` errors. *(Can also be re-run after cleanup if disk stays pegged.)*
11. **Optional Targeted Disk-Space Analysis (`audit-disk-space.ps1`):** If the user opted in during Pre-Flight (or if `C:` free space is tight), run [audit-disk-space.ps1](./scripts/audit-disk-space.ps1) (100% read-only, targeted directories only—never a blind recursive `C:\` scan) to surface the largest folders and safe space-reclamation candidates (`Steam\steamapps\downloading` stalled updates, old Roblox `Versions\version-*` & `rbx-storage`, NVIDIA `DXCache`, browser disk caches only, legacy game version folders, unused `Edge Beta`, `hiberfil.sys`, Recycle Bin, and large files > 500 MB). Include any user-approved space-reclamation items in the Step 2B cleanup plan and **never** delete game installs, mods, or personal files without explicit confirmation.
12. **Optional Driver Health & Age Analysis (`audit-drivers.ps1`):** If the user opted in during Pre-Flight, run [audit-drivers.ps1](./scripts/audit-drivers.ps1) (100% read-only) to flag errored/corrupted PnP devices (`ConfigManagerErrorCode != 0`), unsigned drivers, outdated key hardware drivers (> 3 years old), cached pending Windows Update drivers, and recent driver/display/BSOD System Event Log errors. **Never** auto-uninstall hardware drivers during cleanup—remember that Windows Update drivers aren't always newer or better than OEM-customized drivers (audio/DTS/Dolby, hybrid graphics, touchpad). Only install official Microsoft Update drivers via [update-drivers.ps1](./scripts/update-drivers.ps1) after user approval (always preview with `-DryRun` and filter via `-IncludePattern`/`-ExcludePattern`; captures a pre-update driver snapshot, saves a Before → After `DriverUpdateReport_*.json` while keeping prior OEM `.inf` packages in DriverStore for rollback, runs via a local `SYSTEM` scheduled task so it works over SSH, and checks `root\wmi` `BatteryStatus.PowerOnline` before allowing `-IncludeFirmware`). Note that Windows 10 2004+/11 restricts certain Manual/Optional-only drivers to *Settings → Windows Update → View optional updates → Driver updates*.

**Flag for review:**
- **PUPs / Scareware / Adware:** Restoro, CCleaner, Avast/AVG leftovers, McAfee WebAdvisor, Pokki/SweetLabs, Amazon 1Button, Candy Crush
- **OEM Bloat:** Lenovo Vantage / ImController / Solution Center / PhoneCompanion / SHAREit / CCSDK / UESDK / CyberLink / HP / Dell promo suites
- **EOL / Heavy Startup:** Adobe Flash, Adobe AIR, legacy Skype, OneDrive auto-start, Edge AutoLaunch/Startup Boost
- **Hidden UWP Hogs:** Phone Link (`Microsoft.YourPhone` / `PhoneExperienceHost`), Cortana, Bing/Xbox/3D/MixedReality/FeedbackHub/Maps/Copilot, `CompatTelRunner`

### Step 2B: Create & Approve the Machine-Specific Cleanup Plan

Immediately after the read-only audits (`audit_system` + `audit_extended`):
1. Assign a **0–100 health score** and record `metrics.before` (`free_ram_mb`,
   `c_free_gb`, `health_score`) in the run manifest.
2. Write a clear, machine-specific cleanup plan to `plan.plan_file`
   (`runs/<target>_<run_id>_plan.md`) and populate `plan.switches`,
   `plan.targets`, and `plan.keep` in the JSON manifest:
   - Clearly separate **Universally Beneficial** actions (PUPs/scareware,
     telemetry/DiagTrack, Delivery Optimization P2P, temp cleanup) from
     **Workload / Hardware-Dependent (Opt-In)** recommendations (`SysMain` only
     on rotational HDDs, `WSearch` only on struggling HDDs, `OneDrive` auto-start
     only if unused, `Defender` 15% idle-only throttling vs. restoring defaults).
   - List every exact item to remove/disable grouped by Tier.
   - List everything explicitly preserved (`plan.keep`).
   - Mark any unchosen tiers as `skipped` in `steps`.
3. Present the plan to the user for review. **Do not modify the target PC until
   the user approves.** Once approved, set `plan.approved = true` and
   `steps.create_plan = "done"` in the manifest, then follow the saved plan
   through Steps 3–5.

---

## Step 3: Pre-Cleanup Snapshots (Browsers + System Rollback)

Before modifying any services, browser policies, startup entries, or running cleanup:

1. **System rollback snapshot:** Run [backup-state.ps1](./scripts/backup-state.ps1)
   to create a Windows System Restore Point (if enabled) and export original
   service `StartType`s + `Run` keys to `Desktop\SystemStateBackup_<timestamp>.json`.
2. **Browser snapshot & bookmark export:** Run
   [backup-browsers.ps1](./scripts/backup-browsers.ps1) to auto-detect all
   installed browsers (Chrome, Edge, Brave, Vivaldi, Opera, Opera GX, Firefox,
   LibreWolf, Waterfox) and save a lightweight, timestamped snapshot to
   `Desktop\BrowserBackup_<timestamp>\`:

- **Chromium browsers:** Copies `Bookmarks`, `Bookmarks.bak`, `Preferences`,
  `Secure Preferences`, and `Local State`, and automatically exports a
  ready-to-import UTF-8 **`bookmarks_import.html`** (Netscape Bookmark format)
  for every profile.
- **Firefox / Gecko browsers:** Copies `places.sqlite`, `favicons.sqlite`,
  `prefs.js`, `key4.db`, `logins.json`, and the latest `bookmarkbackups\` file.
- Skips all cache folders so it finishes in seconds even on a slow HDD.

---

## Step 4: Tiered Cleanup (After User Approval)

Run [cleanup-bloat.ps1](./scripts/cleanup-bloat.ps1) with `-DryRun` first if
desired, then with the user-approved switches (pass `-Exclude` for any items in
`plan.keep` that would otherwise be removed, e.g. `-Exclude 'HPPrinterControl','OneNote'`):

- `-Tier1PUPs` — Stops/disables PUP services, removes PUP/Avast/Piriform/Flash scheduled tasks & `Run` entries, and runs silent uninstallers with timeout guards.
- `-Tier2OEM` — Stops/disables Lenovo/OEM bloat services, removes `\Lenovo*` tasks, and uninstalls legacy OEM packages.
- `-Tier3UWPAndTelemetry` — Disables News & Interests/Feeds, Game Bar/DVR, Edge Startup Boost/Background Mode, Start Menu Bing search, `ContentDeliveryManager` silent app re-installs (without touching Windows Spotlight / lock screen backgrounds or `BackgroundAccessApplications\GlobalUserDisabled`), Compatibility Telemetry (`CompatTelRunner`) & CEIP/Feedback/Maps/WER tasks, unused MS services (`MapsBroker`, `PhoneSvc`, `lfsvc`, `WerSvc`, `RetailDemo`, `Fax`, `Xbox*`), and removes unused UWP bloat (Phone Link, Cortana, Bing, Xbox, 3D, etc.).
- `-ThrottleDefenderAndHDD` — Keeps Defender Real-Time Protection **ON**, caps background scan CPU to 15%, enables idle-only scanning, disables catch-up scans (verifies read-back in case Group Policy/Tamper Protection blocks changes; original preferences are saved in `backup-state.ps1`), disables `DiagTrack` and Delivery Optimization P2P (`DODownloadMode = 0`), and disables `SysMain` **only when a rotational HDD is detected** (preserves `SysMain` on SSDs).
- `-RestoreDefenderDefaults` — Restores Defender scan preferences back to defaults (50% CPU cap, idle-only OFF, catch-up scans ON) if throttling was only intended during maintenance.
- `-DisableSysMain` — Explicitly disables `SysMain` (Superfetch) on SSDs when desired *(workload-dependent opt-in)*.
- `-DisableOneDriveStartup` — Disables OneDrive auto-start & tasks without deleting user files *(workload-dependent opt-in)*.
- `-DisableWSearch` — Stops and disables Windows Search Indexer (`WSearch`) for struggling mechanical HDDs *(workload-dependent opt-in)*.
- `-OptimizeVisualFX` — Disables heavy Windows UI animations while preserving smooth fonts (`FontSmoothing = 2`).
- `-CleanUpdateCache` — Stops `wuauserv`/`BITS`, clears stale `C:\Windows\SoftwareDistribution\Download` cache, and restarts `wuauserv`.
- `-ClearTemp` — Clears stale files in `%TEMP%` (skips locked files).

---

## Step 5: Verify & Close Out

1. Re-run a quick check of free RAM, free `C:` space, top 10 processes, and remaining flagged services/tasks to verify before/after gains.
2. Record the final `metrics.after` values (`free_ram_mb`, `c_free_gb`, `health_score`), mark `verify_health = "done"`, and set `status = "completed"` in the active run manifest under `./runs/`.
3. **Generate the HTML summary report:** Run [generate-report.ps1](./scripts/generate-report.ps1) against the completed manifest (or render the same standalone HTML report directly on Linux/macOS) to save `runs/<target>_<run_id>_report.html` showing Before/After KPI cards (Health Score, Free RAM, Free `C:` space), per-step execution states, approved targets & preserved items, and follow-up notes.
4. Note any uninstallers that hit timeout (e.g. interactive Edge/Copilot/McAfee installers) for 1-click removal in *Settings → Apps*.
5. Recommend a **reboot** so pending service deletions and Explorer/Feeds/Edge policies take full effect.
6. *(Remote Mode only)* Close the local SSH control socket when done:
   ```bash
   ssh -O exit -o ControlPath=/tmp/ssh-win-audit.sock <user>@<host>
   ```
7. *(Remote Mode only — optional)* Target PC SSH teardown (run as Administrator on the target PC
   if SSH was only enabled for temporary maintenance):
   ```powershell
   # Clear temporary password back to blank (only if the account originally had no password)
   Set-LocalUser -Name "<username>" -Password ([securestring]::new())

   # Stop and disable OpenSSH Server
   Stop-Service sshd
   Set-Service -Name sshd -StartupType Disabled
   ```
