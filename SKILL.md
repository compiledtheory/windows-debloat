---
name: winspect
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
4. **Prevent SSH hangs & local mis-execution:**
   - Do **not** pipe scripts to `powershell -Command -` over Windows OpenSSH (can hang waiting for stdin EOF).
   - On a Windows controller, build remote PowerShell commands in a here-string and send them via UTF-16LE Base64 `-EncodedCommand` (see [references/ssh-setup.md](./references/ssh-setup.md)).
   - Always wrap uninstallers with a per-process timeout (`WaitForExit`) so hidden GUI prompts never hang Session 0.
   - Prefer `Disable-ScheduledTask` / `Unregister-ScheduledTask` over `schtasks.exe /Change`.

## References (Load Only When Needed)

- [references/ssh-setup.md](./references/ssh-setup.md) — Remote Mode OpenSSH setup (Capability + verified MSI fallback), `-EncodedCommand` key setup, ControlMaster, and teardown.
- [references/manifest-schema.md](./references/manifest-schema.md) — Run manifest JSON schema, resume checks, SHA-256 plan integrity, and completion semantics.
- [references/cleanup-reference.md](./references/cleanup-reference.md) — `cleanup-bloat.ps1` switch table, exclusion integrity gate, and `chkdsk` modes.
- [references/browser-migration.md](./references/browser-migration.md) — Opt-in `migrate-browser.ps1` workflow (Brave, LibreWolf, Firefox).

---

## Pre-Flight (Run Before Any Step)

### Pre-Flight A: Skill Update Check (Non-Blocking, Approval-Required)

Check whether the skill's local directory is a Git repository:

```bash
git -C "<skill-dir>" fetch --quiet origin
git -C "<skill-dir>" rev-list --left-right --count HEAD...origin/main   # prints: <ahead> <behind>
git -C "<skill-dir>" status --porcelain
```

- **Never automatically pull** and **never discard local changes**.
- If not a Git repo, `origin` is unreachable, or `git fetch` fails, **skip and continue**.
- **`0 0`** — up to date. **`0 >0`** (clean tree) — report incoming commit count and ask before running `pull --ff-only`. **`>0 0`** — local commits exist; do not pull. **`>0 >0`** — warn histories have diverged and ask how to reconcile. If `status --porcelain` is non-empty, warn about uncommitted edits and do not pull.

### Pre-Flight B: Ask Mode, Check Existing Runs, Then Create Manifest

**Ask the user first — do not create a manifest until the mode is confirmed:**

1. **Existing runs (`./runs/`):** If manifests (`runs/<target>_<run_id>.json`) exist, summarize target, mode, status, and completed/pending steps, and ask whether to **resume an existing run** or **start a new run**.
2. **Execution mode** (unless already specified by the user):
   - **Local Mode (Current PC):** Runs PowerShell scripts directly in elevated PowerShell on this machine. Skip **Step 1** (mark `openssh_setup` as `skipped`).
   - **Remote Mode (SSH):** Runs against another Windows PC over plain SSH. Follow **Step 1** and [references/ssh-setup.md](./references/ssh-setup.md).
3. **Audit-Only option (separate from Local/Remote):** Ask whether the user wants a **read-only Audit-Only run** (works in either Local or Remote Mode via `run-audit-only.ps1 -AuditOnly`, which sets `WINSPECT_AUDIT_ONLY=1` to block all mutating/backup scripts).
4. **Optional analyses:**
   - **Targeted Disk-Space Analysis (`audit-disk-space.ps1`)** — largest folders, game/browser/GPU caches, `hiberfil.sys`, Recycle Bin, Shadow Storage, files > 500 MB.
   - **Driver Health & Age Analysis (`audit-drivers.ps1`)** — errored PnP devices (`ConfigManagerErrorCode != 0`), unsigned drivers, outdated key drivers (> 3 yrs), Event Log errors.
   - **100% Disk Diagnostic (`diagnose-disk.ps1`)** — live per-process disk I/O, pagefile pressure, Defender state, SMART/NTFS errors.
   - **Network Exposure Security Audit (`audit-network-exposure.ps1`)** — read-only listening TCP/UDP sockets, owning process/PID/service/path, binding scope (Localhost / LAN-Bound / All-Interfaces), inbound Allow firewall rules, and flagged management/unexpected listeners. *(Note: a listening port is not automatically externally accessible; firewall rules, profiles, routing, and NAT determine actual exposure.)*
   - **Windows Security Configuration Audit (`audit-security-config.ps1`)** — read-only checks for Defender RTP/signatures, Firewall profiles, UAC, Secure Boot, BitLocker, recent Windows updates, SMBv1, RDP/NLA, Remote Assistance, and PowerShell execution policy (informational only).
   - **Persistence Mechanisms Security Audit (`audit-persistence.ps1`)** — read-only inspection of Registry Run/RunOnce, Startup folders, scheduled tasks, auto-start services, WMI event subscriptions, Winlogon configuration, executable signatures, and unusual paths/LOLBins.
   - **Application & Vulnerability Hygiene Audit (`audit-app-hygiene.ps1`)** — read-only inventory of installed software, remote access tools, PUPs, offline EOL/known-risk version checks (optional `-CheckUpdates` via `winget`), unsigned executables in sensitive folders, and browser extensions.
   - **Event-Based Security Monitoring (`audit-security-events.ps1`)** — time-bounded (`-DaysBack`) read-only inspection of failed logons (`4625`), remote logons (`4624` type 3/10), lockouts (`4740`), new local accounts (`4720`), privilege assignments (`4672`), Defender detections, and Firewall changes; reports exact inspected logs and time ranges.
   - *(Note: `audit-health-metrics.ps1` always runs in both standard and audit-only runs so every run is comparable.)*
