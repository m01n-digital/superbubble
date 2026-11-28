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
# Aufruf: run.sh [arbeitsordner] [referenz-commit]        Belege: run.sh belege [ausgabeordner]
# Der Vergleichslauf (check) ist eine interne Regressionsprüfung: Er braucht die nicht veröffentlichten Entwicklungsstände
# a3bdfb6 und 4e367fe sowie F3.metal und ist nicht Teil des öffentlichen Prüfangebots. `run.sh belege` braucht nichts davon.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
MODE=check
if [[ "${1:-}" == "belege" ]]; then MODE=belege; shift; fi
WORK="${1:-${OPTIKCHECK_WORK:-${OPTIKCHECK_WORK_DIR:-/tmp/superbubble-work/optikcheck}}}"
REF="${2:-a3bdfb6}"
case "$WORK" in /tmp/?*|/private/tmp/?*) ;; *) echo "FEHLER: Arbeitsordner muss unter /tmp liegen: $WORK" >&2; exit 2 ;; esac
mkdir -p "$WORK/src"
cp "$HERE/main.swift" "$WORK/src/main.swift"   # Anweisungen auf oberster Ebene nur in main.swift erlaubt
if [[ "$MODE" == check ]]; then
  for c in "$REF" 4e367fe; do
    git -C "$ROOT" cat-file -e "$c:Resources/Shaders.metal" 2>/dev/null || {
      echo "optikcheck: Der Vergleichslauf braucht den Entwicklungsstand $c, der nicht Teil dieses Repositorys ist (interne Prüfung)." >&2
      echo "            Ohne Entwicklungs-Historie verfügbar: run.sh belege [ausgabeordner]" >&2; exit 3; }
  done
  git -C "$ROOT" show "$REF:Resources/Shaders.metal" > "$WORK/Shaders-referenz.metal"
  git -C "$ROOT" show "4e367fe:Resources/Shaders.metal" > "$WORK/Shaders-D1.metal"
fi
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$ROOT/Sources/BubbleSim.swift" "$ROOT/Sources/L10n.swift" "$ROOT/Sources/OverlayController.swift" \
  "$ROOT/Sources/BubbleRenderer.swift" "$ROOT/Sources/MacCapability.swift" "$ROOT/Sources/BackdropCapture.swift" \
  "$ROOT/Sources/MemoryDefaults.swift" "$HERE/d2.swift" "$HERE/surfaces.swift" "$HERE/belege.swift" "$WORK/src/main.swift" -o "$WORK/optikcheck" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore -framework ScreenCaptureKit -framework IOKit
if [[ "${DETERMINISMUS:-}" == 1 ]]; then "$WORK/optikcheck" determinismus "$ROOT/Resources/Shaders.metal" "$WORK"; exit 0; fi
if [[ "${PROBE:-}" == 1 ]]; then "$WORK/optikcheck" probe "$ROOT/Resources/Shaders.metal" "$WORK"; exit 0; fi
if [[ "$MODE" == belege ]]; then
  "$WORK/optikcheck" belege "$ROOT/Resources/Shaders.metal" "$WORK"
else
  # Das separate Prüfwerkzeug verwendet die MSL-3.2-API ab macOS 15. Die App selbst zielt auf macOS 14.
  if [[ "$(sw_vers -productVersion)" == 14.* ]]; then
    echo "macOS 14: Der zusätzliche MSL-3.0–3.2-Prüflauf benötigt einen Prüf-Mac ab macOS 15."
  else
    swiftc -O "$ROOT/Packaging/check-msl-compat.swift" -o "$WORK/check-msl-compat" -framework Metal
    for version in 3.0 3.1 3.2; do
      "$WORK/check-msl-compat" "$version" '' "$ROOT/Resources/Shaders.metal"
    done
  fi
  # Die F3-Referenz (frühere Shader-Fassung) ist nicht Teil dieses Repositorys; Pfad über OPTIKCHECK_F3_REFERENCE angeben.
  F3_REF="${OPTIKCHECK_F3_REFERENCE:-}"
  [[ -n "$F3_REF" && -f "$F3_REF" ]] || { echo "optikcheck: OPTIKCHECK_F3_REFERENCE (F3.metal, SHA-256 8ef8189b…) fehlt; Vergleichslauf übersprungen." >&2; exit 2; }
  digest="$(shasum -a 256 "$F3_REF" | cut -d' ' -f1)"
  [[ "$digest" == "8ef8189b9e7e88501fa960fa33d7784c56c15009eebf76ead392e40afaf3e273" ]] || { echo "Falsche F3-Referenz" >&2; exit 2; }
  "$WORK/optikcheck" check "$ROOT/Resources/Shaders.metal" "$WORK/Shaders-referenz.metal" "$WORK" "$ROOT/Sources" "$F3_REF"
fi
