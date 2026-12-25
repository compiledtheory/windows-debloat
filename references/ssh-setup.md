# Remote Mode: OpenSSH Setup, Connection & Teardown

Load this reference only when running in **Remote Mode (SSH)**. Skip completely in **Local Mode**.

> [!NOTE]
> **Third-party antivirus / firewall suites (Avast, AVG, McAfee, Norton, Kaspersky, Bitdefender)**
> may block a specific step — such as downloading the MSI, running `msiexec`,
> launching `sshd.exe`, or accepting inbound TCP port 22 on their own firewall.
> **Do not broadly disable antivirus shields.** Instead, identify which step is
> blocked and add a narrowly scoped exception (for `sshd.exe`, the OpenSSH MSI,
> or inbound TCP port 22 on your **Private/LAN** network profile only), then
> remove that exception when maintenance is done.

---

## First-Time Target PC Setup (Elevated PowerShell on Target)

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

Always verify the downloaded MSI's **Authenticode signature** and print its **SHA-256 hash** before installing. Abort if the signature is not `Valid` (or compare the SHA-256 hash against the checksum published on the GitHub release page).

```powershell
$msiUrl  = "https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/OpenSSH-Win64-v10.4.0.0.msi"
$msiPath = "$env:TEMP\OpenSSH-Win64.msi"

# Download OpenSSH-Win64 MSI from GitHub (check releases for latest version)
Invoke-WebRequest -Uri $msiUrl -OutFile $msiPath

# Verify Authenticode signature and display SHA-256 hash BEFORE installing
$sig  = Get-AuthenticodeSignature -LiteralPath $msiPath
$hash = Get-FileHash -LiteralPath $msiPath -Algorithm SHA256
Write-Host "MSI SHA-256: $($hash.Hash)"
Write-Host "Signature  : $($sig.Status) | Signer: $($sig.SignerCertificate.Subject)"
if ($sig.Status -ne 'Valid') {
    Remove-Item -LiteralPath $msiPath -Force -ErrorAction SilentlyContinue
    throw "ABORTED: MSI Authenticode signature is '$($sig.Status)' (expected 'Valid')."
}
# Optional: compare $hash.Hash against the official SHA-256 checksum on the GitHub release page

# Install silently and wait
Start-Process msiexec.exe -ArgumentList "/i `"$msiPath`" /quiet /norestart" -Wait

# Start sshd (Manual for one-off maintenance; use Automatic only for persistent SSH)
Start-Service sshd
Set-Service -Name sshd -StartupType Manual
if (!(Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (sshd)" `
        -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 -Profile Private
}
```

### Get Connection Info & Set a Temporary Password (If Account Has No Password)

Windows OpenSSH blocks blank-password logins by default. Prefer SSH key auth; if you must set a temporary password, read it interactively as a `SecureString` so it is **not** exposed in command arguments or shell history:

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

## Connect Over Plain SSH

Auto-detect the local controller OS (from environment context or by checking `uname -s` / `$env:OS`) and give the user **only** the matching connection instructions so credentials are never pasted in chat.

### Linux / macOS Controller

Windows OpenSSH accepts multiplexed sessions over a Unix-domain `ControlMaster` socket. Ask the user to open it once in their local terminal:

```bash
ssh -MNf -o ControlPath=/tmp/ssh-win-audit.sock <user>@<host>
```

Then execute any script in `scripts/` through [run-remote-ps1.sh](../scripts/run-remote-ps1.sh):

```bash
./scripts/run-remote-ps1.sh <user>@<host> ./scripts/audit-system.ps1
```

### Windows Controller

Windows OpenSSH does **not** support `ControlMaster` Unix-domain sockets (`-MNf -o ControlPath=...`). Use **SSH key authentication** instead so commands run non-interactively without pasting passwords.

> [!CAUTION]
> **Never pass `\"`-escaped PowerShell commands through `ssh` from PowerShell.**
> PowerShell does **not** treat `\"` as an escaped quote, so the string terminates early and `;`-separated commands can execute on **your local PC** instead of the remote target. Always build the remote script in a here-string and send it via UTF-16LE Base64 **`-EncodedCommand`**.

```powershell
# 1. Generate an SSH key if you don't already have one
if (!(Test-Path "$env:USERPROFILE\.ssh\id_ed25519.pub")) {
    ssh-keygen -t ed25519 -N '""' -f "$env:USERPROFILE\.ssh\id_ed25519"
}

# 2. Build the remote PowerShell command safely in a here-string and encode as UTF-16LE Base64
$pub = (Get-Content -Raw "$env:USERPROFILE\.ssh\id_ed25519.pub").Trim()
$remoteScript = @"
`$ErrorActionPreference = 'Stop'
`$sshDir = 'C:\ProgramData\ssh'
`$authFile = Join-Path `$sshDir 'administrators_authorized_keys'
New-Item -ItemType Directory -Force -Path `$sshDir | Out-Null
Add-Content -LiteralPath `$authFile -Value '$pub'
icacls `$authFile /inheritance:r /grant 'SYSTEM:(F)' /grant 'Administrators:(F)'
"@
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($remoteScript))

# 3. Execute safely on the target PC (replace <user>@<host>)
ssh <user>@<host> "powershell -NoProfile -NonInteractive -EncodedCommand $encoded"
```

Once key auth is active, run scripts directly via `scp` + `ssh`:

```powershell
scp .\scripts\audit-system.ps1 <user>@<host>:ag_tmp.ps1
ssh <user>@<host> "powershell -NoProfile -ExecutionPolicy Bypass -File %USERPROFILE%\ag_tmp.ps1 & del /f /q %USERPROFILE%\ag_tmp.ps1"
```

*(Alternatively, if the user is on the target PC itself, switch to **Local Mode** and run the scripts directly in elevated PowerShell.)*

---

## Teardown (When Maintenance Is Finished)

### Linux / macOS Controller — Close Local Control Socket

```bash
ssh -O exit -o ControlPath=/tmp/ssh-win-audit.sock <user>@<host>
```

### Target PC — Disable Temporary SSH (Optional, Run as Administrator on Target)

```powershell
# Clear temporary password back to blank (only if the account originally had no password)
Set-LocalUser -Name "<username>" -Password ([securestring]::new())

# Stop and disable OpenSSH Server
Stop-Service sshd
Set-Service -Name sshd -StartupType Disabled
```
