#!/usr/bin/env bash
# Optik-Prüfung (Götterspeise, Lichtquelle L3, Durchklick, Mac-Einschätzung, Zero-Idle & Datenschutz):
#  1. Mac-Einstufung rein rechnerisch (M5 Max, M3 Pro, M2, M1 8 GB, Intel, Stromsparmodus) und Texte DE/EN.
#  2. Licht: Standard bitgleich zur Shader-Referenz (Standard a3bdfb6), L3 Auto-Kante (Rahmenschatten da, Kopf hell und
#     glänzend), 360°-Sweep ohne NaN/Inf, 0 Außenpixel.
#  3. F3 · Knall-Neon: Brechung, Farbe, Transmission und Tintenkerne über Fenster, Editor und Browser;
#     ohne Hintergrund deckendes klassisches Gel. MSL-Kompatibilität 3.0 bis 3.2.
#  4. Durchklick: Logik und echtes Testpanel mit geskriptetem Zeiger (Panel erscheint kurz); Aufnahme-Entscheidungen im
#     Probelauf (ScreenCaptureKit wird nie aufgerufen, kein Systemdialog).
#  5. Quellprüfung: ScreenCaptureKit und Rechte-Anfrage nur in BackdropCapture.swift, nie im Testlauf.
#  8. Eigene Farbe (Farb-ID 6): 6 feste Farben bitgleich zum Shader vor der eigenen Farbe (4e4b286), Wunschfarben ohne NaN/Inf
#     und Außenpixel, lesbares Gesicht, Hex-Validierung.
# Aufruf: run.sh [arbeitsordner] [referenz-commit]        Belege: run.sh belege [ausgabeordner]
#         Nur Teil 8: run.sh eigenefarbe-check [arbeitsordner]   Vergleichsbogen: run.sh eigenefarbe [ausgabeordner]
# Der Vergleichslauf (check) und `eigenefarbe-check` sind interne Regressionsprüfungen: Sie brauchen die nicht veröffentlichten
# Entwicklungsstände (a3bdfb6, 4e367fe, 4e4b286) sowie F3.metal und sind nicht Teil des öffentlichen Prüfangebots.
# `run.sh belege` und `run.sh eigenefarbe` brauchen nichts davon.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
MODE=check
if [[ "${1:-}" == "belege" || "${1:-}" == "eigenefarbe" || "${1:-}" == "eigenefarbe-check" ]]; then MODE="$1"; shift; fi
WORK="${1:-${OPTIKCHECK_WORK:-${OPTIKCHECK_WORK_DIR:-/tmp/superbubble-work/optikcheck}}}"
REF="${2:-a3bdfb6}"
case "$WORK" in /tmp/?*|/private/tmp/?*) ;; *) echo "FEHLER: Arbeitsordner muss unter /tmp liegen: $WORK" >&2; exit 2 ;; esac
mkdir -p "$WORK/src"
cp "$HERE/main.swift" "$WORK/src/main.swift"   # Anweisungen auf oberster Ebene nur in main.swift erlaubt
if [[ "$MODE" == check || "$MODE" == eigenefarbe-check ]]; then
  for c in "$REF" 4e367fe 4e4b286; do
    git -C "$ROOT" cat-file -e "$c:Resources/Shaders.metal" 2>/dev/null || {
      echo "optikcheck: Der Vergleichslauf braucht den Entwicklungsstand $c, der nicht Teil dieses Repositorys ist (interne Prüfung)." >&2
      echo "            Ohne Entwicklungs-Historie verfügbar: run.sh belege [ausgabeordner]" >&2; exit 3; }
  done
  git -C "$ROOT" show "$REF:Resources/Shaders.metal" > "$WORK/Shaders-referenz.metal"
  git -C "$ROOT" show "4e367fe:Resources/Shaders.metal" > "$WORK/Shaders-D1.metal"
  git -C "$ROOT" show "4e4b286:Resources/Shaders.metal" > "$WORK/Shaders-vor-eigener-farbe.metal"   # Stand vor Farb-ID 6
fi
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$ROOT/Sources/OverlayController.swift" "$ROOT/Sources/MicrophoneWarningOverlay.swift" "$ROOT/Sources/FreeBubbleStyle.swift" "$ROOT/Sources/FlatStyles.swift" "$ROOT/Sources/FreeBubbleSim.swift" "$ROOT/Sources/FreeBubbleRenderer.swift" \
  "$ROOT/Sources/BubbleRenderer.swift" "$ROOT/Sources/MacCapability.swift" "$ROOT/Sources/BackdropCapture.swift" \
  "$ROOT/Sources/MemoryDefaults.swift" "$HERE/d2.swift" "$HERE/surfaces.swift" "$HERE/belege.swift" "$HERE/eigenefarbe.swift" "$WORK/src/main.swift" -o "$WORK/optikcheck" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore -framework ScreenCaptureKit -framework IOKit
if [[ "${DETERMINISMUS:-}" == 1 ]]; then "$WORK/optikcheck" determinismus "$ROOT/Resources/Shaders.metal" "$WORK"; exit 0; fi
if [[ "${PROBE:-}" == 1 ]]; then "$WORK/optikcheck" probe "$ROOT/Resources/Shaders.metal" "$WORK"; exit 0; fi
if [[ "$MODE" == belege || "$MODE" == eigenefarbe ]]; then
  "$WORK/optikcheck" "$MODE" "$ROOT/Resources/Shaders.metal" "$WORK"
elif [[ "$MODE" == eigenefarbe-check ]]; then
  "$WORK/optikcheck" eigenefarbe-check "$ROOT/Resources/Shaders.metal" "$WORK/Shaders-vor-eigener-farbe.metal"
else
  # Das separate Prüfwerkzeug verwendet die MSL-3.2-API ab macOS 15. Die App selbst zielt auf macOS 14.
  if [[ "$(sw_vers -productVersion)" == 14.* ]]; then
    echo "macOS 14: Der zusätzliche MSL-3.0–3.2-Prüflauf benötigt einen Prüf-Mac ab macOS 15."
  else
    swiftc -O "$ROOT/Packaging/check-msl-compat.swift" -o "$WORK/check-msl-compat" -framework Metal
    for version in 3.0 3.1 3.2; do
      for macros in '' 'SUPERBUBBLE_EMPTY_PASS=1' 'SUPERBUBBLE_EMPTY_PASS=1,SUPERBUBBLE_CUSTOM_PASS=1'; do
        "$WORK/check-msl-compat" "$version" "$macros" "$ROOT/Resources/Shaders.metal"
      done
    done
  fi
  # Die F3-Referenz (frühere Shader-Fassung) ist nicht Teil dieses Repositorys; Pfad über OPTIKCHECK_F3_REFERENCE angeben.
  F3_REF="${OPTIKCHECK_F3_REFERENCE:-}"
  [[ -n "$F3_REF" && -f "$F3_REF" ]] || { echo "optikcheck: OPTIKCHECK_F3_REFERENCE (F3.metal, SHA-256 8ef8189b…) fehlt; Vergleichslauf übersprungen." >&2; exit 2; }
  digest="$(shasum -a 256 "$F3_REF" | cut -d' ' -f1)"
  [[ "$digest" == "8ef8189b9e7e88501fa960fa33d7784c56c15009eebf76ead392e40afaf3e273" ]] || { echo "Falsche F3-Referenz" >&2; exit 2; }
  "$WORK/optikcheck" check "$ROOT/Resources/Shaders.metal" "$WORK/Shaders-referenz.metal" "$WORK" "$ROOT/Sources" "$F3_REF" \
    "$WORK/Shaders-vor-eigener-farbe.metal"
fi
