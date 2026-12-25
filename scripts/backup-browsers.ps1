#Requires -Version 5.1
<#
.SYNOPSIS
    Auto-detects installed browsers and saves a lightweight profile/bookmark snapshot.
.DESCRIPTION
    Safely backs up bookmarks, preferences, and bookmark HTML exports for Chromium-based
    browsers (Chrome, Edge, Brave, Opera, Opera GX, Vivaldi) and Gecko-based browsers
    (Firefox, LibreWolf, Waterfox) without copying large cache directories.
    Designed to run BEFORE any debloat, cleanup, or browser policy changes.
.EXAMPLE
    .\backup-browsers.ps1
.EXAMPLE
    .\backup-browsers.ps1 -BackupRoot "C:\Backups"
#>
[CmdletBinding()]
param(
    [string]$BackupRoot = ([Environment]::GetFolderPath('Desktop')),
    [switch]$IncludeCredentials
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'SilentlyContinue'
if ($env:WINDEBLOAT_AUDIT_ONLY -eq '1') {
    Write-Output "[ERROR] [AUDIT-ONLY-GUARD] backup-browsers.ps1 refused to run while AuditOnly mode is active."
    exit 2
}
Add-Type -AssemblyName System.Web

$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$destRoot = Join-Path $BackupRoot "BrowserBackup_$stamp"
$backedUpCount = 0

function Protect-BackupDir($Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    # Restrict access to current user, SYSTEM, and local Administrators
    $userSid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
    & icacls.exe $Path /inheritance:r /grant:r "*${userSid}:(OI)(CI)F" '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Output "[WARN] icacls failed to restrict ACLs on '$Path' (exit $LASTEXITCODE)."
    }
}

function Convert-ChromeTsToUnix($chromeTs) {
    if (-not $chromeTs) { return 0 }
    try {
        $v = [int64]$chromeTs
        if ($v -gt 11644473600000000) { return [int64](($v / 1000000) - 11644473600) }
        return 0
    } catch { return 0 }
}