5. **Create or resume the manifest** (using the chosen `-Mode`):
   - **Audit-Only runs:** Skip `manage-manifest.ps1 -Action new` — `run-audit-only.ps1` creates its own `audit-only` manifest automatically.
   - **Standard runs:**
     ```powershell
     # New run (replace 'local' with 'remote' for Remote Mode)
     .\scripts\manage-manifest.ps1 -Action new -Mode <local|remote> -Target <target>
     # Resume existing run
     .\scripts\manage-manifest.ps1 -Action resume -ManifestPath .\runs\<file>.json
     ```
   See [references/manifest-schema.md](./references/manifest-schema.md) for schema and completion rules.

---

## Step 1: Remote OpenSSH Setup & Connection (Remote Mode Only)

Skip this step in **Local Mode**. For **Remote Mode**, load and follow [references/ssh-setup.md](./references/ssh-setup.md):
- **Audit-Only rule:** Never install OpenSSH Server automatically during an audit-only run — only connect over SSH if OpenSSH Server is already configured on the target PC.
- Target PC bootstrap (standard debloat only): `Add-WindowsCapability` (preferred) or GitHub Win32-OpenSSH MSI (with mandatory Authenticode signature + SHA-256 check before install).
- Controller connection: Linux/macOS `ControlMaster` + [run-remote-ps1.sh](./scripts/run-remote-ps1.sh), or Windows SSH key auth built in a here-string and sent with **`-EncodedCommand`**.

---

## Step 2: Read-Only Audits

Run the core audits first, then any user-selected optional analyses (mark declined optional steps as `skipped` in the manifest):

