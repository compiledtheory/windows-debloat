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

## Pre-Flight: Skill Update Check, Mode Selection, Optional Checks & Run Manifest

### 0. Pre-Run Skill Update Check (Non-Blocking, Approval-Required)

Before starting a debloat workflow, check whether the skill's local directory is a Git repository:

```bash
git -C "<skill-dir>" fetch --quiet origin
git -C "<skill-dir>" rev-list --left-right --count HEAD...origin/main   # prints: <ahead> <behind>
git -C "<skill-dir>" status --porcelain
```

- **Never automatically pull** and **never discard local changes**.
- If the directory is not a Git repository, `origin` is unreachable, or `git fetch` fails, **skip the check and continue** — never treat a failed fetch as evidence that the skill is up to date.
- Interpret `<ahead> <behind>` explicitly:
  - **`0 0`** — up to date (nothing to do).
  - **`0 >0` (behind only)** and clean working tree — report the incoming commit count and **ask the user** whether to run `git -C "<skill-dir>" pull --ff-only origin main`.
  - **`>0 0` (ahead only)** — local commits exist; do not pull.
  - **`>0 >0` (diverged)** — warn the user explicitly that histories have diverged (do **not** run `pull --ff-only`; ask how they want to reconcile).
- If `status --porcelain` is non-empty, warn about uncommitted local edits and do not pull automatically.

### 1. Mode Selection, Optional Checks & Run Manifest (Always Ask First)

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
`-Hostname` / `-MachineUuid` in Remote Mode). All `-ManifestPath` and `-RunsDir`
arguments are resolved through PowerShell's provider-aware
`GetUnresolvedProviderPathFromPSPath()` before any .NET file I/O (supporting
relative paths, absolute paths, spaces, and invocation from any working directory).
This verifies that the target PC matches `machine_id`, checks `plan.plan_sha256`
to confirm the approved plan has not drifted from its stored hash, flags any
stale `in_progress` steps as `interrupted` for idempotent re-verification, and
skips already-`done` steps.
*(Note: SHA-256 verification detects accidental or partial edits relative to the
stored hash; it does not protect against an attacker who can modify both the
plan file and the manifest JSON.)*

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

> [!NOTE]
> **Third-party antivirus / firewall suites (Avast, AVG, McAfee, Norton, Kaspersky, Bitdefender)**
> may block a specific step — such as downloading the MSI, running `msiexec`,
> launching `sshd.exe`, or accepting inbound TCP port 22 on their own firewall.
> **Do not broadly disable antivirus shields.** Instead, identify which step is
> blocked and add a narrowly scoped exception (for `sshd.exe`, the OpenSSH MSI,
> or inbound TCP port 22 on your **Private/LAN** network profile only), then
> remove that exception when maintenance is done.

### Option A — Built-in Windows Capability (Preferred when Windows Update works)

```powershell
# Install OpenSSH Server
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0

# Start sshd (use Manual for one-off maintenance; switch to Automatic only if you want persistent SSH)
Start-Service sshd
Set-Service -Name sshd -StartupType Manual

# Verify or create inbound TCP port 22 firewall rule (scoped to Private/LAN profile)
if (!(Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (sshd)" `
        -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 -Profile Private
}
```

### Option B — Win32-OpenSSH MSI from GitHub (Fallback if `Add-WindowsCapability` fails)

```powershell
# Download OpenSSH-Win64 MSI from GitHub (check releases for latest version)
Invoke-WebRequest -Uri "https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/OpenSSH-Win64-v10.4.0.0.msi" `
    -OutFile "$env:TEMP\OpenSSH-Win64.msi"

# Install silently and wait
Start-Process msiexec.exe -ArgumentList "/i `"$env:TEMP\OpenSSH-Win64.msi`" /quiet /norestart" -Wait

