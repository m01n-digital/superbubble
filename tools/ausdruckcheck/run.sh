#!/usr/bin/env bash
# Prüft die Ausdrucks-Kennwerte aus Sources/AudioCapture.swift (Wut/Schreien, Flüstern) mit synthetischen Signalen.
# Kein Mikrofon, keine Engine, kein Fenster: die Puffer gehen direkt in die produktive Verarbeitung.
# Leises, langsames Sprechen zusätzlich durch BubbleSim bis zur Mundhöhe (Formel aus faceMask in Shaders.metal).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="${1:-/tmp/superbubble-work/ausdruckcheck}"
mkdir -p "$WORK/src"
cp "$HERE/main.swift" "$WORK/src/main.swift"   # Anweisungen auf oberster Ebene nur in main.swift erlaubt
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$HERE/../../Sources/AudioCapture.swift" "$HERE/../../Sources/L10n.swift" "$HERE/../../Sources/BubbleSim.swift" "$WORK/src/main.swift" \
  -o "$WORK/ausdruckcheck" -framework AVFoundation -framework Accelerate
"$WORK/ausdruckcheck"
