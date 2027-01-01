#!/usr/bin/env bash
# Native Metal-Prüfung des 3D-Rahmen- & Notch-Schattens auf der Figur: kein äußerer Schatten (Silhouette und Außenpixel
# exakt wie die Referenz), Bitgleichheit im Aus-Zustand, gekrümmte Schattengrenze auf der Lichtseite, richtungsabhängige
# Umgebungsverdeckung auf der Schattenseite, offene Menüleiste neben der Notch, Extremposen ohne NaN/Inf, GPU-Zeit.
# Referenz: Shader aus Git, Standard: veröffentlichter Stand 0.3.1 (Commit 5f87529).
# Aufruf: run.sh [arbeitsordner] [referenz-commit]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
WORK="${1:-/tmp/superbubble-work/randschattencheck/randschatten}"
REF="${2:-5f87529}"
git -C "$ROOT" cat-file -e "$REF:Resources/Shaders.metal" 2>/dev/null || {
  echo "FEHLER: Referenzstand $REF ist in diesem Repository nicht vorhanden. Einen vorhandenen Commit als 2. Argument angeben." >&2; exit 3; }
mkdir -p "$WORK/src" "$WORK/frames"
cp "$HERE/main.swift" "$WORK/src/main.swift"   # Anweisungen auf oberster Ebene nur in main.swift erlaubt
git -C "$ROOT" show "$REF:Resources/Shaders.metal" > "$WORK/Shaders-referenz.metal"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$ROOT/Sources/OverlayController.swift" "$ROOT/Sources/MicrophoneWarningOverlay.swift" "$ROOT/Sources/FreeBubbleStyle.swift" "$ROOT/Sources/FlatStyles.swift" "$ROOT/Sources/FreeBubbleSim.swift" "$ROOT/Sources/FreeBubbleRenderer.swift" \
  "$ROOT/Sources/BubbleRenderer.swift" "$HERE/Comparisons.swift" "$ROOT/tools/notchcheck/scenes.swift" "$WORK/src/main.swift" -o "$WORK/randschattencheck" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore
"$WORK/randschattencheck" check "$ROOT/Resources/Shaders.metal" "$WORK/Shaders-referenz.metal" "$WORK/frames"
