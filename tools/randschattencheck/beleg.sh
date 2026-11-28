#!/usr/bin/env bash
# Belegbögen aus dem echten Metal-Renderer: Referenz, alter 2D-Verlauf (23e486a) und neuer 3D-Rahmen- & Notch-Schatten.
# Schreibt positionen-{fenster-hell,editor-dunkel,schreibtisch}.png, farben-{fenster-hell,editor-dunkel}.png und
# nahaufnahme-{fenster-hell,editor-dunkel}.png in den Ausgabeordner; führt dabei alle Prüfungen von run.sh mit aus.
# Aufruf: beleg.sh [ausgabeordner] [arbeitsordner] [referenz-commit]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="${1:-/tmp/superbubble-work/randschattencheck/belege}"
WORK="${2:-/tmp/superbubble-work/randschattencheck/beleglauf}"
REF="${3:-c76578b}"
# Interner Beleg: braucht nicht veröffentlichte Entwicklungsstände (nicht im öffentlichen Prüfangebot).
for c in "$REF" 23e486a; do
  git -C "$ROOT" cat-file -e "$c" 2>/dev/null || {
    echo "randschattencheck/beleg.sh: Vorher/Nachher-Beleg gegen den Entwicklungsstand $c, der nicht Teil dieses Repositorys ist (interne Prüfung)." >&2; exit 3; }
done
mkdir -p "$WORK/src" "$WORK/frames"
cp "$HERE/main.swift" "$WORK/src/main.swift"
git -C "$ROOT" show "$REF:Resources/Shaders.metal" > "$WORK/Shaders-referenz.metal"
git -C "$ROOT" show "23e486a:Resources/Shaders.metal" > "$WORK/Shaders-23e486a.metal"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$ROOT/Sources/OverlayController.swift" \
  "$ROOT/Sources/BubbleRenderer.swift" "$HERE/Comparisons.swift" "$ROOT/tools/notchcheck/scenes.swift" "$WORK/src/main.swift" -o "$WORK/randschatten-beleg" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore
"$WORK/randschatten-beleg" beleg "$ROOT/Resources/Shaders.metal" "$WORK/Shaders-referenz.metal" "$WORK/frames" "$OUT" "$WORK/Shaders-23e486a.metal" "$REF"
