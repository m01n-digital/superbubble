#!/usr/bin/env bash
# Umziehen per ⌥ + Ziehen (Saugnapf) prüfen, ohne die Lab-App zu starten:
#  1. Rechnung: ohne ⌥ nie lösen (auch sehr weit), mit ⌥ Zuggrenze (Antippen/kurz = elastisch, weit = lösen), ⌥ erst beim Ziehen, Zielfeld für alle 8 Positionen auf mehreren Bildschirmen
#     (auch negative/versetzte Koordinaten und Lücken), Abbruch, Speichern nur ungesperrt.
#  2. Echter OverlayController + Renderer mit geskriptetem Zeiger (zeigt das eigene Testpanel und die Ziel-Marke kurz):
#     weites Ziehen ohne ⌥, kurzes Ziehen, Diktier-Taste (⌘ Rechts, ⌥ Rechts, Fn) beim Umziehen, Umziehen auf demselben und (ab zwei Bildschirmen) auf einen anderen Bildschirm, Rückzug, Esc, Zero-Idle.
#     Gespeichert wird nur in eine eigene, danach gelöschte Test-Domain – nie in die Lab-Einstellungen.
# Aufruf: run.sh [arbeitsordner]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
WORK="${1:-/tmp/superbubble-work/umziehcheck}"
mkdir -p "$WORK/src"
cp "$HERE/main.swift" "$WORK/src/main.swift"   # Anweisungen auf oberster Ebene nur in main.swift erlaubt
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$ROOT/Sources/OverlayController.swift" "$ROOT/Sources/MicrophoneWarningOverlay.swift" "$ROOT/Sources/FreeBubbleStyle.swift" "$ROOT/Sources/FlatStyles.swift" "$ROOT/Sources/FreeBubbleSim.swift" "$ROOT/Sources/FreeBubbleRenderer.swift" \
  "$ROOT/Sources/BubbleRenderer.swift" "$ROOT/Sources/HotkeyMonitor.swift" "$ROOT/Sources/MemoryDefaults.swift" "$WORK/src/main.swift" -o "$WORK/umziehcheck" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore
"$WORK/umziehcheck" "$ROOT/Resources/Shaders.metal" "$WORK"
