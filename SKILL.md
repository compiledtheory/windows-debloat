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
over plain SSH (or locally in an elevated PowerShell session), specifically
hardened for low-spec hardware (slow CPUs, 4 GB RAM, 5400 RPM mechanical HDDs).

## Core Safety Rules

1. **Audit first, never modify without approval:** Always run the read-only
   audit first, summarize findings and a health score, and get user confirmation
   before uninstalling or disabling anything.
2. **Protect constrained hardware:** Never run recursive `C:\` scans, never query
   `Win32_Product` (triggers MSI repair storms), never trigger full antivirus
   scans, and avoid `winget list` if its source index sync stalls on a slow HDD.
3. **Never touch:** Personal files, browser profiles/bookmarks, hardware drivers
   (audio, touchpad, graphics, Wi-Fi/BT/camera), Windows Defender real-time
   protection, Windows Update core, or essential Store apps (Store, Calculator,
   Photos, Paint, Snipping Tool, Camera, Sticky Notes, Language Packs, codecs).
4. **Prevent SSH hangs:**
   - Do **not** pipe scripts to `powershell -Command -` over Windows OpenSSH
     (can hang waiting for stdin EOF). Use UTF-16LE Base64 `-EncodedCommand`
     (keep each command under Windows's 8191-char limit) or run a local `.ps1`.
   - Always wrap uninstallers with a per-process timeout (`WaitForExit`) so a
     hidden GUI prompt in Session 0 never hangs the session.
   - Prefer `Disable-ScheduledTask` / `Unregister-ScheduledTask` over
     `schtasks.exe /Change` (which can stall waiting for credentials).

---

## Step 0: First-Time Target PC Setup (Install OpenSSH Server)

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

## Step 1: Connect Over Plain SSH (If Remote)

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
9. **Extended checks (`audit-extended.ps1`):** Browser extensions (Chrome/Edge/Brave/Firefox), WinINET proxy / `hosts` / DNS hygiene, targeted disk-space breakdown (`Windows.old`, `SoftwareDistribution\Download`, `hiberfil.sys`, `pagefile.sys`), active Power Plan & Visual FX settings, and RAM/SSD hardware upgrade readiness (`Win32_PhysicalMemory`, empty slots, DDR type/speed, bus type)

**Flag for review:**
- **PUPs / Scareware / Adware:** Restoro, CCleaner, Avast/AVG leftovers, McAfee WebAdvisor, Pokki/SweetLabs, Amazon 1Button, Candy Crush
- **OEM Bloat:** Lenovo Vantage / ImController / Solution Center / PhoneCompanion / SHAREit / CCSDK / UESDK / CyberLink / HP / Dell promo suites
- **EOL / Heavy Startup:** Adobe Flash, Adobe AIR, legacy Skype, OneDrive auto-start, Edge AutoLaunch/Startup Boost
- **Hidden UWP Hogs:** Phone Link (`Microsoft.YourPhone` / `PhoneExperienceHost`), Cortana, Bing/Xbox/3D/MixedReality/FeedbackHub/Maps/Copilot, `CompatTelRunner`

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

## Step 4: Diagnose 100% Disk / CPU Spikes (If Reported)

Run [diagnose-disk.ps1](./scripts/diagnose-disk.ps1) (locale-independent WMI
counters — works on non-English Windows) to check:
- Live per-process Disk Read/Write KB/s & IOPS (`Win32_PerfFormattedData_PerfProc_Process`)
- Key disk-heavy services (`SysMain`, `WSearch`, `wuauserv`, `TrustedInstaller`, `DoSvc`, `DiagTrack`, `WinDefend`, `ClickToRunSvc`, `BITS`)
- Pagefile pressure (`Win32_PageFileUsage`)
- Windows Defender scan & signature age (`Get-MpComputerStatus`)
- SMART reliability counters (`Get-StorageReliabilityCounter`) and recent System Event Log `disk`/`storahci`/`atapi`/`Ntfs` errors

---

## Step 5: Tiered Cleanup (After User Approval)

Run [cleanup-bloat.ps1](./scripts/cleanup-bloat.ps1) with `-DryRun` first if
desired, then with the user-approved switches:

- `-Tier1PUPs` — Stops/disables PUP services, removes PUP/Avast/Piriform/Flash scheduled tasks & `Run` entries, and runs silent uninstallers with timeout guards.
- `-Tier2OEM` — Stops/disables Lenovo/OEM bloat services, removes `\Lenovo*` tasks, and uninstalls legacy OEM packages.
- `-Tier3UWPAndTelemetry` — Disables Windows Background Apps globally, News & Interests/Feeds, Game Bar/DVR, Edge Startup Boost/Background Mode, Start Menu Bing search, `ContentDeliveryManager` silent app re-installs, Compatibility Telemetry (`CompatTelRunner`) & CEIP/Feedback/Maps/WER tasks, unused MS services (`MapsBroker`, `PhoneSvc`, `lfsvc`, `WerSvc`, `RetailDemo`, `Fax`, `Xbox*`), and removes unused UWP bloat (Phone Link, Cortana, Bing, Xbox, 3D, etc.).
- `-ThrottleDefenderAndHDD` — Keeps Defender Real-Time Protection **ON**, caps background scan CPU to 15%, enables idle-only scanning, disables catch-up scans, disables `SysMain` (Superfetch), `DiagTrack`, and Delivery Optimization P2P (`DODownloadMode = 0`).
- `-DisableOneDriveStartup` — Disables OneDrive auto-start & tasks without deleting user files.
- `-DisableWSearch` — Stops and disables Windows Search Indexer (`WSearch`) for mechanical HDDs (optional).
- `-OptimizeVisualFX` — Disables heavy Windows UI animations while preserving smooth fonts (`FontSmoothing = 2`).
- `-CleanUpdateCache` — Stops `wuauserv`/`BITS`, clears stale `C:\Windows\SoftwareDistribution\Download` cache, and restarts `wuauserv`.
- `-ClearTemp` — Clears stale files in `%TEMP%` (skips locked files).

---

## Step 6: Verify & Close Out

1. Re-run a quick check of free RAM, free `C:` space, top 10 processes, and remaining flagged services/tasks to verify before/after gains.
2. Note any uninstallers that hit timeout (e.g. interactive Edge/Copilot installers) for 1-click removal in *Settings → Apps*.
3. Recommend a **reboot** so pending service deletions and Explorer/Feeds/Edge policies take full effect.
4. Close the local SSH control socket when done:
   ```bash
   ssh -O exit -o ControlPath=/tmp/ssh-win-audit.sock <user>@<host>
   ```
5. **Optional — Target PC SSH teardown** (run as Administrator on the target PC
   if SSH was only enabled for temporary maintenance):
   ```powershell
   # Clear temporary password back to blank (only if the account originally had no password)
   Set-LocalUser -Name "<username>" -Password ([securestring]::new())

   # Stop and disable OpenSSH Server
   Stop-Service sshd
   Set-Service -Name sshd -StartupType Disabled
   ```
