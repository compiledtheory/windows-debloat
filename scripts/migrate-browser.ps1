#Requires -Version 5.1
<#
.SYNOPSIS
    Optional, opt-in browser installation, guided migration, and confirmed old-browser removal.
.DESCRIPTION
    Separate workflow from cleanup-bloat.ps1. Never accesses, copies, or decrypts
    browser password databases, never deletes the old browser before explicit
    post-migration confirmation, and never runs automatically as part of any cleanup tier.
.EXAMPLE
    .\migrate-browser.ps1 -Action Info
.EXAMPLE
    .\migrate-browser.ps1 -Action Install -TargetBrowser Brave -ApplyBravePolicies
.EXAMPLE
    .\migrate-browser.ps1 -Action Migrate -OldBrowser Chrome -NewBrowser Brave
.EXAMPLE
    .\migrate-browser.ps1 -Action RemoveOld -OldBrowser Chrome -ConfirmMigrationComplete -DryRun
#>
[CmdletBinding()]
param(
    [ValidateSet('Info','Install','Migrate','RemoveOld')]
    [string]$Action = 'Info',

    [ValidateSet('Brave','LibreWolf','Firefox')]
    [string]$TargetBrowser,

    [ValidateSet('Chrome','Edge','Opera','OperaGX','Brave','Firefox','LibreWolf','Vivaldi')]
    [string]$OldBrowser,

    [ValidateSet('Brave','LibreWolf','Firefox')]
    [string]$NewBrowser,

    [switch]$ApplyBravePolicies,
    [switch]$ConfirmMigrationComplete,
    [switch]$RemoveLeftovers,
    [switch]$DryRun,
    [int]$TimeoutSeconds = 90,
    [string]$BackupRoot = ([Environment]::GetFolderPath('Desktop'))
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'
if ($env:WINSPECT_AUDIT_ONLY -eq '1' -and $Action -ne 'Info') {
    Write-Output "[ERROR] [AUDIT-ONLY-GUARD] migrate-browser.ps1 -Action $Action refused while AuditOnly mode is active."
    exit 2
}

$script:TargetCatalog = @{
    Brave = @{
        WingetId = 'Brave.Brave'
        Display  = 'Brave'
        ExePaths = @(
            "$env:ProgramFiles\BraveSoftware\Brave-Browser\Application\brave.exe",
            "${env:ProgramFiles(x86)}\BraveSoftware\Brave-Browser\Application\brave.exe",
            "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\Application\brave.exe"
        )
        PolicyPage = 'brave://policy'
        PassExport = 'brave://password-manager/settings'
        Bookmarks  = 'brave://bookmarks'
    }
    LibreWolf = @{
        WingetId = 'LibreWolf.LibreWolf'
        Display  = 'LibreWolf'
        ExePaths = @(
            "$env:ProgramFiles\LibreWolf\librewolf.exe",
            "$env:LOCALAPPDATA\LibreWolf\librewolf.exe"
        )
        PolicyPage = 'about:policies'
        PassExport = 'about:logins'
        Bookmarks  = 'Ctrl+Shift+O -> Import and Backup -> Import Bookmarks from HTML...'
    }
    Firefox = @{
        WingetId = 'Mozilla.Firefox'
        Display  = 'Firefox'
        ExePaths = @(
            "$env:ProgramFiles\Mozilla Firefox\firefox.exe",
            "${env:ProgramFiles(x86)}\Mozilla Firefox\firefox.exe"
        )
        PolicyPage = 'about:policies'
        PassExport = 'about:logins'
        Bookmarks  = 'Ctrl+Shift+O -> Import and Backup -> Import Bookmarks from HTML...'
    }
}

$script:OldCatalog = @{
    Chrome = @{
        Processes     = @('chrome','GoogleUpdate')
        UninstallRx   = '^Google Chrome$'
        RunKeyRx      = '^GoogleChromeAutoLaunch'
        TaskRx        = 'GoogleUpdate|GoogleUpdater|PlatformExperienceHelper'
        InstallDirs   = @("$env:ProgramFiles\Google\Chrome", "${env:ProgramFiles(x86)}\Google\Chrome")
        PassExportUI  = 'chrome://password-manager/settings -> Export passwords'
        OkExitCodes   = @(0, 19, 3010) # 19 = Chrome installer reports product already uninstalled / no-op
    }
    Edge = @{
        Processes     = @('msedge','MicrosoftEdgeUpdate')
        UninstallRx   = '^Microsoft Edge$'
        RunKeyRx      = '^MicrosoftEdgeAutoLaunch'
        TaskRx        = '^MicrosoftEdgeUpdateTask'
        InstallDirs   = @("${env:ProgramFiles(x86)}\Microsoft\Edge")
        PassExportUI  = 'edge://wallet/passwords -> ... -> Export passwords'
        OkExitCodes   = @(0, 19, 3010)
    }
    Opera = @{
        Processes     = @('opera','opera_autoupdate')
        UninstallRx   = '^Opera Stable'
        RunKeyRx      = '^Opera Browser Assistant'
        TaskRx        = '^Opera scheduled (autoupdate|assistant)'
        InstallDirs   = @("$env:LOCALAPPDATA\Programs\Opera")
        PassExportUI  = 'opera://password-manager/settings -> Export passwords'
        OkExitCodes   = @(0, 3010)
    }
    OperaGX = @{
        Processes     = @('opera','opera_gx','opera_autoupdate','browser_assistant')
        UninstallRx   = '^Opera GX'
        RunKeyRx      = '^Opera GX Browser Assistant|^Opera Browser Assistant'
        TaskRx        = '^Opera GX scheduled|^Opera scheduled (autoupdate|assistant)'
        InstallDirs   = @("$env:LOCALAPPDATA\Programs\Opera GX")
        PassExportUI  = 'opera://password-manager/settings -> Export passwords'
        OkExitCodes   = @(0, 3010)
    }
    Brave = @{
        Processes     = @('brave','BraveUpdate')
        UninstallRx   = '^Brave$'
        RunKeyRx      = '^BraveSoftwareAutoLaunch'
        TaskRx        = '^BraveSoftwareUpdate'
        InstallDirs   = @("$env:ProgramFiles\BraveSoftware\Brave-Browser", "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser")
        PassExportUI  = 'brave://password-manager/settings -> Export passwords'
        OkExitCodes   = @(0, 19, 3010)
    }
    Firefox = @{
        Processes     = @('firefox','default-browser-agent')
        UninstallRx   = '^Mozilla Firefox'
        RunKeyRx      = '^Firefox'
        TaskRx        = '^Firefox Default Browser Agent'
        InstallDirs   = @("$env:ProgramFiles\Mozilla Firefox", "${env:ProgramFiles(x86)}\Mozilla Firefox")
        PassExportUI  = 'about:logins -> ... -> Export Logins...'
        OkExitCodes   = @(0, 3010)
    }
    LibreWolf = @{
        Processes     = @('librewolf')
        UninstallRx   = '^LibreWolf'
        RunKeyRx      = '^LibreWolf'
        TaskRx        = '^LibreWolf'
        InstallDirs   = @("$env:ProgramFiles\LibreWolf", "$env:LOCALAPPDATA\LibreWolf")
        PassExportUI  = 'about:logins -> ... -> Export Logins...'
        OkExitCodes   = @(0, 3010)
    }
    Vivaldi = @{
        Processes     = @('vivaldi','update_notifier')
        UninstallRx   = '^Vivaldi'
        RunKeyRx      = '^Vivaldi'
        TaskRx        = '^Vivaldi'
        InstallDirs   = @("$env:LOCALAPPDATA\Vivaldi\Application")
        PassExportUI  = 'vivaldi://password-manager/settings -> Export passwords'
        OkExitCodes   = @(0, 3010)
    }
}

function Find-BrowserExe([string[]]$Paths) {
    foreach ($p in $Paths) {
        if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    }
    return $null
}

function Get-UninstallEntries([string]$Pattern) {
    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    return @(foreach ($r in $roots) {
        Get-ItemProperty -Path $r -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match $Pattern }
    })
}

