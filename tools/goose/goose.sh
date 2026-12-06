#!/bin/sh
# Goose on macOS/Linux, using the kit's PowerShell. Same options as goose.bat.
KIT="$(cd "$(dirname "$0")/../.." && pwd)"
case "$(uname -s)" in Darwin) OS=macos ;; *) OS=linux ;; esac
case "$(uname -m)" in arm64|aarch64) ARCH=arm64 ;; *) ARCH=x64 ;; esac
PWSH="$(find "$KIT/bin/$OS-$ARCH/pwsh" -maxdepth 3 -type f -name pwsh 2>/dev/null | sort | tail -n 1)"
[ -z "$PWSH" ] && PWSH="$(command -v pwsh)"
exec "$PWSH" -NoProfile -File "$(dirname "$0")/goose.ps1" "$@"
