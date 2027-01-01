#!/usr/bin/env bash
# Positions-Gegenprobe (ohne App-Start; Teil 1 und 2 ohne Fenster):
#  1. unten-rechts bitgleich: dasselbe Ausdrucks-Szenario durch BubbleSim vom Referenzstand (Git, Standard: veröffentlichter
#     Stand 0.3.1, Commit 5f87529) und vom aktuellen Stand; alle Original-Uniforms (25 float4) müssen in jedem Frame Bit für Bit gleich sein.
#     Der aktuelle Stand läuft dafür mit Original-Ursprung der Sprach-Ripples (-D NEU_API); die Mund-Ripples prüft
#     tools/mundwellencheck, das Umziehen tools/umziehcheck.
#  2. Geometrie aller 8 Positionen (Panel, Kante, Bildschirmwechsel, Gesicht, Symbole, Wut-Ader/Dampf, Ziehen).
#  3. Echter Bildschirmwechsel des sichtbaren Panels (ab zwei Bildschirmen; das eigene Testpanel erscheint kurz).
# Aufruf: run.sh [arbeitsordner] [referenz-commit]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
WORK="${1:-/tmp/superbubble-work/positionscheck}"
REF="${2:-5f87529}"
git -C "$ROOT" cat-file -e "$REF:Sources/BubbleSim.swift" 2>/dev/null || {
  echo "FEHLER: Referenzstand $REF ist in diesem Repository nicht vorhanden. Einen vorhandenen Commit als 2. Argument angeben." >&2; exit 3; }
mkdir -p "$WORK/ref" "$WORK/neu" "$WORK/geo"
git -C "$ROOT" show "$REF:Sources/BubbleSim.swift" > "$WORK/ref/BubbleSim.swift"
# Referenzstände ab den 8 Positionen brauchen L10n.swift (aus demselben Stand), ab den Mund-Ripples die neue API (-D NEU_API).
REF_SRC=("$WORK/ref/BubbleSim.swift"); REF_FLAGS=()
if grep -q 'L10n\.' "$WORK/ref/BubbleSim.swift"; then
  git -C "$ROOT" show "$REF:Sources/L10n.swift" > "$WORK/ref/L10n.swift"; REF_SRC+=("$WORK/ref/L10n.swift")
fi
grep -q 'speechRipplesAtMouth' "$WORK/ref/BubbleSim.swift" && REF_FLAGS=(-D NEU_API)
cp "$HERE/trace_main.swift" "$WORK/ref/main.swift"
cp "$HERE/trace_main.swift" "$WORK/neu/main.swift"
swiftc -O -swift-version 5 "${REF_FLAGS[@]+"${REF_FLAGS[@]}"}" "${REF_SRC[@]}" "$WORK/ref/main.swift" -o "$WORK/ref/trace"
swiftc -O -swift-version 5 -D NEU_API "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$WORK/neu/main.swift" -o "$WORK/neu/trace"
"$WORK/ref/trace" "$WORK/ref/trace.txt"
"$WORK/neu/trace" "$WORK/neu/trace.txt"
if cmp -s "$WORK/ref/trace.txt" "$WORK/neu/trace.txt"; then
  echo "OK: unten-rechts bitgleich zum Referenzstand $REF ($(wc -l < "$WORK/neu/trace.txt" | tr -d ' ') Frames, $(shasum -a 256 "$WORK/neu/trace.txt" | cut -c1-16))"
else
  echo "FEHLER: unten-rechts weicht vom Referenzstand $REF ab:"; cmp "$WORK/ref/trace.txt" "$WORK/neu/trace.txt" || true; exit 1
fi
cp "$HERE/geo_main.swift" "$WORK/geo/main.swift"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$ROOT/Sources/OverlayController.swift" "$ROOT/Sources/MicrophoneWarningOverlay.swift" "$ROOT/Sources/FreeBubbleStyle.swift" "$ROOT/Sources/FlatStyles.swift" "$ROOT/Sources/FreeBubbleSim.swift" "$ROOT/Sources/FreeBubbleRenderer.swift" \
  "$ROOT/Sources/BubbleRenderer.swift" "$WORK/geo/main.swift" -o "$WORK/geo/positionscheck" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore
"$WORK/geo/positionscheck"
# 3. Echter Bildschirmwechsel des sichtbaren Panels (nur mit mindestens zwei Bildschirmen; zeigt das eigene Testpanel kurz).
mkdir -p "$WORK/wechsel"
cp "$HERE/wechsel_main.swift" "$WORK/wechsel/main.swift"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$ROOT/Sources/OverlayController.swift" "$ROOT/Sources/MicrophoneWarningOverlay.swift" "$ROOT/Sources/FreeBubbleStyle.swift" "$ROOT/Sources/FlatStyles.swift" "$ROOT/Sources/FreeBubbleSim.swift" "$ROOT/Sources/FreeBubbleRenderer.swift" \
  "$ROOT/Sources/BubbleRenderer.swift" "$WORK/wechsel/main.swift" -o "$WORK/wechsel/positionscheck-wechsel" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore
"$WORK/wechsel/positionscheck-wechsel" "$ROOT/Resources/Shaders.metal"