function Export-ChromiumBookmarksHtml($BookmarksJsonPath, $OutHtmlPath) {
    try {
        $json = [IO.File]::ReadAllText($BookmarksJsonPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        $sb = New-Object Text.StringBuilder
        [void]$sb.AppendLine('<!DOCTYPE NETSCAPE-Bookmark-file-1>')
        [void]$sb.AppendLine('<!-- Automatically exported before cleanup -->')
        [void]$sb.AppendLine('<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">')
        [void]$sb.AppendLine('<TITLE>Bookmarks</TITLE>')
        [void]$sb.AppendLine('<H1>Bookmarks</H1>')
        [void]$sb.AppendLine('<DL><p>')

        $script:urlCount = 0
        function ConvertTo-BookmarkHtmlNodes($node, $indent, $isBar = $false) {
            $pad = ' ' * ($indent * 4)
            if ($node.type -eq 'url') {
                $script:urlCount++
                $u  = [Web.HttpUtility]::HtmlEncode($node.url)
                $n  = [Web.HttpUtility]::HtmlEncode($node.name)
                $ts = Convert-ChromeTsToUnix $node.date_added
                [void]$sb.AppendLine("$pad<DT><A HREF=`"$u`" ADD_DATE=`"$ts`">$n</A>")
            } elseif ($node.type -eq 'folder') {
                $n   = [Web.HttpUtility]::HtmlEncode($node.name)
                $ts  = Convert-ChromeTsToUnix $node.date_added
                $mod = Convert-ChromeTsToUnix $node.date_modified
                $bar = if ($isBar) { ' PERSONAL_TOOLBAR_FOLDER="true"' } else { '' }
                [void]$sb.AppendLine("$pad<DT><H3 ADD_DATE=`"$ts`" LAST_MODIFIED=`"$mod`"$bar>$n</H3>")
                [void]$sb.AppendLine("$pad<DL><p>")
                if ($node.children) {
                    foreach ($c in $node.children) { ConvertTo-BookmarkHtmlNodes $c ($indent + 1) $false }
                }
                [void]$sb.AppendLine("$pad</DL><p>")
            }
        }

        if ($json.roots.bookmark_bar) { ConvertTo-BookmarkHtmlNodes $json.roots.bookmark_bar 1 $true }
        if ($json.roots.other -and @($json.roots.other.children).Count -gt 0) { ConvertTo-BookmarkHtmlNodes $json.roots.other 1 $false }
        if ($json.roots.synced -and @($json.roots.synced.children).Count -gt 0) { ConvertTo-BookmarkHtmlNodes $json.roots.synced 1 $false }
        [void]$sb.AppendLine('</DL><p>')

        [IO.File]::WriteAllText($OutHtmlPath, $sb.ToString(), (New-Object Text.UTF8Encoding($false)))
        return $script:urlCount
    } catch {
        return -1
    }
}

# ==============================================================================
# 1. CHROMIUM-BASED BROWSERS
# ==============================================================================
$chromiumBrowsers = @(
    @{ Name='Chrome';   Path="$env:LOCALAPPDATA\Google\Chrome\User Data" },
    @{ Name='Edge';     Path="$env:LOCALAPPDATA\Microsoft\Edge\User Data" },
    @{ Name='Brave';    Path="$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data" },
    @{ Name='Vivaldi';  Path="$env:LOCALAPPDATA\Vivaldi\User Data" },
    @{ Name='Opera';    Path="$env:APPDATA\Opera Software\Opera Stable" },
    @{ Name='OperaGX';  Path="$env:APPDATA\Opera Software\Opera GX Stable" }
)

$chromiumFiles = @('Bookmarks','Bookmarks.bak','Preferences','Secure Preferences')

foreach ($b in $chromiumBrowsers) {
    if (-not (Test-Path $b.Path)) { continue }

    # Opera stores profile files directly in root; others use Default / Profile N subfolders
    $profileDirs = @(
        if (Test-Path (Join-Path $b.Path 'Bookmarks')) { Get-Item $b.Path }
        Get-ChildItem -Path $b.Path -Directory | Where-Object { $_.Name -match '^(Default|Profile \d+)$' }
    )

    if ($profileDirs.Count -eq 0) { continue }

    $bDest = Join-Path $destRoot $b.Name
    New-Item -Path $bDest -ItemType Directory -Force | Out-Null

    $localState = Join-Path $b.Path 'Local State'
    if (Test-Path $localState) { Copy-Item -Path $localState -Destination $bDest -Force }

    foreach ($pd in $profileDirs) {
        $pName = if ($pd.FullName -eq $b.Path) { 'Default' } else { $pd.Name }
        $pDest = Join-Path $bDest $pName
        New-Item -Path $pDest -ItemType Directory -Force | Out-Null

        foreach ($fn in $chromiumFiles) {
            $srcFile = Join-Path $pd.FullName $fn
            if (Test-Path $srcFile) { Copy-Item -Path $srcFile -Destination $pDest -Force }
        }

        $bmPath = Join-Path $pd.FullName 'Bookmarks'
        $bmCount = 0
        if (Test-Path $bmPath) {
            $htmlOut = Join-Path $pDest 'bookmarks_import.html'
            $bmCount = Export-ChromiumBookmarksHtml $bmPath $htmlOut
        }
        $backedUpCount++
        Write-Output ("[OK] {0} ({1}) -> {2} | Bookmarks exported: {3}" -f $b.Name, $pName, $pDest, $bmCount)
    }
}

# ==============================================================================
# 2. GECKO-BASED BROWSERS (Firefox, LibreWolf, Waterfox)
# ==============================================================================
$geckoBrowsers = @(
    @{ Name='Firefox';   Path="$env:APPDATA\Mozilla\Firefox\Profiles" },
    @{ Name='LibreWolf'; Path="$env:APPDATA\librewolf\Profiles" },
    @{ Name='Waterfox';  Path="$env:APPDATA\Waterfox\Profiles" }
)

$geckoFiles = New-Object System.Collections.Generic.List[string]
@('places.sqlite','favicons.sqlite','prefs.js','user.js') | ForEach-Object { [void]$geckoFiles.Add($_) }
if ($IncludeCredentials) {
    # Authentication-related files are opt-in only
    @('key4.db','logins.json') | ForEach-Object { [void]$geckoFiles.Add($_) }
}

foreach ($g in $geckoBrowsers) {
    if (-not (Test-Path $g.Path)) { continue }
    $profiles = Get-ChildItem -Path $g.Path -Directory
    foreach ($pd in $profiles) {
        if (-not (Test-Path (Join-Path $pd.FullName 'places.sqlite'))) { continue }
        $pDest = Join-Path (Join-Path $destRoot $g.Name) $pd.Name
        New-Item -Path $pDest -ItemType Directory -Force | Out-Null

        foreach ($fn in $geckoFiles) {
            $srcFile = Join-Path $pd.FullName $fn
            if (Test-Path $srcFile) { Copy-Item -Path $srcFile -Destination $pDest -Force }
        }
        $bmBakDir = Join-Path $pd.FullName 'bookmarkbackups'
        if (Test-Path $bmBakDir) {
            $latest = Get-ChildItem $bmBakDir -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($latest) { Copy-Item -Path $latest.FullName -Destination $pDest -Force }
        }
        $backedUpCount++
        Write-Output ("[OK] {0} ({1}) -> {2}" -f $g.Name, $pd.Name, $pDest)
    }
}

if ($backedUpCount -eq 0) {
    Write-Output "No browser profiles found to back up."
} else {
    Protect-BackupDir $destRoot
    $credNote = if ($IncludeCredentials) { ' (INCLUDES credentials - delete promptly after verification!)' } else { ' (credentials excluded)' }
    Write-Output ("`n=== BROWSER_BACKUP_DONE: {0} profile(s) saved to {1}{2} ===" -f $backedUpCount, $destRoot, $credNote)
    Write-Output "Access restricted to current user, SYSTEM, and Administrators. Delete this folder once verified."
}