1. [audit-system.ps1](./scripts/audit-system.ps1) — Specs, top 15 CPU/RAM processes, disk health, Registry uninstall keys, startup/Run/UWP tasks, scheduled tasks, running services, temp/Startup folders, removable UWP apps, last boot time.
2. [audit-extended.ps1](./scripts/audit-extended.ps1) — Browser extensions, proxy/`hosts`/DNS hygiene, targeted disk breakdown, Power Plan & Visual FX, RAM/SSD upgrade readiness.
3. [audit-health-metrics.ps1](./scripts/audit-health-metrics.ps1) — **Always run in both normal and audit-only modes** so every run captures identical baseline metrics (memory pressure, commit %, idle CPU, 30-day reliability crashes, laptop battery health, boot duration). Save `-JsonOut runs/<target>_<run_id>_metrics_before.json`.
4. [audit-network-diag.ps1](./scripts/audit-network-diag.ps1) — **Default check** (local gateway vs. DNS vs. external connectivity & packet loss, active adapters, TCP state inventory, proxy, Wi-Fi signal, and anomalies). Save `-JsonOut runs/<target>_<run_id>_netdiag.json` to feed `generate-report.ps1 -NetworkDiagPath`.
5. [audit-storage.ps1](./scripts/audit-storage.ps1) — **Default check** (disk response times, R/W throughput, SMART attributes & SSD remaining life where supported, partitions/filesystems, and NTFS/storage reliability events; unsupported metrics explicitly labeled). Save `-JsonOut runs/<target>_<run_id>_storage.json` to feed `generate-report.ps1 -StorageDiagPath`.
6. *(Optional)* [diagnose-disk.ps1](./scripts/diagnose-disk.ps1) — Locale-independent live disk I/O, disk-heavy services, pagefile, Defender state, SMART/NTFS errors.
5. *(Optional)* [audit-disk-space.ps1](./scripts/audit-disk-space.ps1) — Targeted large-folder and safe cache scan (never recursive `C:\`).
6. *(Optional)* [audit-drivers.ps1](./scripts/audit-drivers.ps1) — Driver health/age/errors. Never auto-uninstall working drivers; only install official Microsoft Update drivers via [update-drivers.ps1](./scripts/update-drivers.ps1) after `-DryRun` approval (checks `BatteryStatus.PowerOnline` before `-IncludeFirmware`).
7. *(Optional)* [audit-network-exposure.ps1](./scripts/audit-network-exposure.ps1) — Read-only network exposure & inbound firewall security audit (`-JsonOut` feeds `generate-report.ps1 -NetworkExposurePath`).
9. *(Optional)* [audit-security-config.ps1](./scripts/audit-security-config.ps1) — Read-only Windows security configuration audit (`-JsonOut` feeds `generate-report.ps1 -SecurityConfigPath`).
10. *(Optional)* [audit-persistence.ps1](./scripts/audit-persistence.ps1) — Read-only defensive audit of persistence mechanisms (`-JsonOut` feeds `generate-report.ps1 -PersistencePath`).
11. *(Optional)* [audit-app-hygiene.ps1](./scripts/audit-app-hygiene.ps1) — Read-only application, browser extension, PUP, remote access, and offline vulnerability hygiene audit (`-JsonOut` feeds `generate-report.ps1 -AppHygienePath`).
12. *(Optional)* [audit-security-events.ps1](./scripts/audit-security-events.ps1) — Time-bounded read-only event-based security monitoring (`-JsonOut` feeds `generate-report.ps1 -SecurityEventsPath`).
13. **Audit-Only shortcut:** If the user chose Audit-Only, run `run-audit-only.ps1` appending **only** the optional flags the user selected (`-IncludeDiskSpace`, `-IncludeDrivers`, `-IncludeDiskDiag`, `-IncludeNetworkExposure`, `-IncludeSecurityConfig`, `-IncludePersistence`, `-IncludeAppHygiene`, `-IncludeSecurityEvents`):
   ```powershell
   .\scripts\run-audit-only.ps1 -AuditOnly -CpuSampleSeconds 30 -DaysBack 30
   # Add only user-selected flags, e.g.: -IncludeDiskSpace -IncludeDrivers -IncludeDiskDiag -IncludeNetworkExposure -IncludeSecurityConfig -IncludePersistence -IncludeAppHygiene -IncludeSecurityEvents
   ```
   and skip directly to reporting (do **not** run Steps 3–5).

**Flag for review:** PUPs/scareware (Restoro, CCleaner, Avast/AVG leftovers, McAfee WebAdvisor, Pokki, Candy Crush), OEM bloat (Lenovo/HP/Dell promo suites, CyberLink), EOL/heavy startup (Flash, AIR, legacy Skype, OneDrive auto-start, Edge Startup Boost), and hidden UWP hogs (Phone Link, Cortana, Bing/Xbox/3D/MixedReality/FeedbackHub/Maps/Copilot, `CompatTelRunner`).

---

## Step 3: Draft & Approve the Cleanup Plan

1. Assign an **internal, relative 0–100 heuristic health score** (start at 100, deduct consistently before & after for `C:` headroom < 15–20%, temp buildup, startup/task clutter, active PUP/OEM/telemetry hogs, and errored PnP/Event Log errors), record `metrics.before` in the manifest, and save the comparable **before** snapshot via [manage-history.ps1](./scripts/manage-history.ps1):
   ```powershell
   .\scripts\manage-history.ps1 -Action add -Kind debloat-before -ManifestPath .\runs\<file>.json -HealthMetricsPath .\runs\<target>_<run_id>_metrics_before.json -HealthScore <score> -CFreeGb <gb> -CFreePct <pct> -CaptureSystemState
   ```
2. Save the machine-specific plan to `runs/<target>_<run_id>_plan.md`, separating:
   - **Universally Beneficial** (PUPs/scareware, telemetry/`DiagTrack`, Delivery Optimization P2P, temp cleanup)
   - **Workload / Hardware-Dependent (Opt-In)** (`SysMain` only on HDDs, `WSearch` on struggling HDDs, `OneDrive` auto-start, Defender 15% idle-only throttling vs. defaults)
   - **Explicitly Preserved (`plan.keep`)**
3. Present the plan to the user. **Do not modify the PC until approved.** Once approved, update the manifest with `-ApprovePlan`, `-PlanSwitches`, `-PlanKeep`, and `create_plan = done`.

---

## Step 4: Pre-Cleanup Snapshots

1. **System rollback:** Run [backup-state.ps1](./scripts/backup-state.ps1) (System Restore Point + `Desktop\SystemStateBackup_<timestamp>.json` with original service `StartType`s, `Run` keys, and Defender preferences).
2. **Browser snapshot:** Run [backup-browsers.ps1](./scripts/backup-browsers.ps1) (bookmarks + preferences + Chromium `bookmarks_import.html` in `Desktop\BrowserBackup_<timestamp>\`; skips caches; `Login Data` is **never** copied; Gecko credential files `key4.db`/`logins.json` are excluded unless `-IncludeCredentials` is explicitly requested). ACLs are restricted to current user, `SYSTEM`, and `Administrators`.

---

## Step 5: Tiered Cleanup (After Approval)

Load [references/cleanup-reference.md](./references/cleanup-reference.md) for the full switch table and exclusion integrity gate. Preview with `-DryRun` first if desired, then run approved switches with `-Exclude` / `-ExcludeFile` for every protected item in `plan.keep`:

```powershell
.\scripts\cleanup-bloat.ps1 -Tier1PUPs -Tier2OEM -Tier3UWPAndTelemetry -ThrottleDefenderAndHDD -ClearTemp -Exclude HPPrinterControl,OneNote
```

**Manifest rule:** Never mark a cleanup step `done` unless `cleanup-bloat.ps1` exited `0` and exclusion verification passed. Record `failed` or `interrupted` otherwise.

*(For optional browser migration/replacement with Brave, LibreWolf, or Firefox, load [references/browser-migration.md](./references/browser-migration.md). Never run browser migration as part of standard cleanup.)*

---

## Step 6: Verify, Report & Close Out

1. Re-run [audit-health-metrics.ps1](./scripts/audit-health-metrics.ps1) (`-JsonOut runs/<target>_<run_id>_metrics_after.json`) and re-check free RAM, free `C:` space, Defender RTP, and remaining flagged services/tasks.
2. Record `metrics.after`, save the comparable **after** snapshot via [manage-history.ps1](./scripts/manage-history.ps1), mark `verify_health = done` only if all checks passed, and enforce completion semantics (`status = "completed"` only when zero non-skipped steps are `failed`, `interrupted`, or unresolved `in_progress`):
   ```powershell
   .\scripts\manage-history.ps1 -Action add -Kind debloat-after -ManifestPath .\runs\<file>.json -HealthMetricsPath .\runs\<target>_<run_id>_metrics_after.json -HealthScore <score> -CFreeGb <gb> -CFreePct <pct> -CaptureSystemState
   ```
3. **Generate the HTML report** via [generate-report.ps1](./scripts/generate-report.ps1) (auto-discovers `runs/history_<hostname>.json` to render the **Compare** tab across all saved runs):
   - Standard debloat report: `.\scripts\generate-report.ps1 -ManifestPath <manifest.json> -HealthMetricsPath <metrics.json>`
   - Combined tabbed report (Before/After + all 4 audit-only tabs): add `-AuditPayloadPath <payload.json>` (without `-AuditOnly`).
   - Default output: `Documents\winspect-reports\<manifest_basename>_report.html` (collision-safe; `-OutPath` overrides).
4. Flag any timed-out uninstallers for 1-click removal in *Settings → Apps*.
5. Recommend a **reboot**. For filesystem checks, distinguish `chkdsk C:` (read-only), `chkdsk C: /scan` (online NTFS scan), and `chkdsk C: /f` (offline repair — **only** when corruption requiring offline repair is reported; see [references/cleanup-reference.md](./references/cleanup-reference.md)).
6. **Delete temporary sensitive backups** (`Desktop\BrowserBackup_*`) only after the user confirms all four checks: (1) Windows boots normally, (2) browsers work, (3) bookmarks are present, and (4) the filesystem is healthy.
7. *(Remote Mode only)* Close the ControlMaster socket and optionally disable temporary SSH (see [references/ssh-setup.md](./references/ssh-setup.md)).