function Get-DirectoryBytes([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return 0L }
    $sum = (Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    if ($null -eq $sum) { return 0L }
    return [int64]$sum
}

function Test-SafeInstallDir([string]$Path) {
    if (-not $Path) { return $false }
    $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    $allowedParents = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA) | Where-Object { $_ }
    foreach ($parent in $allowedParents) {
        $pFull = [IO.Path]::GetFullPath($parent).TrimEnd('\') + '\'
        if ($full.StartsWith($pFull, [System.StringComparison]::OrdinalIgnoreCase)) {
            $rel = $full.Substring($pFull.Length)
            if ($rel -and $rel.Length -ge 3) { return $true }
        }
    }
    return $false
}

function Test-OwnedByBrowser([string]$CommandText, [string[]]$AllowedDirs) {
    if (-not $CommandText -or -not $AllowedDirs) { return $false }
    $expanded = [Environment]::ExpandEnvironmentVariables($CommandText)
    foreach ($dir in $AllowedDirs) {
        if (-not $dir) { continue }
        $fullDir = [IO.Path]::GetFullPath($dir).TrimEnd('\')
        $rx = [regex]::Escape($fullDir) + '([\\"]|$)'
        if ($expanded -match $rx) {
            return $true
        }
    }
    return $false
}

function Assert-AdminForMachineChange {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        throw "Administrator privileges are required for this action."
    }
}

function Show-BrowserComparison {
    Write-Output @"
=== BROWSER CHOICES (NO SINGLE UNIVERSAL WINNER) ===

1. Brave (winget: Brave.Brave)
   - Engine: Chromium (supports Chrome Web Store extensions)
   - Privacy/Ads: Built-in ad & tracker blocking
   - Updates: Automatic
   - Trade-offs: Ships with integrated Rewards/Wallet/VPN/AI/News features (can be disabled via optional machine policy -ApplyBravePolicies)

2. LibreWolf (winget: LibreWolf.LibreWolf)
   - Engine: Firefox/Gecko
   - Privacy/Ads: Privacy-hardened defaults, uBlock Origin pre-installed
   - Updates: Updated via winget (no built-in auto-updater)
   - Trade-offs: Clears cookies/site logins on exit by default; stricter anti-fingerprinting may break some sites

3. Firefox (winget: Mozilla.Firefox)
   - Engine: Firefox/Gecko
   - Privacy/Ads: Standard defaults; mature extension ecosystem (add uBlock Origin manually if desired)
   - Updates: Automatic
   - Trade-offs: Keeps logins persistent by default; lighter tuning needed for everyday sites
"@
}

function Set-BravePolicies {
    Assert-AdminForMachineChange
    $polPath = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'
    $policies = [ordered]@{
        BraveRewardsDisabled  = 1
        BraveWalletDisabled   = 1
        BraveVPNDisabled      = 1
        BraveAIChatEnabled    = 0
        BraveNewsDisabled     = 1
        BackgroundModeEnabled = 0
    }
    if ($DryRun) {
        Write-Output "[DRYRUN] Would set policies at $polPath : $(($policies.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', ')"
        return
    }
    if (-not (Test-Path -LiteralPath $polPath)) {
        New-Item -Path $polPath -Force | Out-Null
    }
    foreach ($kv in $policies.GetEnumerator()) {
        Set-ItemProperty -Path $polPath -Name $kv.Key -Type DWord -Value $kv.Value
    }
    # Read back and verify written values
    $written = Get-ItemProperty -Path $polPath
    foreach ($kv in $policies.GetEnumerator()) {
        $actual = $written.($kv.Key)
        if ($actual -ne $kv.Value) {
            throw "BRAVE_POLICY_WRITE_FAILED: Expected $($kv.Key)=$($kv.Value), got '$actual'."
        }
        Write-Output "[OK] Policy $($kv.Key) = $actual"
    }
    # Check installed Brave version and advise verifying recognition in brave://policy
    $braveExe = Find-BrowserExe $script:TargetCatalog['Brave'].ExePaths
    if ($braveExe) {
        $ver = (Get-Item -LiteralPath $braveExe).VersionInfo.ProductVersion
        Write-Output "[INFO] Installed Brave version: $ver"
    }
    Write-Output "[NOTE] Registry values written. Open brave://policy in Brave to confirm the installed version recognizes every policy (policy names can change across major versions)."
}

switch ($Action) {
    'Info' {
        Show-BrowserComparison
        Write-Output "=== DETECTED INSTALLED BROWSERS ==="
        foreach ($name in $script:OldCatalog.Keys | Sort-Object) {
            $entries = @(Get-UninstallEntries $script:OldCatalog[$name].UninstallRx)
            $dirs = @($script:OldCatalog[$name].InstallDirs | Where-Object { Test-Path -LiteralPath $_ })
            if ($entries.Count -gt 0 -or $dirs.Count -gt 0) {
                $ver = if ($entries.Count -gt 0) { $entries[0].DisplayVersion } else { 'unknown' }
                Write-Output ("  [FOUND] {0,-10} (version: {1})" -f $name, $ver)
            }
        }
    }

    'Install' {
        if (-not $TargetBrowser) { throw "Specify -TargetBrowser <Brave|LibreWolf|Firefox>." }
        $spec = $script:TargetCatalog[$TargetBrowser]
        $existing = Find-BrowserExe $spec.ExePaths
        if ($existing) {
            Write-Output "[OK] $($spec.Display) is already installed at $existing"
        } else {
            if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
                throw "INSTALL_FAILED: winget is not available on this machine."
            }
            $wingetArgs = @('install','-e','--silent','--accept-package-agreements','--accept-source-agreements','--id',$spec.WingetId)
            if ($DryRun) {
                Write-Output "[DRYRUN] winget $($wingetArgs -join ' ')"
            } else {
                Write-Output "[RUN] Installing $($spec.Display) via winget ($($spec.WingetId))..."
                $p = Start-Process -FilePath 'winget' -ArgumentList $wingetArgs -PassThru -NoNewWindow
                if (-not $p -or -not $p.WaitForExit($TimeoutSeconds * 1000)) {
                    try { $p.Kill() } catch {}
                    throw "INSTALL_TIMEOUT: winget did not finish installing $($spec.Display) within ${TimeoutSeconds}s."
                }
                if ($p.ExitCode -ne 0) {
                    throw "INSTALL_FAILED: winget exited with code $($p.ExitCode) for $($spec.WingetId)."
                }
            }
        }

        if (-not $DryRun) {
            $exeAfter = Find-BrowserExe $spec.ExePaths
            if (-not $exeAfter) {
                throw "INSTALL_VERIFY_FAILED: $($spec.Display) executable not found after winget install. Stopping before migration."
            }
            Write-Output "[OK] Verified $($spec.Display) installation at $exeAfter"
        }

        if ($ApplyBravePolicies) {
            if ($TargetBrowser -ne 'Brave') {
                Write-Output "[WARN] -ApplyBravePolicies only applies to Brave; ignoring for $TargetBrowser."
            } else {
                Set-BravePolicies
            }
        }
    }

    'Migrate' {
        if (-not $OldBrowser -or -not $NewBrowser) {
            throw "Specify both -OldBrowser and -NewBrowser for -Action Migrate."
        }
        $oldSpec = $script:OldCatalog[$OldBrowser]
        $newSpec = $script:TargetCatalog[$NewBrowser]

        $newExe = Find-BrowserExe $newSpec.ExePaths
        if (-not $newExe -and -not $DryRun) {
            throw "MIGRATION_BLOCKED: $($newSpec.Display) is not installed yet. Run -Action Install -TargetBrowser $NewBrowser first."
        }

        # Reuse existing backup-browsers.ps1 (WITHOUT -IncludeCredentials!)
        $backupScript = Join-Path $PSScriptRoot 'backup-browsers.ps1'
        if (-not (Test-Path -LiteralPath $backupScript)) {
            throw "Missing required helper script: $backupScript"
        }
        if ($DryRun) {
            Write-Output "[DRYRUN] Would run: $backupScript -BackupRoot '$BackupRoot' (credentials excluded)"
        } else {
            Write-Output "[RUN] Creating non-credential browser bookmark/profile backup..."
            $global:LASTEXITCODE = 0
            & $backupScript -BackupRoot $BackupRoot
            if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
                throw "backup-browsers.ps1 failed with exit code $LASTEXITCODE"
            }
        }

        Write-Output @"

=== MANUAL MIGRATION STEPS ($OldBrowser -> $NewBrowser) ===

SECURITY WARNING:
  Password CSV exports are PLAINTEXT and unencrypted on disk.
  Never upload them, never copy encrypted Login Data files between browsers,
  and delete the CSV IMMEDIATELY after confirming import.

1. Export passwords in ${OldBrowser}:
   Open: $($oldSpec.PassExportUI)
   Save the CSV to a temporary folder (for example Desktop\tmp_passwords.csv).

2. Import passwords in $($newSpec.Display):
   Open: $($newSpec.PassExport) -> Import passwords (select the CSV file).

3. Import bookmarks in $($newSpec.Display):
   Open: $($newSpec.Bookmarks)
   Select bookmarks_import.html from the BrowserBackup_* folder created above.

4. Verify in $($newSpec.Display):
   Confirm saved passwords and bookmarks are present and working.

5. Delete the plaintext password CSV immediately:
   Remove-Item "<path-to-csv>" -Force

6. Only AFTER confirming migration succeeded, you may optionally remove ${OldBrowser}
   in a separate, explicitly confirmed command:
   .\scripts\migrate-browser.ps1 -Action RemoveOld -OldBrowser $OldBrowser -ConfirmMigrationComplete
"@
    }

    'RemoveOld' {
        if (-not $OldBrowser) { throw "Specify -OldBrowser for -Action RemoveOld." }
        if (-not $ConfirmMigrationComplete -and -not $DryRun) {
            throw "REMOVAL_REFUSED: -ConfirmMigrationComplete is required before removing '$OldBrowser'. Verify passwords and bookmarks in the new browser first."
        }
        if (-not $DryRun) { Assert-AdminForMachineChange }

        $spec = $script:OldCatalog[$OldBrowser]
        $reclaimedBytes = 0L
        $errors = New-Object System.Collections.Generic.List[string]

        Write-Output "=== REMOVING OLD BROWSER: $OldBrowser ==="

        # 1. Stop browser-specific processes
        foreach ($procName in $spec.Processes) {
            $procs = @(Get-Process -Name $procName -ErrorAction SilentlyContinue)
            if ($procs.Count -gt 0) {
                if ($DryRun) {
                    Write-Output "[DRYRUN] Would stop $($procs.Count) process(es): $procName"
                } else {
                    $procs | Stop-Process -Force -ErrorAction SilentlyContinue
                    Write-Output "[OK] Stopped process: $procName"
                }
            }
        }

        # 2. Run native silent uninstaller with bounded timeout
        $entries = @(Get-UninstallEntries $spec.UninstallRx)
        foreach ($entry in $entries) {
            $u = if ($entry.QuietUninstallString) { $entry.QuietUninstallString } else { $entry.UninstallString }
            if (-not $u) { continue }
            $exe = $null; $arg = ''
            if ($u -match '(?i)msiexec.*(\{[0-9A-Fa-f-]{36}\})') {
                $exe = 'msiexec.exe'; $arg = "/X$($Matches[1]) /qn /norestart"
            } elseif ($u -match '^(?:"([^"]+)"|(\S+\.exe))\s*(.*)$') {
                $exe = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
                $arg = $Matches[3]
            }
            if (-not $exe -or ($exe -ne 'msiexec.exe' -and -not (Test-Path -LiteralPath $exe))) { continue }
            if ($OldBrowser -in @('Chrome','Edge','Brave') -and $arg -notmatch '--force-uninstall') {
                $arg = "$arg --force-uninstall".Trim()
            }
            if ($arg -notmatch '/S|/s|/SILENT|/VERYSILENT|/silent|/quiet|/qn') {
                if ($exe -match 'setup\.exe$' -and $OldBrowser -in @('Chrome','Edge','Brave')) {
                    $arg = "$arg --uninstall --system-level".Trim()
                } else {
                    $arg = "$arg /S".Trim()
                }
            }
            if ($DryRun) {
                Write-Output "[DRYRUN] Would uninstall $($entry.DisplayName): `"$exe`" $arg"
                continue
            }
            Write-Output "[RUN] Uninstalling $($entry.DisplayName)..."
            $p = Start-Process -FilePath $exe -ArgumentList $arg -PassThru -WindowStyle Hidden
            if (-not $p -or -not $p.WaitForExit($TimeoutSeconds * 1000)) {
                try { $p.Kill() } catch {}
                [void]$errors.Add("Uninstaller timed out after ${TimeoutSeconds}s for '$($entry.DisplayName)'.")
                continue
            }
            if ($spec.OkExitCodes -contains $p.ExitCode) {
                $note = if ($p.ExitCode -eq 19) { ' (exit 19: already removed / no-op)' } else { " (exit $($p.ExitCode))" }
                Write-Output "[OK] $($entry.DisplayName)$note"
            } else {
                [void]$errors.Add("Uninstaller exited with unexpected code $($p.ExitCode) for '$($entry.DisplayName)'.")
            }
        }

        # 3. Remove verified browser-owned Run keys (name matches AND command path resides in browser InstallDirs)
        foreach ($runRoot in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run','HKLM:\Software\Microsoft\Windows\CurrentVersion\Run','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run')) {
            if (-not (Test-Path -LiteralPath $runRoot)) { continue }
            $obj = Get-ItemProperty -Path $runRoot -ErrorAction SilentlyContinue
            foreach ($prop in $obj.PSObject.Properties) {
                if ($prop.Name -match '^PS') { continue }
                if ($prop.Name -match $spec.RunKeyRx) {
                    if (-not (Test-OwnedByBrowser -CommandText ([string]$prop.Value) -AllowedDirs $spec.InstallDirs)) {
                        Write-Output "[SKIP] Run key '$runRoot\$($prop.Name)' name matched, but target '$($prop.Value)' is outside verified $OldBrowser install dirs."
                        continue
                    }
                    if ($DryRun) {
                        Write-Output "[DRYRUN] Would remove Run key: $runRoot\$($prop.Name)"
                    } else {
                        Remove-ItemProperty -Path $runRoot -Name $prop.Name -ErrorAction SilentlyContinue
                        Write-Output "[OK] Removed Run key: $runRoot\$($prop.Name)"
                    }
                }
            }
        }

        # 4. Remove verified browser-owned scheduled tasks (name matches AND action execute path resides in browser InstallDirs)
        $tasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -match $spec.TaskRx })
        foreach ($t in $tasks) {
            $execPaths = @($t.Actions | ForEach-Object { [string]$_.Execute }) -join ' '
            if (-not (Test-OwnedByBrowser -CommandText $execPaths -AllowedDirs $spec.InstallDirs)) {
                Write-Output "[SKIP] Scheduled task '$($t.TaskPath)$($t.TaskName)' name matched, but execute path '$execPaths' is outside verified $OldBrowser install dirs."
                continue
            }
            if ($DryRun) {
                Write-Output "[DRYRUN] Would unregister scheduled task: $($t.TaskPath)$($t.TaskName)"
            } else {
                Unregister-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -Confirm:$false -ErrorAction SilentlyContinue
                Write-Output "[OK] Unregistered scheduled task: $($t.TaskPath)$($t.TaskName)"
            }
        }

        # 5. Optional verified leftover install directories (NEVER touches user profile data)
        if ($RemoveLeftovers) {
            foreach ($dir in $spec.InstallDirs) {
                if (-not (Test-Path -LiteralPath $dir)) { continue }
                if (-not (Test-SafeInstallDir -Path $dir)) {
                    [void]$errors.Add("Refused to delete unverified path: $dir")
                    continue
                }
                $size = Get-DirectoryBytes $dir
                if ($DryRun) {
                    Write-Output ("[DRYRUN] Would remove leftover install dir: {0} ({1} MB)" -f $dir, [math]::Round($size/1MB, 1))
                } else {
                    try {
                        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop
                        $reclaimedBytes += $size
                        Write-Output ("[OK] Removed leftover install dir: {0} ({1} MB)" -f $dir, [math]::Round($size/1MB, 1))
                    } catch {
                        [void]$errors.Add("Failed to remove leftover dir '$dir': $($_.Exception.Message)")
                    }
                }
            }
        }

        # 6. Independent post-removal verification
        if (-not $DryRun) {
            $stillRegistered = @(Get-UninstallEntries $spec.UninstallRx)
            if ($stillRegistered.Count -gt 0) {
                [void]$errors.Add("Independent verification found '$OldBrowser' still registered in Uninstall keys.")
            }
        }

        Write-Output ("Storage reclaimed from leftovers: {0} MB" -f [math]::Round($reclaimedBytes/1MB, 1))
        if ($errors.Count -gt 0) {
            Write-Output "[ERROR] Browser removal incomplete for ${OldBrowser}:"
            foreach ($e in $errors) { Write-Output "  - $e" }
            exit 1
        }
        Write-Output "=== BROWSER_REMOVAL_DONE: $OldBrowser ==="
    }
}
