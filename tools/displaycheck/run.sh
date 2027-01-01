#!/usr/bin/env bash
# Prüfung der Display-/Zeitschritt-Korrektur (18.11.2026) am App-Code, ohne die Lab-App zu starten oder ein Fenster zu zeigen.
# Kompiliert OverlayController/BubbleSim/BubbleRenderer unverändert mit dem Prüfprogramm (gleiche swiftc-Optionen wie build.sh).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/../../Sources"
WORK="${DISPLAYCHECK_WORK:-/tmp/superbubble-work/displaycheck/pruefung}"
mkdir -p "$WORK/src"
cp "$HERE/main.swift" "$WORK/src/main.swift"   # Anweisungen auf oberster Ebene nur in main.swift erlaubt
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
  "$SRC/OverlayController.swift" "$SRC/MicrophoneWarningOverlay.swift" "$SRC/FreeBubbleStyle.swift" "$SRC/FlatStyles.swift" "$SRC/FreeBubbleSim.swift" "$SRC/FreeBubbleRenderer.swift" "$SRC/BubbleSim.swift" "$SRC/L10n.swift" "$SRC/BubbleRenderer.swift" "$WORK/src/main.swift" \
  -o "$WORK/displaycheck" -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore
"$WORK/displaycheck" "$HERE/../../Resources/Shaders.metal"
