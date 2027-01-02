#!/usr/bin/env bash
# Baut ausschließlich "Superbubble" (native Swift/Metal-App, früher „Bubblehead Lab“).
# Sicherheitsregeln dieses Skripts:
#   - fasst /Applications nicht an
#   - kein killall/pkill, kein Start, kein Installieren, kein Autostart
#   - überschreibt kein Superbubble-Bundle, aus dem gerade ein Prozess läuft
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${LAB_OUT_DIR:-/tmp/superbubble-work/superbubble-build}"
APP_NAME="Superbubble.app"
APP="$OUT_DIR/$APP_NAME"
STAGE="$OUT_DIR/.stage"
EXECUTABLE="Superbubble"
BUNDLE_ID="com.m01n.superbubble"

case "$OUT_DIR" in
  /Applications*)
    echo "FEHLER: Ausgabeordner '$OUT_DIR' ist nicht erlaubt." >&2; exit 2 ;;
esac

# Läuft gerade ein Prozess aus genau diesem Bundle? Dann nicht überschreiben (nur lesen, nichts beenden).
if pgrep -f "$APP/Contents/MacOS/$EXECUTABLE" >/dev/null 2>&1; then
  echo "FEHLER: Superbubble läuft gerade aus '$APP'." >&2
  echo "        Erst die App über ihr Menü beenden, dann neu bauen. Dieses Skript beendet nichts." >&2
  exit 3
fi

mkdir -p "$OUT_DIR"
rm -rf "$STAGE"
mkdir -p "$STAGE/$APP_NAME/Contents/MacOS" "$STAGE/$APP_NAME/Contents/Resources" "$STAGE/tools"

# Optional schonend bauen (Hintergrund-Priorität), z. B. solange nebenher gemessen wird: LAB_BUILD_LOW_PRIORITY=1
run() {
  if [[ "${LAB_BUILD_LOW_PRIORITY:-0}" == "1" ]]; then
    /usr/sbin/taskpolicy -b "$@"
  else
    "$@"
  fi
}

# 1. Shader mit dem Metal-Laufzeit-Compiler prüfen (es gibt hier keinen Offline-`metal`-Compiler)
# Gleiches Deployment-Ziel wie die App: davon hängt die Metal-Sprachversion des Laufzeit-Compilers ab.
run swiftc -O -target arm64-apple-macos14.0 "$SRC_DIR/tools/shadercheck.swift" -o "$STAGE/tools/shadercheck" -framework Metal
run "$STAGE/tools/shadercheck" "$SRC_DIR/Resources/Shaders.metal"