# Start sshd (Manual for one-off maintenance; use Automatic only for persistent SSH)
Start-Service sshd
Set-Service -Name sshd -StartupType Manual
if (!(Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (sshd)" `
        -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 -Profile Private
}
```

### Get Connection Info & Set a Temporary Password (If Account Has No Password)

Windows OpenSSH blocks blank-password logins by default. Prefer SSH key auth; if
you must set a temporary password, read it interactively as a `SecureString` so
it is **not** exposed in command arguments or shell history:

```powershell
# Check IP address and exact username
ipconfig
whoami

# Set a temporary password securely (no plaintext in command history)
$pw = Read-Host -Prompt "Temporary SSH password" -AsSecureString
Set-LocalUser -Name (Get-LocalUser -Name $env:USERNAME).Name -Password $pw
Remove-Variable pw
```

---

## Step 1: Connect Over Plain SSH (Remote Mode Only — Skip in Local Mode)

First, **auto-detect the local controller OS** (from environment context or by
checking `uname -s` / `$env:OS`) and give the user **only** the matching
connection instructions so credentials are never pasted in chat:

- **Linux / macOS controller:**
  Windows OpenSSH accepts multiplexed sessions over a Unix-domain `ControlMaster`
  socket. Ask the user to open it once in their local terminal:
  ```bash
  ssh -MNf -o ControlPath=/tmp/ssh-win-audit.sock <user>@<host>
  ```
  Then execute any script in `scripts/` through
  [run-remote-ps1.sh](./scripts/run-remote-ps1.sh):
  ```bash
  ./scripts/run-remote-ps1.sh <user>@<host> ./scripts/audit-system.ps1
  ```

- **Windows controller:**
  Windows OpenSSH does **not** support `ControlMaster` Unix-domain sockets
  (`-MNf -o ControlPath=...`). Instead, use **SSH key authentication**
  (recommended so commands run non-interactively without pasting passwords):
  ```powershell
  # Generate a key if you don't already have one
  if (!(Test-Path "$env:USERPROFILE\.ssh\id_ed25519.pub")) {
      ssh-keygen -t ed25519 -N '""' -f "$env:USERPROFILE\.ssh\id_ed25519"
  }
  # Copy your public key to the target Windows PC (replace <user>@<host>)
  $pub = Get-Content "$env:USERPROFILE\.ssh\id_ed25519.pub"
  ssh <user>@<host> "powershell -NoProfile -Command \"New-Item -ItemType Directory -Force -Path C:\ProgramData\ssh | Out-Null; Add-Content -Path C:\ProgramData\ssh\administrators_authorized_keys -Value '$pub'; icacls C:\ProgramData\ssh\administrators_authorized_keys /inheritance:r /grant 'SYSTEM:(F)' /grant 'Administrators:(F)'\""
  ```
  Once key auth is active, run scripts directly via `scp` + `ssh`:
  ```powershell
  scp .\scripts\audit-system.ps1 <user>@<host>:ag_tmp.ps1
  ssh <user>@<host> "powershell -NoProfile -ExecutionPolicy Bypass -File %USERPROFILE%\ag_tmp.ps1 & del /f /q %USERPROFILE%\ag_tmp.ps1"
  ```
  *(Alternatively, if the user is on the target PC itself, switch to **Local Mode** and run the scripts directly in elevated PowerShell.)*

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
13. **Optional Deep Health Metrics (`audit-health-metrics.ps1`):** Run [audit-health-metrics.ps1](./scripts/audit-health-metrics.ps1) (100% read-only, locale-independent WMI/CIM + Event Logs) for before/after comparisons of:
    - **Memory pressure:** Committed bytes / commit limit, available memory, Pages/sec, pagefile usage, Memory Compression, and top memory-consuming processes.
    - **Idle CPU utilization:** Average/peak CPU and top background consumers over a fixed window (`-CpuSampleSeconds`, default `60`).
    - **Reliability metrics:** Application crashes/hangs, Windows crashes, unexpected shutdowns (`Kernel-Power 41`), WHEA hardware errors, and critical System events over `-DaysBack` (default `30`). *Historical events are baseline context only — never attribute them to cleanup.*
    - **Battery health (laptops):** Design capacity, full charge capacity, wear %, cycle count (where available), and AC/charge status.
    - **Audit-Only Mode (read-only by construction):** Require the explicit `-AuditOnly` switch (never inferred from missing approval). `run-audit-only.ps1` sets `WINDEBLOAT_AUDIT_ONLY=1`, which blocks every remediation/backup script (`cleanup-bloat.ps1`, `backup-state.ps1`, `backup-browsers.ps1`, `update-drivers.ps1`, and mutating `migrate-browser.ps1` actions) from executing. Creates a separate `audit-only` manifest (no cleanup/backup steps) and writes a collision-safe standalone HTML report under `Documents\windows-debloat-reports\`:
      ```powershell
      .\scripts\run-audit-only.ps1 -AuditOnly -IncludeDiskSpace -IncludeDrivers -IncludeDiskDiag -CpuSampleSeconds 30 -DaysBack 30
      ```
      *(In Remote Mode, run via SSH only if SSH is already configured — never install OpenSSH Server automatically in audit-only mode.)*
      You can also pass `-HealthMetricsPath` alongside `-ManifestPath` in Step 5 to include all four deep-metric sections in the full before/after debloat report.

**Flag for review:**
- **PUPs / Scareware / Adware:** Restoro, CCleaner, Avast/AVG leftovers, McAfee WebAdvisor, Pokki/SweetLabs, Amazon 1Button, Candy Crush
- **OEM Bloat:** Lenovo Vantage / ImController / Solution Center / PhoneCompanion / SHAREit / CCSDK / UESDK / CyberLink / HP / Dell promo suites
- **EOL / Heavy Startup:** Adobe Flash, Adobe AIR, legacy Skype, OneDrive auto-start, Edge AutoLaunch/Startup Boost
- **Hidden UWP Hogs:** Phone Link (`Microsoft.YourPhone` / `PhoneExperienceHost`), Cortana, Bing/Xbox/3D/MixedReality/FeedbackHub/Maps/Copilot, `CompatTelRunner`

### Step 2B: Create & Approve the Machine-Specific Cleanup Plan

Immediately after the read-only audits (`audit_system` + `audit_extended`):
1. Assign a **0–100 heuristic health score** and record `metrics.before` (`free_ram_mb`,
   `c_free_gb`, `health_score`) in the run manifest.
   - *Scoring rubric (start at 100, deduct points consistently before & after):*
     `C:` free-space headroom (< 15–20% free), stale `%TEMP%`/cache buildup,
     heavy startup/Run-key & bloat task clutter, active PUP/OEM/telemetry hogs,
     and errored PnP devices or Event Log boot errors.
   - *Scope:* Treat the health score strictly as an **internal, relative
     before/after heuristic** for the same machine — **not** an objective
     Windows health benchmark.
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
  for every profile. **`Login Data` (saved passwords) is never copied** — even
  when `-IncludeCredentials` is set.
- **Firefox / Gecko browsers:** Copies `places.sqlite`, `favicons.sqlite`,
  `prefs.js`, `user.js`, and the latest `bookmarkbackups\` file.
  Authentication files (`key4.db`, `logins.json`) are **excluded by default**.
  Passing `-IncludeCredentials` opts into copying those Gecko credential files
  into the backup folder — treat that backup as **highly sensitive** (it grants
  access to stored logins if the user has no Primary Password set) and do **not**
  use `-IncludeCredentials` unless explicitly requested.
- **Security & retention:** `backup-browsers.ps1` restricts backup folder ACLs
  to the current user, `SYSTEM`, and `Administrators`. Treat every
  `BrowserBackup_*` folder (especially when `-IncludeCredentials` was used for
  Gecko browsers) as sensitive and delete it once the post-cleanup browser check
  passes (see Step 5).
- Skips all cache folders so it finishes in seconds even on a slow HDD.

---

## Step 4: Tiered Cleanup (After User Approval)

Run [cleanup-bloat.ps1](./scripts/cleanup-bloat.ps1) with `-DryRun` first if
desired, then with the user-approved switches (pass `-Exclude` or `-ExcludeFile`
for any items in `plan.keep` that would otherwise be removed):

```powershell
# Native array, comma-separated string (safe under -File), or file input
.\scripts\cleanup-bloat.ps1 -Tier2OEM -Exclude HPPrinterControl,OneNote -DryRun
.\scripts\cleanup-bloat.ps1 -Tier2OEM -Exclude @('HPPrinterControl','OneNote') -DryRun
.\scripts\cleanup-bloat.ps1 -Tier2OEM -ExcludeFile .\keep.txt -DryRun
```

**Exclusion integrity gate:**
- `cleanup-bloat.ps1` normalizes `-Exclude` / `-ExcludeFile` centrally (splits
  commas, trims whitespace, strips balanced quotes, removes empty/duplicate
  entries, rejects unbalanced quotes, control characters, or wildcard-only
  tokens with exit code `2`).
- Matching avoids accidental substring hits: exact case-insensitive match for
  services and Win32 apps; exact full name, stripped package family base, or
  exact dot-delimited segment for UWP packages.
- Before cleanup, the script snapshots every **currently existing** excluded
  item across UWP/Appx packages, Windows services, and Uninstall registry keys.
  After cleanup, it independently re-queries those three categories.
- If any previously existing excluded item is missing (or an excluded service
  was unexpectedly disabled), it prints `[ERROR] [EXCLUSION-VIOLATION]`,
  attempts only safe supported restoration (`Add-AppxPackage -Register` for UWP,
  `Set-Service` for services), re-verifies, and exits non-zero (`1`, or `3` if
  verification itself fails) if unresolved.
- **Manifest rule:** Never mark a cleanup step `done` unless
  `cleanup-bloat.ps1` exited `0` and exclusion verification passed. Record
  `failed` or `interrupted` otherwise.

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

## Optional Separate Workflow: Browser Migration & Cleanup

This workflow is **strictly opt-in** and never runs as part of standard cleanup
tiers. Only offer it during pre-flight when relevant or when the user explicitly
asks to migrate browsers, using [migrate-browser.ps1](./scripts/migrate-browser.ps1).

1. **Inspect & compare (read-only):**
   ```powershell
   .\scripts\migrate-browser.ps1 -Action Info
   ```
   Compares **Brave** (`Brave.Brave`, Chromium, built-in ad blocking, auto-updates,
   optional feature policies), **LibreWolf** (`LibreWolf.LibreWolf`, Firefox-based,
   privacy defaults, uBlock Origin included, clears cookies on exit, updates via
   `winget`), and **Firefox** (`Mozilla.Firefox`, Gecko, auto-updates, persistent
   logins) without presenting any option as universally best.
2. **Install chosen browser via `winget`:**
   ```powershell
   .\scripts\migrate-browser.ps1 -Action Install -TargetBrowser Brave -ApplyBravePolicies
   ```
   Installs silently with `--accept-package-agreements --accept-source-agreements`
   and verifies the executable exists before proceeding. `-ApplyBravePolicies`
   writes machine-level Brave policies under
   `HKLM:\SOFTWARE\Policies\BraveSoftware\Brave` (`BraveRewardsDisabled=1`,
   `BraveWalletDisabled=1`, `BraveVPNDisabled=1`, `BraveAIChatEnabled=0`,
   `BraveNewsDisabled=1`, `BackgroundModeEnabled=0`), reads them back, and notes
   to confirm recognition in `brave://policy`.
3. **Guided data migration (no credential decryption):**
   ```powershell
   .\scripts\migrate-browser.ps1 -Action Migrate -OldBrowser Chrome -NewBrowser Brave
   ```
   Runs `backup-browsers.ps1` (without `-IncludeCredentials`) to export
   `bookmarks_import.html`, then prints manual steps to export passwords as CSV
   via the old browser's native UI, import passwords and bookmarks into the new
   browser, verify them, and **immediately delete the plaintext CSV**.
   - Never decrypts password databases, never copies encrypted `Login Data`
     between browsers, and never deletes the old browser before user confirmation.
4. **Remove old browser (separate explicit confirmation required):**
   ```powershell
   .\scripts\migrate-browser.ps1 -Action RemoveOld -OldBrowser Chrome -ConfirmMigrationComplete -DryRun
   ```
   Requires `-ConfirmMigrationComplete`. Stops browser processes, runs the native
   uninstaller with bounded `WaitForExit` timeout (handles Chrome exit code `19`),
   removes browser-specific `Run` keys and scheduled tasks (including Opera GX
   Browser Assistant/update tasks), optionally removes verified leftover install
   directories with `-RemoveLeftovers` (never touches user profile data), and
   independently verifies removal from Uninstall keys.

---

## Step 5: Verify & Close Out

1. Re-run a quick check of free RAM, free `C:` space, top 10 processes, and remaining flagged services/tasks to verify before/after gains.
2. Record the final `metrics.after` values (`free_ram_mb`, `c_free_gb`, `health_score`), mark `verify_health = "done"` **only if all required verifications passed**, and enforce completion semantics on the manifest:
   - Set `status = "completed"` **only** when every non-skipped step is `done` and zero steps are `failed`, `interrupted`, or unresolved `in_progress`.
   - If any cleanup or verification step is `failed` or `interrupted`, keep `status = "failed"` (or `"in_progress"` while actively remediating) and list the unresolved step(s) in `notes` and in the report.
3. **Generate the HTML summary report:** Run [generate-report.ps1](./scripts/generate-report.ps1) against the completed manifest (or render the same standalone HTML report directly on Linux/macOS). When `-OutPath` is omitted, it saves to a collision-safe path under:
   - **Windows:** `[Environment]::GetFolderPath('MyDocuments')\windows-debloat-reports\<manifest_basename>_report.html`
   - **Linux / macOS:** `~/Documents/windows-debloat-reports/<manifest_basename>_report.html`
   Explicit `-OutPath` overrides are preserved. Fails clearly if the report cannot be written.
4. Note any uninstallers that hit timeout (e.g. interactive Edge/Copilot/McAfee installers) for 1-click removal in *Settings → Apps*.
5. Recommend a **reboot** so pending service deletions and Explorer/Feeds/Edge policies take full effect.
   - **Filesystem checks (`chkdsk`) — distinguish modes explicitly:**

     | Operation | Purpose |
     | --- | --- |
     | `chkdsk C:` | Check filesystem without requesting repairs |
     | `chkdsk C: /scan` | Online NTFS scan |
     | `chkdsk C: /f` | Schedule offline filesystem repairs when necessary |

     Never recommend `chkdsk C: /f` merely as part of a standard post-cleanup reboot procedure — only suggest `/f` when a read-only check or `/scan` explicitly reports filesystem corruption requiring offline repair.
6. **Delete temporary sensitive backups:** Do **not** delete `Desktop\BrowserBackup_*` solely because `chkdsk` or a reboot finished. Only delete it (especially if `-IncludeCredentials` was used) after the user confirms **all four** checks: (1) Windows boots normally, (2) browsers work, (3) bookmarks are present, and (4) the filesystem is healthy. Optionally keep or delete `Desktop\SystemStateBackup_*.json` per user preference.
7. *(Remote Mode on Linux/macOS only)* Close the local SSH control socket when done:
   ```bash
   ssh -O exit -o ControlPath=/tmp/ssh-win-audit.sock <user>@<host>
   ```
8. *(Remote Mode only — optional)* Target PC SSH teardown (run as Administrator on the target PC
   if SSH was only enabled for temporary maintenance):
   ```powershell
   # Clear temporary password back to blank (only if the account originally had no password)
   Set-LocalUser -Name "<username>" -Password ([securestring]::new())

   # Stop and disable OpenSSH Server
   Stop-Service sshd
   Set-Service -Name sshd -StartupType Disabled
   ```
