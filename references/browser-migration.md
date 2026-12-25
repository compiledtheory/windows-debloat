# Optional Separate Workflow: Browser Migration & Cleanup

This workflow is **strictly opt-in** and never runs as part of standard cleanup tiers. Load this reference only when the user explicitly asks to compare, install, or migrate browsers using [migrate-browser.ps1](../scripts/migrate-browser.ps1).

## 1. Inspect & Compare (Read-Only)

```powershell
.\scripts\migrate-browser.ps1 -Action Info
```

Compares:
- **Brave** (`Brave.Brave`): Chromium, built-in ad blocking, auto-updates, optional feature policies.
- **LibreWolf** (`LibreWolf.LibreWolf`): Firefox-based, privacy defaults, uBlock Origin included, clears cookies on exit, updates via `winget`.
- **Firefox** (`Mozilla.Firefox`): Gecko, auto-updates, persistent logins.

Do not present any option as universally best.

## 2. Install Chosen Browser via `winget`

```powershell
.\scripts\migrate-browser.ps1 -Action Install -TargetBrowser Brave -ApplyBravePolicies
```

Installs silently with `--accept-package-agreements --accept-source-agreements` and verifies the executable exists before proceeding.

`-ApplyBravePolicies` writes machine-level Brave policies under `HKLM:\SOFTWARE\Policies\BraveSoftware\Brave`:
- `BraveRewardsDisabled = 1`
- `BraveWalletDisabled = 1`
- `BraveVPNDisabled = 1`
- `BraveAIChatEnabled = 0`
- `BraveNewsDisabled = 1`
- `BackgroundModeEnabled = 0`

Reads them back and notes to confirm recognition in `brave://policy`.

## 3. Guided Data Migration (No Credential Decryption)

```powershell
.\scripts\migrate-browser.ps1 -Action Migrate -OldBrowser Chrome -NewBrowser Brave
```

Runs `backup-browsers.ps1` (without `-IncludeCredentials`) to export `bookmarks_import.html`, then prints manual steps to export passwords as CSV via the old browser's native UI, import passwords and bookmarks into the new browser, verify them, and **immediately delete the plaintext CSV**.

- Never decrypts password databases.
- Never copies encrypted `Login Data` between browsers.
- Never deletes the old browser before user confirmation.

## 4. Remove Old Browser (Separate Explicit Confirmation Required)

```powershell
.\scripts\migrate-browser.ps1 -Action RemoveOld -OldBrowser Chrome -ConfirmMigrationComplete -DryRun
```

Requires `-ConfirmMigrationComplete`. Stops browser processes, runs the native uninstaller with bounded `WaitForExit` timeout (handles Chrome exit code `19`), removes browser-specific `Run` keys and scheduled tasks (including Opera GX Browser Assistant/update tasks), optionally removes verified leftover install directories with `-RemoveLeftovers` (never touches user profile data), and independently verifies removal from Uninstall keys.