# 2. Swift kompilieren (kein WebKit, kein Carbon)
run swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
  "$SRC_DIR"/Sources/*.swift \
  -o "$STAGE/$APP_NAME/Contents/MacOS/$EXECUTABLE" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore \
  -framework AVFoundation -framework Accelerate -framework ApplicationServices -framework CryptoKit -framework ServiceManagement -framework ScreenCaptureKit -framework CoreMedia -framework CoreVideo -framework IOKit -framework Security

# 3. Ressourcen bündeln
cp "$SRC_DIR/Resources/Info.plist" "$STAGE/$APP_NAME/Contents/Info.plist"
cp "$SRC_DIR/Resources/Shaders.metal" "$STAGE/$APP_NAME/Contents/Resources/Shaders.metal"
cp "$SRC_DIR/Resources/AppIcon.icns" "$STAGE/$APP_NAME/Contents/Resources/AppIcon.icns"

# 3a. Lokalisierung (Deutsch = Entwicklungssprache, Englisch): jede .strings-Datei muss gültig sein, und
#     de.lproj/en.lproj müssen exakt denselben Schlüsselbestand haben (fehlt ein Schlüssel in einer Sprache -> Abbruch).
LPROJS=("$SRC_DIR"/Resources/*.lproj)
[[ -f "$SRC_DIR/Resources/de.lproj/Localizable.strings" && -f "$SRC_DIR/Resources/en.lproj/Localizable.strings" ]] || {
  echo "FEHLER: Resources/de.lproj bzw. en.lproj/Localizable.strings fehlt." >&2; exit 7; }
for f in "$SRC_DIR"/Resources/*.lproj/*.strings; do
  plutil -lint -s "$f" || { echo "FEHLER: $f ist keine gültige .strings-Datei." >&2; exit 7; }
done
for file in Localizable InfoPlist; do
  keys() { plutil -convert json -o - "$SRC_DIR/Resources/$1.lproj/$file.strings" | /usr/bin/python3 -I -c 'import json,sys; print("\n".join(sorted(json.load(sys.stdin))))'; }
  if ! diff <(keys de) <(keys en) >"$STAGE/lproj-diff.txt"; then
    echo "FEHLER: $file.strings: de.lproj und en.lproj haben nicht denselben Schlüsselbestand:" >&2
    cat "$STAGE/lproj-diff.txt" >&2; exit 7
  fi
done
for d in "${LPROJS[@]}"; do
  cp -R "$d" "$STAGE/$APP_NAME/Contents/Resources/"
done
echo "Lokalisierung: $(ls -d "$STAGE/$APP_NAME"/Contents/Resources/*.lproj | xargs -n1 basename | tr '\n' ' ')($(plutil -convert json -o - "$SRC_DIR/Resources/de.lproj/Localizable.strings" | /usr/bin/python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))') Schlüssel, DE/EN deckungsgleich)"

# 3b. VAD-Modell (Silero v6.2.0, ggml) samt Lizenz und Herkunft. Größe und SHA-256 werden VOR dem Signieren geprüft:
#     fehlendes oder verändertes Modell bricht den Bau ab (die App startet die Engine ohne Modell nicht).
VAD_NAME="ggml-silero-v6.2.0"
VAD_SHA256="2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987"
VAD_SIZE=885098
for ext in bin LICENSE.txt HERKUNFT.txt; do
  [[ -f "$SRC_DIR/Resources/$VAD_NAME.$ext" ]] || { echo "FEHLER: Resources/$VAD_NAME.$ext fehlt." >&2; exit 5; }
done
if [[ "$(stat -f %z "$SRC_DIR/Resources/$VAD_NAME.bin")" != "$VAD_SIZE" ]] || \
   [[ "$(shasum -a 256 "$SRC_DIR/Resources/$VAD_NAME.bin" | cut -d' ' -f1)" != "$VAD_SHA256" ]]; then
  echo "FEHLER: Resources/$VAD_NAME.bin ist nicht das erwartete Silero-VAD-Modell (Größe/SHA-256)." >&2; exit 5
fi
for ext in bin LICENSE.txt HERKUNFT.txt; do
  cp "$SRC_DIR/Resources/$VAD_NAME.$ext" "$STAGE/$APP_NAME/Contents/Resources/$VAD_NAME.$ext"
done

# 3b'. Optional beide Engines aus demselben Packaging-Arbeitsordner einbetten.
# SUPERBUBBLE_ENGINE zeigt wie bisher auf whisper-server. Cohere braucht
# zusätzlich den geprüften transcribe.cpp-Quellbaum für die Lizenztexte.
if [[ -n "${SUPERBUBBLE_ENGINE:-}" ]]; then
  [[ -f "$SUPERBUBBLE_ENGINE" && -x "$SUPERBUBBLE_ENGINE" ]] || { echo "FEHLER: SUPERBUBBLE_ENGINE '$SUPERBUBBLE_ENGINE' ist keine ausführbare Datei." >&2; exit 8; }
  ENGINE_MANIFEST="$(dirname "$SUPERBUBBLE_ENGINE")/engine-manifest.txt"
  [[ -f "$ENGINE_MANIFEST" ]] || { echo "FEHLER: $ENGINE_MANIFEST fehlt. Die Engine mit Packaging/build-engine.sh bauen." >&2; exit 8; }
  ENGINE_SHA="$(shasum -a 256 "$SUPERBUBBLE_ENGINE" | cut -d' ' -f1)"
  [[ "$(tail -1 "$ENGINE_MANIFEST" | cut -d' ' -f1)" == "$ENGINE_SHA" ]] || {
    echo "FEHLER: Die Engine passt nicht zu $ENGINE_MANIFEST (SHA-256 $ENGINE_SHA). Die Engine mit Packaging/build-engine.sh neu bauen." >&2; exit 8; }
  [[ -f "$SRC_DIR/Packaging/write-notices.sh" ]] || { echo "FEHLER: Packaging/write-notices.sh fehlt." >&2; exit 8; }
  ENGINE_DIR="$(cd "$(dirname "$SUPERBUBBLE_ENGINE")" && pwd -P)"
  COHERE="$ENGINE_DIR/cohere-server"
  [[ -x "$COHERE" && -f "$ENGINE_DIR/cohere-manifest.txt" ]] || {
    echo "FEHLER: Cohere fehlt. Zuerst Packaging/build-cohere.sh ausführen." >&2; exit 8; }
  [[ "$(tail -1 "$ENGINE_DIR/cohere-manifest.txt" | cut -d' ' -f1)" == "$(shasum -a 256 "$COHERE" | cut -d' ' -f1)" ]] || {
    echo "FEHLER: Cohere passt nicht zum Manifest." >&2; exit 8; }
  bash "$SRC_DIR/Packaging/write-notices.sh" "$STAGE/$APP_NAME/Contents/Resources/THIRD-PARTY-NOTICES.txt" "$ENGINE_MANIFEST" "$ENGINE_DIR/../src/transcribe.cpp" || exit 8
  install -m 755 "$SUPERBUBBLE_ENGINE" "$STAGE/$APP_NAME/Contents/MacOS/whisper-server"
  install -m 755 "$COHERE" "$STAGE/$APP_NAME/Contents/MacOS/cohere-server"
  for name in whisper-server cohere-server; do
    codesign --force --sign - --identifier "$BUNDLE_ID.$name" "$STAGE/$APP_NAME/Contents/MacOS/$name"
  done
fi

# 3c. Identität im Info.plist muss zum Bau passen (Name, Executable, Bundle-ID)
for kv in "CFBundleExecutable=$EXECUTABLE" "CFBundleIdentifier=$BUNDLE_ID" "CFBundleName=Superbubble"; do
  got="$(/usr/libexec/PlistBuddy -c "Print :${kv%%=*}" "$STAGE/$APP_NAME/Contents/Info.plist")"
  [[ "$got" == "${kv#*=}" ]] || { echo "FEHLER: Info.plist ${kv%%=*}='$got' statt '${kv#*=}'." >&2; exit 6; }
done

# 4. Sicherstellen, dass wirklich kein WebKit gelinkt ist
if otool -L "$STAGE/$APP_NAME/Contents/MacOS/$EXECUTABLE" | grep -qi "WebKit"; then
  echo "FEHLER: Das App-Binary linkt WebKit." >&2; exit 4
fi

# 5. Ad-hoc signieren (nur das eigene Bundle; bindet Bundle-ID und Info.plist an das Binary)
codesign --force --sign - --identifier "$BUNDLE_ID" "$STAGE/$APP_NAME"
codesign --verify --strict "$STAGE/$APP_NAME"

# 6. Fertiges Bundle an den Zielort (nur im eigenen Ausgabeordner)
rm -rf "$APP"
mv "$STAGE/$APP_NAME" "$APP"
rm -rf "$STAGE"

echo "Gebaut: $APP"
echo "Nicht gestartet, nicht installiert. Start:      open \"$APP\""
echo "Stummer Grafiktest (nur eigenes Overlay):       \"$APP/Contents/MacOS/$EXECUTABLE\" --grafiktest --daten \"$OUT_DIR/daten-grafik\" --ausgabe \"$OUT_DIR/belege\""
echo "Fenstertest (Hell/Dunkel-PNGs, offscreen):      \"$APP/Contents/MacOS/$EXECUTABLE\" --fenstertest --daten \"$OUT_DIR/daten-fenster\" --ausgabe \"$OUT_DIR/fenster\""
