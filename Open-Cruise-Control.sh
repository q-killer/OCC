#!/bin/sh
# Open Cruise Control for macOS and Linux: opens its page in your browser. Runs as you (no sudo/root).
# Uses the kit's own PowerShell from bin/<system>/pwsh (setup-platform.ps1 puts it there), else one already installed.
KIT="$(cd "$(dirname "$0")" && pwd)"
case "$(uname -s)" in Darwin) OS=macos ;; Linux) OS=linux ;; *) echo "Unsupported system: $(uname -s)"; exit 1 ;; esac
case "$(uname -m)" in arm64|aarch64) ARCH=arm64 ;; *) ARCH=x64 ;; esac
BIN="$KIT/bin/$OS-$ARCH"
if [ "$OS" = macos ] && [ -d "$BIN" ]; then
  # Files copied onto a stick can carry Apple's "downloaded" mark, and Apple Silicon refuses programs with no signature
  # at all. Clear the mark and give unsigned programs a local (ad-hoc) signature. The download checksums were checked
  # by setup-platform.ps1; this changes nothing about what the programs are.
  xattr -dr com.apple.quarantine "$BIN" 2>/dev/null
  if [ ! -f "$BIN/.prepared" ]; then
    find "$BIN" -type f \( -perm -u+x -o -name '*.dylib' \) 2>/dev/null | while read -r f; do
      codesign -v "$f" 2>/dev/null || codesign -s - --force "$f" 2>/dev/null
    done
    touch "$BIN/.prepared" 2>/dev/null
  fi
fi
PWSH="$(find "$BIN/pwsh" -maxdepth 3 -type f -name pwsh 2>/dev/null | sort | tail -n 1)"
[ -n "$PWSH" ] && chmod u+x "$PWSH" 2>/dev/null
[ -z "$PWSH" ] && PWSH="$(command -v pwsh)"
if [ -z "$PWSH" ]; then
  echo "PowerShell for $OS-$ARCH isn't on the stick yet. On any computer, run: setup-platform.ps1 -Targets $OS-$ARCH"
  exit 1
fi
exec "$PWSH" -NoProfile -File "$KIT/openadapt/frontdoor.ps1" "$@"
