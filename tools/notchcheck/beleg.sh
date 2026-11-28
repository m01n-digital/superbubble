#!/usr/bin/env bash
# Sichtbeleg oben-mitte (MacBook-Notch) und unten-mitte (kein App-Start, kein sichtbares Fenster): echter Renderer/Shader
# unter einer gezeichneten MacBook-Menüleiste mit Notch – Ruhe, Plappern, Grübeln, Schreien, Ziehen, alle Farben, Lupe,
# externer Monitor, unten-mitte; dazu „vorher“ aus dem alten Stand (Standard 7103c07) mit denselben Eingaben.
# Aufruf: beleg.sh [ausgabe.png] [arbeitsordner] [vorher-commit]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="${1:-/tmp/superbubble-work/notchcheck/notch-beleg.png}"
WORK="${2:-/tmp/superbubble-work/notchcheck/notch-beleg}"
BEFORE="${3:-7103c07}"
# Interner Beleg: braucht nicht veröffentlichte Entwicklungsstände (nicht im öffentlichen Prüfangebot).
for c in 489d38a "$BEFORE"; do
  git -C "$ROOT" cat-file -e "$c" 2>/dev/null || {
    echo "notchcheck/beleg.sh: Vorher/Nachher-Beleg gegen den Entwicklungsstand $c, der nicht Teil dieses Repositorys ist (interne Prüfung)." >&2; exit 3; }
done
mkdir -p "$WORK/src" "$WORK/frames" "$WORK/vorher"
cp "$HERE/main.swift" "$WORK/src/main.swift"
git -C "$ROOT" show "489d38a:Resources/Shaders.metal" > "$WORK/Shaders-referenz.metal"
# Vorher: gleiche Szenen durch den alten BubbleSim-Stand
git -C "$ROOT" show "$BEFORE:Sources/BubbleSim.swift" > "$WORK/vorher/BubbleSim.swift"
cp "$HERE/dump_main.swift" "$WORK/vorher/main.swift"
swiftc -O -swift-version 5 "$WORK/vorher/BubbleSim.swift" "$HERE/scenes.swift" "$WORK/vorher/main.swift" -o "$WORK/vorher/dump"
"$WORK/vorher/dump" "$WORK/vorher/uniforms.txt"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$ROOT/Sources/OverlayController.swift" \
  "$ROOT/Sources/BubbleRenderer.swift" "$HERE/scenes.swift" "$WORK/src/main.swift" -o "$WORK/notch-beleg" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore
"$WORK/notch-beleg" beleg "$ROOT/Resources/Shaders.metal" "$WORK/Shaders-referenz.metal" "$WORK/frames" "$OUT" "$WORK/vorher/uniforms.txt"
