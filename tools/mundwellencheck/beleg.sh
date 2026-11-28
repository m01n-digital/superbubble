#!/usr/bin/env bash
# Sichtbeleg Mundwellen (kein App-Start, kein sichtbares Fenster): rendert mit dem echten Renderer/Shader je Position eine
# Schrei-Silbe und zeigt die Welle als Differenzbild (Frame mit minus ohne Ripple-Uniforms) – jetzt (Mund) und vorher
# (Original-Ursprung, gleiche Physik). Aufruf: beleg.sh [ausgabe.png] [arbeitsordner]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="${1:-/tmp/superbubble-work/mundwellencheck/mundwellen-beleg.png}"
WORK="${2:-/tmp/superbubble-work/mundwellencheck/mundwellen-beleg}"
mkdir -p "$WORK/src"
cp "$HERE/beleg_main.swift" "$WORK/src/main.swift"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$ROOT/Sources/BubbleRenderer.swift" \
  "$WORK/src/main.swift" -o "$WORK/mundwellen-beleg" -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore
"$WORK/mundwellen-beleg" "$ROOT/Resources/Shaders.metal" "$WORK" "$OUT"
