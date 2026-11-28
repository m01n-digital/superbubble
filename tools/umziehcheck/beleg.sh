#!/usr/bin/env bash
# Umzieh-Belegbild aus echten Grafiktest-Ausgaben (`--grafiktest --umziehtest`): je Lauf eine Zeile mit verkleinertem
# Bildschirm – 1 elastisch gedehnt, 2 gelöst mit Ziel-Marke und Zeiger, 3 eingerastet. Figur-Frames = echte Renderer-Frames,
# Marke = aus ihren eigenen Layern gerendert (keine Bildschirmaufnahme). Aufruf: beleg.sh <ausgabe.png> <lauf-ordner>...
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$1"; shift
WORK="$(dirname "$OUT")/umziehen-beleg-bau"
mkdir -p "$WORK/src"
cp "$HERE/beleg_main.swift" "$WORK/src/main.swift"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$WORK/src/main.swift" -o "$WORK/umziehen-beleg" -framework Cocoa
"$WORK/umziehen-beleg" "$OUT" "$@"
