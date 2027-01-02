#!/usr/bin/env bash
# Baut einen Superbubble-Release-Kandidaten (arm64) als DMG:
#   Snapshot der Native-Quellen -> Native-Build mit eigenem LAB_OUT_DIR -> Engine einbetten
#   -> Datenschutz-/Pfadprüfungen -> Developer-ID-Signatur (Hardened Runtime)
#   -> Notarisierung + Stapling (App und DMG) -> Gatekeeper-Prüfungen -> dist/.
# Fasst nicht an: Native-Quellbaum, Default-Buildordner, Originalprojekt, /Applications.
# Startet keine App, installiert nichts, beendet keine Prozesse.
#
# Schalter:
#   PKG_ZWISCHENSTAND=1  Blocker der Datenschutz-/Pfadprüfung nur warnen (Paketname bekommt "-zwischenstand")
#   PKG_NO_NOTARIZE=1    ohne Notarisierung (Paketname bekommt "-unnotarisiert")
#   PKG_SIGN_ID          Pflicht: Developer-ID-Signieridentität, z. B. "Developer ID Application: Name (TEAMID)"
#   PKG_NOTARY_PROFILE   Pflicht (außer mit PKG_NO_NOTARIZE=1): notarytool-Profil im Schlüsselbund
#   PKG_PRIVATE_RE       optional: zusätzliche Begriffe (Regex), die nicht im ausgelieferten Bundle stehen dürfen
# Ohne Apple-Developer-Konto genügt `bash build.sh` (ad-hoc signiert, nur für den eigenen Mac).
set -euo pipefail

PKG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$(cd "$PKG_DIR/.." && pwd)"
WORK="${PKG_WORK_DIR:-/tmp/superbubble-work/superbubble-package}"
DIST="$SRC_DIR/dist"
SIGN_ID="${PKG_SIGN_ID:-}"
NOTARY_PROFILE="${PKG_NOTARY_PROFILE:-}"
[[ -n "$SIGN_ID" ]] || { echo "FEHLER: PKG_SIGN_ID setzen (Developer-ID-Signieridentität)." >&2; exit 2; }
[[ -n "$NOTARY_PROFILE" || "${PKG_NO_NOTARIZE:-0}" == "1" ]] || { echo "FEHLER: PKG_NOTARY_PROFILE setzen oder PKG_NO_NOTARIZE=1." >&2; exit 2; }
BUNDLE_ID="com.m01n.superbubble"
EXE="Superbubble"
APP_NAME="Superbubble.app"
VOLNAME="Superbubble"
STAMP="$(date +%Y%m%d-%H%M)"
RUN="$WORK/runs/$STAMP"
LOG="$RUN/build-release.log"

case "$WORK" in /Applications*|"$SRC_DIR"*) echo "FEHLER: Arbeitsordner unzulässig" >&2; exit 2;; esac
mkdir -p "$RUN" "$DIST"
exec > >(tee -a "$LOG") 2>&1
echo "== Superbubble Release-Kandidat $STAMP"

BLOCKERS=()
block() { BLOCKERS+=("$1"); echo "BLOCKER: $1"; }

hash_tree() {  # stabile Hashliste der Native-Quellen (ohne Packaging/dist)
  (cd "$1" && find Sources Resources tools build.sh -type f ! -name '.DS_Store' -print0 | sort -z | xargs -0 shasum -a 256)
}

