#!/usr/bin/env bash
# MacBook-Notch für oben-mitte prüfen (ohne App-Start, auch auf einem Mac ohne Notch-Display):
#  1. Rechnung: Notch-Erkennung (MacBook 14"/16", externer Monitor, versetzter Zweitbildschirm), Panel bündig unter der
#     Notch und nichts links/rechts davon, die anderen 7 Positionen unverändert, Bildschirmwechsel, Ziel-Marke, Umzieh-Ziel,
#     Shader-Uniform nur bei oben-mitte mit Notch.
#  2. Echter Renderer/Shader offscreen: Körperansatz an der Notch-Kante innerhalb der Notch (Auftauchen, Plappern, Grübeln,
#     Schreien, Ziehen), Kontaktschatten messbar, ohne Notch bitgleich zur Shader-Referenz (Git, Standard: veröffentlichter Stand
#     0.3.1, Commit 5f87529).
#  3. Echter OverlayController mit nachgestellter Notch (zeigt das eigene Testpanel kurz): Platzierung, Notch weg/wieder da,
#     Positionswechsel, Zero-Idle.
# Aufruf: run.sh [arbeitsordner] [referenz-commit]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
WORK="${1:-/tmp/superbubble-work/notchcheck}"
REF="${2:-5f87529}"
git -C "$ROOT" cat-file -e "$REF:Resources/Shaders.metal" 2>/dev/null || {
  echo "FEHLER: Referenzstand $REF ist in diesem Repository nicht vorhanden. Einen vorhandenen Commit als 2. Argument angeben." >&2; exit 3; }
mkdir -p "$WORK/src" "$WORK/frames"
cp "$HERE/main.swift" "$WORK/src/main.swift"   # Anweisungen auf oberster Ebene nur in main.swift erlaubt
git -C "$ROOT" show "$REF:Resources/Shaders.metal" > "$WORK/Shaders-referenz.metal"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$ROOT/Sources/OverlayController.swift" "$ROOT/Sources/MicrophoneWarningOverlay.swift" "$ROOT/Sources/FreeBubbleStyle.swift" "$ROOT/Sources/FlatStyles.swift" "$ROOT/Sources/FreeBubbleSim.swift" "$ROOT/Sources/FreeBubbleRenderer.swift" \
  "$ROOT/Sources/BubbleRenderer.swift" "$HERE/scenes.swift" "$WORK/src/main.swift" -o "$WORK/notchcheck" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore
"$WORK/notchcheck" check "$ROOT/Resources/Shaders.metal" "$WORK/Shaders-referenz.metal" "$WORK/frames"
