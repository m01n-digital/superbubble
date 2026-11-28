#!/usr/bin/env bash
# Prüft LabIdentity.isSeparateDataDir (Ordnerisolierung aller Testläufe mit --daten) mit Ersatz-Schutzordnern (Superbubble, Bubblehead Lab, Bubblehead)
# in einem Prüfbereich: Symlinks, fehlende Unterordner, Groß-/Kleinschreibung, `..`, Wurzel. Fasst keine echten Daten an.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/../../Sources"
WORK="${1:-/tmp/superbubble-work/pfadcheck}"
rm -rf "$WORK"; mkdir -p "$WORK/src"
cp "$HERE/main.swift" "$WORK/src/main.swift"
# Alle App-Quellen außer der App-main.swift (oberste Ebene nur in einer main.swift erlaubt).
FILES=(); for f in "$SRC"/*.swift; do [[ "$(basename "$f")" == "main.swift" ]] || FILES+=("$f"); done
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "${FILES[@]}" "$WORK/src/main.swift" -o "$WORK/pfadcheck" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore -framework AVFoundation -framework Accelerate \
  -framework ApplicationServices -framework CryptoKit -framework ServiceManagement
"$WORK/pfadcheck" "$WORK/feld"