# 1. Engine (eigener Build, siehe build-engine.sh)
ENGINE="$WORK/engine/whisper-server"
# Gecachte Engine nur wiederverwenden, wenn Commit und exakt die aktuellen Patches (Name + SHA-256) im Manifest stehen
# und das Binary mit neutralisierten Quellpfaden gebaut wurde (Zeile „prefix-map whisper.cpp“, siehe build-engine.sh)
PATCH_LINES=""
for p in "$PKG_DIR"/patches/*.patch; do
  [[ -f "$p" ]] && PATCH_LINES+="patch $(basename "$p") $(shasum -a 256 "$p" | awk '{print $1}')"$'\n'
done
MANIFEST_PATCH_LINES="$(grep '^patch ' "$WORK/engine/engine-manifest.txt" 2>/dev/null || true)"
if [[ ! -x "$ENGINE" ]] || ! grep -q d1be6fde11ac6e0407606b4e42fe72d34add8037 "$WORK/engine/engine-manifest.txt" 2>/dev/null \
   || [[ "$MANIFEST_PATCH_LINES" != "${PATCH_LINES%$'\n'}" ]] \
   || ! grep -qx 'prefix-map whisper.cpp' "$WORK/engine/engine-manifest.txt" 2>/dev/null; then
  bash "$PKG_DIR/build-engine.sh"
fi
ENGINE_SHA="$(shasum -a 256 "$ENGINE" | awk '{print $1}')"

# Cohere verwendet die geprüften Whisper-Header und das lokale CMake.
PKG_WORK_DIR="$WORK" bash "$PKG_DIR/build-cohere.sh"
COHERE="$WORK/engine/cohere-server"
COHERE_SHA="$(shasum -a 256 "$COHERE" | awk '{print $1}')"

# 2. Snapshot der Native-Quellen (read-only Kopie), Hashes vorher
SNAP="$RUN/source-snapshot"
mkdir -p "$SNAP"
hash_tree "$SRC_DIR" > "$RUN/source-hashes-vorher.txt"
rsync -a --exclude '.DS_Store' "$SRC_DIR/Sources" "$SRC_DIR/Resources" "$SRC_DIR/tools" "$SRC_DIR/build.sh" "$SNAP/"
hash_tree "$SNAP" > "$RUN/source-hashes-snapshot.txt"
if ! cmp -s "$RUN/source-hashes-vorher.txt" "$RUN/source-hashes-snapshot.txt"; then
  echo "FEHLER: Quellen haben sich während des Snapshots verändert. Später erneut bauen." >&2; exit 3
fi
SNAP_ID="$(shasum -a 256 "$RUN/source-hashes-snapshot.txt" | awk '{print substr($1,1,16)}')"
echo "Quellen-Snapshot: $SNAP_ID ($(wc -l < "$RUN/source-hashes-snapshot.txt" | tr -d ' ') Dateien)"

# 3. Native-Build aus dem Snapshot in eigenen Ausgabeordner
NATIVE_OUT="$RUN/native-candidate"
# Ohne Engine bauen (der Snapshot enthält kein Packaging/); Engine und Hinweise kommen in Schritt 4 dazu.
SUPERBUBBLE_ENGINE="" LAB_OUT_DIR="$NATIVE_OUT" bash "$SNAP/build.sh"
BUILT="$NATIVE_OUT/$APP_NAME"
[[ -x "$BUILT/Contents/MacOS/$EXE" ]] || { echo "FEHLER: Native-Build lieferte kein $EXE" >&2; exit 4; }

# 4. Kandidat zusammenstellen
CAND="$RUN/candidate"
APP="$CAND/$APP_NAME"
mkdir -p "$CAND"
ditto "$BUILT" "$APP"
cp "$ENGINE" "$APP/Contents/MacOS/whisper-server"
chmod 755 "$APP/Contents/MacOS/whisper-server"
install -m 755 "$COHERE" "$APP/Contents/MacOS/cohere-server"
NOTICES="$APP/Contents/Resources/THIRD-PARTY-NOTICES.txt"
bash "$PKG_DIR/write-notices.sh" "$NOTICES" "$WORK/engine/engine-manifest.txt" "$WORK/src/transcribe.cpp"

# 5. Datenschutz-/Pfadprüfung des ausgelieferten Inhalts
PRIVATE_RE='/Users/[^/ ]+/|/opt/homebrew|Application Support/Bubblehead/'
[[ -n "${PKG_PRIVATE_RE:-}" ]] && PRIVATE_RE="$PRIVATE_RE|$PKG_PRIVATE_RE"
LPROJ_STRINGS=("$APP"/Contents/Resources/*.lproj/*.strings)
[[ -f "${LPROJ_STRINGS[0]}" ]] || block "keine .lproj/*.strings im Bundle (Lokalisierung fehlt)"
for f in "$APP/Contents/MacOS/$EXE" "$APP/Contents/MacOS/whisper-server" "$APP/Contents/MacOS/cohere-server" "$APP/Contents/Info.plist" "$APP/Contents/Resources/Shaders.metal" "${LPROJ_STRINGS[@]}"; do
  HITS="$(strings -a "$f" | grep -E "$PRIVATE_RE" | sort -u || true)"
  if [[ -n "$HITS" ]]; then
    block "$(basename "$f") enthält private Namen/Entwicklerpfade: $(echo "$HITS" | tr '\n' ' ' | cut -c1-300)"
  fi
done
if strings -a "$APP/Contents/MacOS/$EXE" | grep -q 'whisper-server' && ! strings -a "$APP/Contents/MacOS/$EXE" | grep -qE 'forAuxiliaryExecutable|Contents/MacOS/whisper-server|^whisper-server$'; then
  echo "HINWEIS: Engine-Pfad im App-Binary nicht eindeutig als Bundle-Pfad erkennbar"
fi
if find "$APP" \( -name '*.dylib' -o -name '*.so' \) | grep -q .; then block "unerwartete dylibs im Bundle"; fi
if [[ ${#BLOCKERS[@]} -gt 0 && "${PKG_ZWISCHENSTAND:-0}" != "1" ]]; then
  echo "ABBRUCH: ${#BLOCKERS[@]} Blocker. Für einen gekennzeichneten Zwischenstand PKG_ZWISCHENSTAND=1 setzen." >&2
  exit 5
fi

# 6. Signieren: innen nach außen, Hardened Runtime, Zeitstempel, kein --deep
codesign --force --options runtime --timestamp --sign "$SIGN_ID" \
  --identifier "$BUNDLE_ID.whisper-server" "$APP/Contents/MacOS/whisper-server"
codesign --force --options runtime --timestamp --sign "$SIGN_ID" \
  --identifier "$BUNDLE_ID.cohere-server" "$APP/Contents/MacOS/cohere-server"
codesign --force --options runtime --timestamp --sign "$SIGN_ID" \
  --entitlements "$PKG_DIR/Superbubble.entitlements" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -p - || true
codesign -dvv "$APP" 2>&1 | grep -E 'Identifier|Authority|TeamIdentifier|Runtime|Timestamp|flags'

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
SUFFIX=""
[[ ${#BLOCKERS[@]} -gt 0 ]] && SUFFIX="-zwischenstand"
[[ "${PKG_NO_NOTARIZE:-0}" == "1" ]] && SUFFIX="$SUFFIX-unnotarisiert"
NAME="Superbubble-$VERSION-arm64-$STAMP$SUFFIX"

notary_submit() {  # notary_submit <datei> <json-ausgabe>: bis zu 3 Versuche bei Dienstfehlern (z. B. HTTP 503)
  local n
  for n in 1 2 3; do
    if xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$2"; then return 0; fi
    echo "notarytool Versuch $n fehlgeschlagen, neuer Versuch in 30 s"; perl -e 'select(undef,undef,undef,30)'
  done
  return 1
}

# 7. App notarisieren + heften
if [[ "${PKG_NO_NOTARIZE:-0}" != "1" ]]; then
  ditto -c -k --keepParent "$APP" "$RUN/app-upload.zip"
  notary_submit "$RUN/app-upload.zip" "$RUN/notary-app.json" || true
  cat "$RUN/notary-app.json"; echo
  STATUS="$(plutil -extract status raw "$RUN/notary-app.json" 2>/dev/null || true)"
  if [[ "$STATUS" != "Accepted" ]]; then
    ID="$(plutil -extract id raw "$RUN/notary-app.json" 2>/dev/null || true)"
    [[ -n "$ID" ]] && xcrun notarytool log "$ID" --keychain-profile "$NOTARY_PROFILE" "$RUN/notary-app-log.json" || true
    echo "FEHLER: Notarisierung App: $STATUS" >&2; exit 6
  fi
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
fi

# 8. DMG (App + Verknüpfung Programme + Hinweise), signieren, notarisieren, heften
DMG_ROOT="$RUN/dmg-root"
mkdir -p "$DMG_ROOT"
ditto "$APP" "$DMG_ROOT/$APP_NAME"
ln -s /Applications "$DMG_ROOT/Programme"
cp "$NOTICES" "$DMG_ROOT/Drittkomponenten-Lizenzen.txt"
DMG="$RUN/$NAME.dmg"
hdiutil create -quiet -volname "$VOLNAME" -srcfolder "$DMG_ROOT" -fs HFS+ -format UDZO -ov "$DMG"
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
if [[ "${PKG_NO_NOTARIZE:-0}" != "1" ]]; then
  notary_submit "$DMG" "$RUN/notary-dmg.json" || true
  cat "$RUN/notary-dmg.json"; echo
  [[ "$(plutil -extract status raw "$RUN/notary-dmg.json" 2>/dev/null || true)" == "Accepted" ]] || { echo "FEHLER: Notarisierung DMG" >&2; exit 7; }
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
fi

# 9. Gatekeeper-Prüfung wie nach einem Download (Quarantäne nur auf eigenen Prüfkopien)
gk() {  # Gatekeeper-Prüfung: ohne Notarisierung ist Ablehnung erwartet, sonst Abbruch
  if "$@"; then return 0; fi
  if [[ "${PKG_NO_NOTARIZE:-0}" == "1" ]]; then echo "ERWARTET (unnotarisiert): Gatekeeper lehnt ab"; return 0; fi
  echo "FEHLER: Gatekeeper lehnt ab: $*" >&2; exit 8
}
VERIFY="$RUN/verify"
MNT="$VERIFY/mnt"
mkdir -p "$MNT"
cp "$DMG" "$VERIFY/download.dmg"
xattr -w com.apple.quarantine "0081;$(printf '%x' "$(date +%s)");Safari;" "$VERIFY/download.dmg"
gk spctl --assess --type open --context context:primary-signature --verbose=4 "$VERIFY/download.dmg"
ATTACHED=0
for try in 1 2 3 4 5; do   # direkt nach spctl meldet DiskArbitration gelegentlich "busy" (Exit 16)
  if hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$VERIFY/download.dmg" >/dev/null; then ATTACHED=1; break; fi
  echo "hdiutil attach Versuch $try fehlgeschlagen, neuer Versuch"; perl -e 'select(undef,undef,undef,2)'
done
[[ "$ATTACHED" == 1 ]] || { echo "FEHLER: Prüf-DMG lässt sich nicht einhängen" >&2; exit 9; }
trap 'hdiutil detach -quiet "$MNT" 2>/dev/null || true' EXIT
mkdir -p "$VERIFY/installiert"
ditto "$MNT/$APP_NAME" "$VERIFY/installiert/$APP_NAME"
for try in 1 2 3 4 5; do   # Aushängen kann direkt nach dem Kopieren "busy" melden (Exit 16)
  hdiutil detach -quiet "$MNT" && break
  echo "hdiutil detach Versuch $try fehlgeschlagen"; perl -e 'select(undef,undef,undef,2)'
  [[ $try == 5 ]] && hdiutil detach -quiet -force "$MNT"
done
trap - EXIT
xattr -w com.apple.quarantine "0081;$(printf '%x' "$(date +%s)");Safari;" "$VERIFY/installiert/$APP_NAME"
codesign --verify --deep --strict --verbose=2 "$VERIFY/installiert/$APP_NAME"
gk spctl --assess --type execute --verbose=4 "$VERIFY/installiert/$APP_NAME"
[[ "${PKG_NO_NOTARIZE:-0}" != "1" ]] && xcrun stapler validate "$VERIFY/installiert/$APP_NAME"
if command -v syspolicy_check >/dev/null; then
  syspolicy_check distribution "$VERIFY/installiert/$APP_NAME" || echo "HINWEIS: syspolicy_check meldet Befunde (siehe oben)"
fi

# 9b. Engine-Inferenztest aus der installierten, signierten Prüfkopie (eigener Port 18973, eigener PID)
ENGINE_TEST="nicht ausgeführt (Modell oder Sprachprobe fehlt)"
IE="$VERIFY/installiert/$APP_NAME/Contents/MacOS/whisper-server"
if [[ -f "$WORK/model/ggml-large-v3-turbo.bin" && -f "$WORK/samples/probe1.wav" ]]; then
  if lsof -nP -iTCP:18973 -sTCP:LISTEN >/dev/null 2>&1; then
    ENGINE_TEST="übersprungen: Port 18973 belegt"
  else
    env -i HOME="$HOME" PATH=/usr/bin:/bin "$IE" -m "$WORK/model/ggml-large-v3-turbo.bin" -l de -t 8 \
      --host 127.0.0.1 --port 18973 -sns > "$RUN/engine-test-server.log" 2>&1 &
    EPID=$!
    for _ in $(seq 1 240); do
      curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18973/ 2>/dev/null | grep -q 200 && break
      kill -0 "$EPID" 2>/dev/null || break
      perl -e 'select(undef,undef,undef,0.25)'
    done
    ENGINE_OUT=""
    for p in probe1 probe3; do
      [[ -f "$WORK/samples/$p.wav" ]] || continue
      ENGINE_OUT+="$p: $(curl -s -m 60 -F file=@"$WORK/samples/$p.wav" -F temperature=0.0 -F response_format=json http://127.0.0.1:18973/inference) "
    done
    kill "$EPID" 2>/dev/null || true; wait "$EPID" 2>/dev/null || true
    METAL="$(grep -c 'using MTL0 backend' "$RUN/engine-test-server.log" || true)"
    echo "Engine-Test: $ENGINE_OUT (Metal-Backend-Zeilen: $METAL)"
    if echo "$ENGINE_OUT" | grep -q 'Leuchtturm steht am Ende der Mole' && [[ "$METAL" -ge 1 ]]; then
      ENGINE_TEST="bestanden (Metal, Text korrekt)"
    else
      ENGINE_TEST="FEHLGESCHLAGEN"; block "Engine-Inferenztest aus Prüfkopie fehlgeschlagen"
    fi
  fi
fi

# 10. Quellen nach dem Build erneut hashen
hash_tree "$SRC_DIR" > "$RUN/source-hashes-nachher.txt"
SRC_CHANGED="nein"
cmp -s "$RUN/source-hashes-snapshot.txt" "$RUN/source-hashes-nachher.txt" || SRC_CHANGED="ja (Paket entspricht Snapshot $SNAP_ID, nicht dem jetzigen Quellbaum)"

# 11. Ablegen + Manifest (Zwischenstände/unnotarisierte Pakete NICHT nach dist, nur übergebbare Kandidaten)
if [[ ${#BLOCKERS[@]} -gt 0 && "$SUFFIX" != *zwischenstand* ]]; then SUFFIX="-zwischenstand$SUFFIX"; NAME="$NAME-zwischenstand"; fi
if [[ -n "$SUFFIX" ]]; then DIST="$WORK/zwischenstaende"; mkdir -p "$DIST"; fi
cp "$DMG" "$DIST/$NAME.dmg"
DMG_SHA="$(shasum -a 256 "$DIST/$NAME.dmg" | awk '{print $1}')"
{
  echo "paket        $NAME.dmg"
  echo "sha256       $DMG_SHA"
  echo "groesse      $(stat -f %z "$DIST/$NAME.dmg")"
  echo "gebaut       $(date '+%Y-%m-%d %H:%M:%S %z')"
  echo "quellen      snapshot $SNAP_ID, nach dem Build geaendert: $SRC_CHANGED"
  echo "cohere       $COHERE_SHA  ($(head -1 "$WORK/engine/cohere-manifest.txt"))"
  echo "engine       $ENGINE_SHA  ($(head -1 "$WORK/engine/engine-manifest.txt"))"
  echo "ziel         arm64, LSMinimumSystemVersion $(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist")"
  for b in "$APP/Contents/MacOS/$EXE" "$APP/Contents/MacOS/whisper-server" "$APP/Contents/MacOS/cohere-server"; do
    echo "minos        $(basename "$b"): $(xcrun vtool -show-build "$b" | awk '/minos/{print $2}') $(lipo -archs "$b")"
  done
  echo "notarisiert  $([[ "${PKG_NO_NOTARIZE:-0}" == "1" ]] && echo nein || echo 'ja (App + DMG geheftet)')"
  echo "engine-test  $ENGINE_TEST"
  echo "blocker      ${#BLOCKERS[@]}"
  for b in "${BLOCKERS[@]+"${BLOCKERS[@]}"}"; do echo "  - $b"; done
  echo "quell-hashes"
  sed 's/^/  /' "$RUN/source-hashes-snapshot.txt"
} > "$DIST/$NAME.manifest.txt"
cat "$DIST/$NAME.manifest.txt" | head -14
echo "== Fertig: $DIST/$NAME.dmg"
echo "   Log: $LOG"
