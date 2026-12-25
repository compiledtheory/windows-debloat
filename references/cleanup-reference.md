# Cleanup Switch Reference, Exclusion Gate & `chkdsk` Modes

Load this reference when preparing or executing [cleanup-bloat.ps1](../scripts/cleanup-bloat.ps1) or recommending post-cleanup filesystem checks.

## Invocation Examples

```powershell
# Native array, comma-separated string (safe under -File), or file input
.\scripts\cleanup-bloat.ps1 -Tier2OEM -Exclude HPPrinterControl,OneNote -DryRun
.\scripts\cleanup-bloat.ps1 -Tier2OEM -Exclude @('HPPrinterControl','OneNote') -DryRun
.\scripts\cleanup-bloat.ps1 -Tier2OEM -ExcludeFile .\keep.txt -DryRun
```

## Exclusion Integrity Gate

- `cleanup-bloat.ps1` normalizes `-Exclude` / `-ExcludeFile` centrally (splits commas, trims whitespace, strips balanced quotes, removes empty/duplicate entries, rejects unbalanced quotes, control characters, or wildcard-only tokens with exit code `2`).
- Matching avoids accidental substring hits: exact case-insensitive match for services and Win32 apps; exact full name, stripped package family base, or exact dot-delimited segment for UWP packages.
- Before cleanup, the script snapshots every **currently existing** excluded item across UWP/Appx packages, Windows services, and Uninstall registry keys. After cleanup, it independently re-queries those three categories.
- If any previously existing excluded item is missing (or an excluded service was unexpectedly disabled), it prints `[ERROR] [EXCLUSION-VIOLATION]`, attempts only safe supported restoration (`Add-AppxPackage -Register` for UWP, `Set-Service` for services), re-verifies, and exits non-zero (`1`, or `3` if verification itself fails) if unresolved.
- **Manifest rule:** Never mark a cleanup step `done` unless `cleanup-bloat.ps1` exited `0` and exclusion verification passed. Record `failed` or `interrupted` otherwise.

## `cleanup-bloat.ps1` Switches

| Switch | Category | Behavior |
|---|---|---|
| `-Tier1PUPs` | Universally beneficial | Stops/disables PUP services, removes PUP/Avast/Piriform/Flash scheduled tasks & `Run` entries, and runs silent uninstallers with timeout guards. |
| `-Tier2OEM` | Opt-in / review | Stops/disables Lenovo/OEM bloat services, removes `\Lenovo*` tasks, and uninstalls legacy OEM packages. |
| `-Tier3UWPAndTelemetry` | Universally beneficial | Disables News & Interests/Feeds, Game Bar/DVR, Edge Startup Boost/Background Mode, Start Menu Bing search, `ContentDeliveryManager` silent app re-installs (without touching Windows Spotlight / lock screen backgrounds or `BackgroundAccessApplications\GlobalUserDisabled`), Compatibility Telemetry (`CompatTelRunner`) & CEIP/Feedback/Maps/WER tasks, unused MS services (`MapsBroker`, `PhoneSvc`, `lfsvc`, `WerSvc`, `RetailDemo`, `Fax`, `Xbox*`), and removes unused UWP bloat (Phone Link, Cortana, Bing, Xbox, 3D, etc.). |
| `-ThrottleDefenderAndHDD` | Hardware-dependent | Keeps Defender Real-Time Protection **ON**, caps background scan CPU to 15%, enables idle-only scanning, disables catch-up scans (verifies read-back in case Group Policy/Tamper Protection blocks changes; original preferences are saved in `backup-state.ps1`), disables `DiagTrack` and Delivery Optimization P2P (`DODownloadMode = 0`), and disables `SysMain` **only when a rotational HDD is detected** (preserves `SysMain` on SSDs). |
| `-RestoreDefenderDefaults` | Restore | Restores Defender scan preferences back to defaults (50% CPU cap, idle-only OFF, catch-up scans ON) if throttling was only intended during maintenance. |
| `-DisableSysMain` | Opt-in (workload-dependent) | Explicitly disables `SysMain` (Superfetch) on SSDs when desired. |
| `-DisableOneDriveStartup` | Opt-in (workload-dependent) | Disables OneDrive auto-start & tasks without deleting user files. |
| `-DisableWSearch` | Opt-in (HDD-focused) | Stops and disables Windows Search Indexer (`WSearch`) for struggling mechanical HDDs. |
| `-OptimizeVisualFX` | Opt-in | Disables heavy Windows UI animations while preserving smooth fonts (`FontSmoothing = 2`). |
| `-CleanUpdateCache` | Universally beneficial | Stops `wuauserv`/`BITS`, clears stale `C:\Windows\SoftwareDistribution\Download` cache, and restarts `wuauserv`. |
| `-ClearTemp` | Universally beneficial | Clears stale files in `%TEMP%` (skips locked files). |
| `-Exclude` / `-ExcludeFile` | Guard | Protects named UWP packages, services, and Win32 apps from removal/disabling. |
| `-DryRun` | Safety | Previews planned changes without modifying the machine. |

## Filesystem Checks (`chkdsk`) — Distinguish Modes Explicitly

| Operation | Purpose |
|---|---|
| `chkdsk C:` | Check filesystem without requesting repairs |
| `chkdsk C: /scan` | Online NTFS scan |
| `chkdsk C: /f` | Schedule offline filesystem repairs when necessary |

Never recommend `chkdsk C: /f` merely as part of a standard post-cleanup reboot procedure — only suggest `/f` when a read-only check or `/scan` explicitly reports filesystem corruption requiring offline repair.
