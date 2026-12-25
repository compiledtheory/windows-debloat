#!/usr/bin/env bash
# Helper to run a local PowerShell script on a remote Windows host over an SSH
# ControlMaster socket. Automatically chooses UTF-16LE Base64 -EncodedCommand
# (when <= 7500 chars) or uploads to %TEMP%, executes, and deletes the temp copy.
#
# Usage:
#   ./run-remote-ps1.sh <user@host> <script.ps1> [extra powershell args...]
#
# Prerequisites (run once in your local terminal to authenticate):
#   ssh -MNf -o ControlPath=/tmp/ssh-win-audit.sock <user@host>

set -euo pipefail

if [[ $# -lt 2 ]]; then
    echo "Usage: $0 <user@host> <script.ps1> [script-args...]" >&2
    exit 1
fi

TARGET="$1"
SCRIPT="$2"
shift 2
SOCK="${SSH_CONTROL_PATH:-/tmp/ssh-win-audit.sock}"

if [[ ! -S "$SOCK" ]]; then
    echo "SSH control socket not found at $SOCK." >&2
    echo "Open it first in your local terminal:" >&2
    echo "  ssh -MNf -o ControlPath=$SOCK $TARGET" >&2
    exit 1
fi

if [[ ! -f "$SCRIPT" ]]; then
    echo "Script not found: $SCRIPT" >&2
    exit 1
fi

if [[ $# -eq 0 ]]; then
    B64=$(python3 -c 'import base64,sys; print(base64.b64encode(open(sys.argv[1],"rb").read().decode("utf-8").encode("utf-16le")).decode())' "$SCRIPT")
    if [[ ${#B64} -le 7500 ]]; then
        exec ssh -o ControlPath="$SOCK" -o BatchMode=yes "$TARGET" \
            "powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand $B64"
    fi
fi

# Fallback for larger scripts or scripts with parameters: copy to %TEMP%, run, delete
REMOTE_NAME="ag_tmp_$(date +%s)_$$.ps1"
scp -q -o ControlPath="$SOCK" -o BatchMode=yes "$SCRIPT" "${TARGET}:%TEMP%/${REMOTE_NAME}" 2>/dev/null || {
    # Windows OpenSSH sftp/scp prefers C:/Windows/Temp or user home relative path
    scp -q -o ControlPath="$SOCK" -o BatchMode=yes "$SCRIPT" "${TARGET}:${REMOTE_NAME}"
    ssh -o ControlPath="$SOCK" -o BatchMode=yes "$TARGET" \
        "powershell -NoProfile -ExecutionPolicy Bypass -File %USERPROFILE%\\${REMOTE_NAME} $* & del /f /q %USERPROFILE%\\${REMOTE_NAME}"
    exit 0
}
ssh -o ControlPath="$SOCK" -o BatchMode=yes "$TARGET" \
    "powershell -NoProfile -ExecutionPolicy Bypass -File %TEMP%\\${REMOTE_NAME} $* & del /f /q %TEMP%\\${REMOTE_NAME}"
