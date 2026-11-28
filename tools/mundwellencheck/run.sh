#!/usr/bin/env bash
# Mundwellen-Gegenprobe (ohne App-Start, ohne Fenster): Sprach-/Silben-/Schrei-Ripples entstehen an allen 8 Positionen exakt
# auf der gerenderten Mundmitte (Shader-Formeln aus faceMask unabhängig nachgerechnet) und kleben dort, solange sie laufen;
# Maus-Ripples und alle übrigen Uniforms bleiben bitgleich zum Original-Ursprung.
# Aufruf: run.sh [arbeitsordner]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
WORK="${1:-/tmp/superbubble-work/mundwellencheck}"
mkdir -p "$WORK/src"
cp "$HERE/main.swift" "$WORK/src/main.swift"   # Anweisungen auf oberster Ebene nur in main.swift erlaubt
swiftc -O -swift-version 5 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$WORK/src/main.swift" -o "$WORK/mundwellencheck"
"$WORK/mundwellencheck"
