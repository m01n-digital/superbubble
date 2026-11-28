#!/usr/bin/env bash
# Native Metal-Prüfung des 3D-Rahmen- & Notch-Schattens auf der Figur: kein äußerer Schatten (Silhouette und Außenpixel
# exakt wie die Referenz), Bitgleichheit im Aus-Zustand, gekrümmte Schattengrenze auf der Lichtseite, richtungsabhängige
# Umgebungsverdeckung auf der Schattenseite, offene Menüleiste neben der Notch, Extremposen ohne NaN/Inf, GPU-Zeit.
# Aufruf: run.sh [arbeitsordner] [referenz-commit]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
WORK="${1:-/tmp/superbubble-work/randschattencheck/randschatten}"
REF="${2:-c76578b}"
mkdir -p "$WORK/src" "$WORK/frames"
cp "$HERE/main.swift" "$WORK/src/main.swift"   # Anweisungen auf oberster Ebene nur in main.swift erlaubt
git -C "$ROOT" show "$REF:Resources/Shaders.metal" > "$WORK/Shaders-referenz.metal"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$ROOT/Sources/OverlayController.swift" \
  "$ROOT/Sources/BubbleRenderer.swift" "$HERE/Comparisons.swift" "$ROOT/tools/notchcheck/scenes.swift" "$WORK/src/main.swift" -o "$WORK/randschattencheck" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore
"$WORK/randschattencheck" check "$ROOT/Resources/Shaders.metal" "$WORK/Shaders-referenz.metal" "$WORK/frames"
