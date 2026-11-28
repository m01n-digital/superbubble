#!/usr/bin/env bash
# Prüft die Zustandslogik der Diktier-Taste (Sources/HotkeyMonitor.swift) mit synthetischen Ereignisfolgen.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="${1:-/tmp/superbubble-work/hotkeycheck}"
mkdir -p "$WORK"
swiftc -O -swift-version 5 "$HERE/../../Sources/HotkeyMonitor.swift" "$HERE/../../Sources/L10n.swift" "$HERE/main.swift" -o "$WORK/hotkeycheck" -framework Cocoa
"$WORK/hotkeycheck"
