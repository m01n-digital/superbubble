#!/usr/bin/env bash
# Superbubble: Update-Paket aus einem signierten, notarisierten und gehefteten DMG bauen, signieren, lokal exakt wie die App
# prüfen und (nur ohne --dry-run, nach ausdrücklichem „ja“) nach superbubble.m01n.com/updates/ hochladen.
#
#   Packaging/publish-update.sh --dmg <Superbubble-….dmg> --notes-de "…" --notes-en "…" [--dry-run] [--out <ordner>]
#                               [--key-file <datei>]   (nur zusammen mit --dry-run, für isolierte Tests)
#                               [--yes]                (Live-Upload ohne Rückfrage)
#
# Sicherheitsregeln:
#   - Der private Ed25519-Schlüssel kommt nur per Pipe aus dem Schlüsselbund (Eintrag $SUPERBUBBLE_UPDATE_KC_SERVICE /
#     $SUPERBUBBLE_UPDATE_KC_ACCOUNT) in das Signierwerkzeug. Er wird nie ausgegeben, nie geloggt, nie in eine Datei geschrieben.
#   - Ausgabeordner wird kanonisch aufgelöst (Links) und erst dann gegen /Applications und das Repo geprüft; ZIP, latest.json
#     und latest.json.sig werden ausschließlich neu angelegt (nie eine vorhandene Datei oder einen Link überschreiben).
#   - Vor jedem Upload: Signatur, Manifest, ZIP (inkl. ZIP-Verzeichnis), Bundle und Apple-Signatur mit dem ECHTEN
#     `Sources/AppUpdater.swift` geprüft.
#   - Upload (Packaging/publish-remote.sh auf dem Server): privater Temp-Ordner außerhalb des Webroots, Sperre
#     `.publish.lock`, ZIP unveränderlich (nur identische Bytes wiederverwenden), Reihenfolge ZIP -> latest.json.sig ->
#     latest.json, zuletzt Abruf über HTTPS und Byte-Vergleich.
#
# Umgebung (nur für den Live-Upload Pflicht; der Trockenlauf braucht nichts davon):
#   SUPERBUBBLE_UPDATE_REMOTE       SSH-Ziel des Update-Servers, z. B. deploy@update.example.org
#   SUPERBUBBLE_UPDATE_REMOTE_BASE  Basisordner auf dem Server (Updates liegen in <basis>/site/updates)
#   SUPERBUBBLE_UPDATE_SSH_PORT     SSH-Port (Standard 22)
#   SUPERBUBBLE_UPDATE_SSH_KEY      SSH-Schlüssel (Standard ~/.ssh/id_ed25519)
#   SUPERBUBBLE_UPDATE_KC_SERVICE / SUPERBUBBLE_UPDATE_KC_ACCOUNT   Schlüsselbund-Eintrag des privaten Ed25519-Schlüssels
# Wer selbst veröffentlicht, braucht ein eigenes Schlüsselpaar, eigenen Host und eigene Team-ID in Sources/AppUpdater.swift.
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
TEAM_ID="UA3AACQWP2"
BUNDLE_ID="com.m01n.superbubble"
HOST="superbubble.m01n.com"
REMOTE="${SUPERBUBBLE_UPDATE_REMOTE:-}"
SSH_PORT="${SUPERBUBBLE_UPDATE_SSH_PORT:-22}"
SSH_KEY="${SUPERBUBBLE_UPDATE_SSH_KEY:-$HOME/.ssh/id_ed25519}"
REMOTE_BASE="${SUPERBUBBLE_UPDATE_REMOTE_BASE:-}"
REMOTE_DIR="$REMOTE_BASE/site/updates"
KC_SERVICE="${SUPERBUBBLE_UPDATE_KC_SERVICE:-superbubble-update-ed25519}"
KC_ACCOUNT="${SUPERBUBBLE_UPDATE_KC_ACCOUNT:-superbubble}"
MAX_ARCHIVE=$((200 * 1024 * 1024))

DMG="" NOTES_DE="" NOTES_EN="" DRY=0 OUT="" KEY_FILE="" YES=0
die() { echo "FEHLER: $*" >&2; exit 1; }
usage() { sed -n '2,8p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 64; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dmg) DMG="${2:-}"; shift 2 ;;
    --notes-de) NOTES_DE="${2:-}"; shift 2 ;;
    --notes-en) NOTES_EN="${2:-}"; shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    --key-file) KEY_FILE="${2:-}"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --yes) YES=1; shift ;;
    -h|--help) usage ;;
    *) echo "Unbekannte Option: $1" >&2; usage ;;
  esac
done
[[ -n "$DMG" && -f "$DMG" ]] || die "--dmg <datei.dmg> fehlt oder existiert nicht."
[[ -n "${NOTES_DE//[[:space:]]/}" && -n "${NOTES_EN//[[:space:]]/}" ]] || die "--notes-de und --notes-en sind Pflicht."
[[ ${#NOTES_DE} -le 4000 && ${#NOTES_EN} -le 4000 ]] || die "Release-Notes höchstens 4000 Zeichen."
if [[ -n "$KEY_FILE" ]]; then
  [[ $DRY -eq 1 ]] || die "--key-file ist nur zusammen mit --dry-run erlaubt (isolierte Tests)."
  [[ -f "$KEY_FILE" ]] || die "--key-file $KEY_FILE fehlt."
fi
if [[ $DRY -eq 0 ]]; then
  [[ -n "$REMOTE" && -n "$REMOTE_BASE" ]] || die "Live-Upload braucht SUPERBUBBLE_UPDATE_REMOTE und SUPERBUBBLE_UPDATE_REMOTE_BASE (siehe Kopf dieses Skripts)."
else
  REMOTE="${REMOTE:-<SUPERBUBBLE_UPDATE_REMOTE>}"; REMOTE_BASE="${REMOTE_BASE:-<SUPERBUBBLE_UPDATE_REMOTE_BASE>}"
  REMOTE_DIR="$REMOTE_BASE/site/updates"
fi
DMG="$(cd "$(dirname "$DMG")" && pwd -P)/$(basename "$DMG")"

# Kanonischer Pfad, auch wenn das Ziel (noch) nicht existiert: tiefsten vorhandenen Vorfahren per `pwd -P` auflösen.
canon() {
  local p="$1" rest=""
  [[ "$p" == /* ]] || p="$PWD/$p"
  [[ "/$p/" != *"/../"* && "/$p/" != *"/./"* ]] || die "Pfad mit . oder .. nicht erlaubt: $1"
  while [[ ! -e "$p" && ! -L "$p" ]]; do rest="/$(basename "$p")$rest"; p="$(dirname "$p")"; done
  [[ -d "$p" ]] || die "Kein Ordner (oder Link auf etwas anderes): $p"
  echo "$(cd "$p" && pwd -P)$rest" | sed 's#//*#/#g'
}
protected_out() {
  case "$1" in
    /|/Applications|/Applications/*|/System|/System/*|/Library|/Library/*|"$SRC_DIR"|"$SRC_DIR"/*) return 0 ;;
  esac
  return 1
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/superbubble-publish.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"   # kanonisch (/private/var/…): genau so meldet `mount` den Einhängepunkt
chmod 700 "$WORK"
MNT="$WORK/mnt"
mounted() { mount | grep -qF " on $MNT ("; }
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
unregister() { if [[ -d "$1" ]]; then "$LSREGISTER" -u "$1" >/dev/null 2>&1 || true; fi; }   # Temp-Kopien nicht in Launch Services lassen
# Aushängen mit Wiederholung: macOS hält ein frisch eingehängtes Volume manchmal kurz fest (Spotlight, Gatekeeper).
detach_dmg() {
  local i
  mounted && unregister "$MNT/Superbubble.app"
  for i in 1 2 3 4 5; do
    mounted || return 0
    hdiutil detach -quiet "$MNT" 2>/dev/null && return 0
    sleep 1
  done
  hdiutil detach -quiet -force "$MNT" 2>/dev/null || true
  ! mounted
}
cleanup() {
  detach_dmg || echo "WARNUNG: $MNT ließ sich nicht aushängen." >&2
  unregister "$WORK/Superbubble.app"
  unregister "$WORK/verify/extract/Superbubble.app"
  mounted || rm -rf "$WORK"
}
trap cleanup EXIT

if [[ -z "$OUT" ]]; then OUT="$(mktemp -d "${TMPDIR:-/tmp}/superbubble-update.XXXXXX")"; fi
OUT="$(canon "$OUT")"
protected_out "$OUT" && die "--out darf nicht in /Applications, Systemordnern oder im Repo liegen (kanonisch: $OUT)."
mkdir -p "$OUT"
[[ "$(cd "$OUT" && pwd -P)" == "$OUT" ]] || die "--out hat sich beim Anlegen verändert (Link?): $OUT"
# Niemand sonst darf im Ausgabeordner Einträge anlegen oder ersetzen: eigener Nutzer, nicht gruppen-/weltbeschreibbar
# (0700 und 0755 sind in Ordnung). Schritt 3 prüft dasselbe noch einmal am geöffneten Ordner-FD.
read -r OUT_UID OUT_MODE < <(stat -f "%u %Lp" "$OUT")
[[ "$OUT_UID" == "$(id -u)" && $(( 8#$OUT_MODE & 8#022 )) -eq 0 ]] \
  || die "--out muss dir gehören und darf nicht gruppen- oder weltbeschreibbar sein ($OUT: Besitzer $OUT_UID, Rechte $OUT_MODE)."
step() { echo; echo "▶ $*"; }
fresh() { [[ ! -e "$1" && ! -L "$1" ]] || die "$1 existiert schon (anderen --out-Ordner wählen). Es wird nichts überschrieben."; }
MANIFEST="$OUT/latest.json"
SIG="$OUT/latest.json.sig"
fresh "$MANIFEST"; fresh "$SIG"   # vorab, damit kein DMG eingehängt wird, wenn ohnehin nichts geschrieben werden darf

# 1. DMG prüfen und App kopieren (read-only, privater Einhängepunkt, Abbau per trap)
step "1/7 DMG prüfen: $(basename "$DMG")"
codesign --verify --strict "$DMG" || die "DMG-Signatur ungültig."
spctl --assess --type open --context context:primary-signature -v "$DMG" 2>&1 | sed 's/^/   /'
mkdir -m 700 "$MNT"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$MNT" "$DMG" || die "DMG ließ sich nicht einhängen."
[[ -d "$MNT/Superbubble.app" && ! -L "$MNT/Superbubble.app" ]] || die "Superbubble.app fehlt im DMG."
APP="$WORK/Superbubble.app"
ditto "$MNT/Superbubble.app" "$APP"
detach_dmg || die "DMG ließ sich nicht aushängen ($MNT)."
codesign --verify --deep --strict "$APP" || die "codesign --verify --deep --strict fehlgeschlagen."
spctl --assess --type execute -v "$APP" 2>&1 | sed 's/^/   /'
xcrun stapler validate "$APP" >/dev/null || die "Notarisierungs-Ticket fehlt (stapler validate)."
SIGINFO="$(codesign -dvv "$APP" 2>&1)"
grep -q "^TeamIdentifier=$TEAM_ID$" <<<"$SIGINFO" || die "TeamIdentifier ist nicht $TEAM_ID."
grep -q "^Authority=Developer ID Application" <<<"$SIGINFO" || die "Keine Developer-ID-Signatur."
grep -Eq "flags=0x[0-9a-f]+\(.*runtime.*\)" <<<"$SIGINFO" || die "Hardened Runtime fehlt."
WS="$APP/Contents/MacOS/whisper-server"
[[ -f "$WS" && ! -L "$WS" && -x "$WS" ]] || die "Contents/MacOS/whisper-server fehlt oder ist nicht ausführbar."
codesign --verify --strict "$WS" || die "whisper-server: Signatur ungültig."
grep -q "^TeamIdentifier=$TEAM_ID$" <<<"$(codesign -dvv "$WS" 2>&1)" || die "whisper-server: TeamIdentifier ist nicht $TEAM_ID."
echo "   Developer ID $TEAM_ID, Hardened Runtime, notarisiert und geheftet, whisper-server signiert: OK"

# 2. Info.plist
step "2/7 Info.plist lesen"
pl() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
VERSION="$(pl CFBundleShortVersionString)"; BUILD="$(pl CFBundleVersion)"; MINOS="$(pl LSMinimumSystemVersion)"; BID="$(pl CFBundleIdentifier)"
[[ "$BID" == "$BUNDLE_ID" ]] || die "CFBundleIdentifier ist '$BID'."
[[ "$VERSION" =~ ^[0-9]{1,4}\.[0-9]{1,4}(\.[0-9]{1,4})?$ ]] || die "Version '$VERSION' ungültig."
[[ "$BUILD" =~ ^[1-9][0-9]{0,8}$ ]] || die "Build '$BUILD' ungültig."
[[ "$MINOS" =~ ^[0-9]{1,3}\.[0-9]{1,3}(\.[0-9]{1,3})?$ ]] || die "LSMinimumSystemVersion '$MINOS' ungültig."
echo "   $BID $VERSION (Build $BUILD), macOS ab $MINOS"

ZIP_NAME="Superbubble-$VERSION-build$BUILD-arm64.zip"
ZIP="$OUT/$ZIP_NAME"
for f in "$ZIP" "$MANIFEST" "$SIG"; do fresh "$f"; done

# 3. ZIP: privat im Arbeitsordner packen, dann in EINEM Schritt exklusiv nach --out veröffentlichen, verankert am
# geöffneten Ordner-FD: Ordner per O_DIRECTORY|O_NOFOLLOW öffnen und per fstat prüfen (eigener Nutzer, nicht gruppen-/
# weltbeschreibbar), Zwischendatei relativ dazu mit O_CREAT|O_EXCL|O_NOFOLLOW anlegen, über genau diesen FD beschreiben
# (Hash geprüft, fchmod 0644, fsync), dann link(2) relativ zum Ordner-FD: scheitert, sobald der Zielname in irgendeiner
# Form existiert (Datei, Ordner, Link). Die Zwischendatei wird in jedem Fall wieder entfernt.
step "3/7 ZIP packen"
ZIP_WORK="$WORK/$ZIP_NAME"
ditto -c -k --keepParent "$APP" "$ZIP_WORK"
SHA="$(shasum -a 256 "$ZIP_WORK" | cut -d' ' -f1)"
SIZE="$(stat -f %z "$ZIP_WORK")"
[[ "$SIZE" -gt 0 && "$SIZE" -le "$MAX_ARCHIVE" ]] || die "ZIP-Größe $SIZE außerhalb 1 … $MAX_ARCHIVE."
/usr/bin/python3 -I - "$ZIP_WORK" "$OUT" "$ZIP_NAME" "$SHA" <<'ZIPPY' || die "ZIP nicht nach $OUT veröffentlicht (siehe oben). Es wird nichts überschrieben."
import hashlib, os, secrets, sys
src, out_dir, name, want = sys.argv[1:]
def fail(msg):
    print("   " + msg, file=sys.stderr); sys.exit(1)
dfd = os.open(out_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
try:
    st = os.fstat(dfd)
    if st.st_uid != os.geteuid() or st.st_mode & 0o022:
        fail(f"{out_dir}: gehört nicht dir oder ist gruppen-/weltbeschreibbar")
    tmp = f".{name}.{secrets.token_hex(8)}"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=dfd)
    try:
        try:
            h = hashlib.sha256()
            sfd = os.open(src, os.O_RDONLY | os.O_NOFOLLOW)
            try:
                while chunk := os.read(sfd, 1 << 20):
                    h.update(chunk)
                    view = memoryview(chunk)
                    while view:
                        view = view[os.write(fd, view):]
            finally:
                os.close(sfd)
            if h.hexdigest() != want:
                fail("ZIP-Kopie weicht vom gepackten ZIP ab")
            os.fchmod(fd, 0o644)
            os.fsync(fd)
        finally:
            os.close(fd)
        try:
            os.link(tmp, name, src_dir_fd=dfd, dst_dir_fd=dfd, follow_symlinks=False)
        except FileExistsError:
            fail(f"{out_dir}/{name} existiert schon (anderen --out-Ordner wählen)")
    finally:
        os.unlink(tmp, dir_fd=dfd)
finally:
    os.close(dfd)
ZIPPY
[[ "$(shasum -a 256 "$ZIP" | cut -d' ' -f1)" == "$SHA" ]] || die "ZIP in $OUT weicht vom gepackten ZIP ab."
echo "   $ZIP_NAME  $SIZE Byte  sha256 $SHA"

# 4. latest.json (Schema von AppUpdater, schemaVersion 1); Python-Modus "x" legt ausschließlich neu an
step "4/7 latest.json erzeugen"
fresh "$MANIFEST"
PUBLISHED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
NOTES_DE="$NOTES_DE" NOTES_EN="$NOTES_EN" /usr/bin/python3 -I - "$MANIFEST" "$BUNDLE_ID" "$VERSION" "$BUILD" "$MINOS" "$PUBLISHED" \
  "https://$HOST/updates/$ZIP_NAME" "$SHA" "$SIZE" <<'PY'
import json, os, sys
out, bid, ver, build, minos, pub, url, sha, size = sys.argv[1:]
m = {"schemaVersion": 1, "bundleId": bid, "version": ver, "build": int(build), "minOS": minos, "publishedAt": pub,
     "url": url, "sha256": sha, "size": int(size),
     "notes": {"de": os.environ["NOTES_DE"].strip(), "en": os.environ["NOTES_EN"].strip()}}
with open(out, "x", encoding="utf-8") as f:
    f.write(json.dumps(m, ensure_ascii=False, indent=2) + "\n")
PY
chmod 644 "$MANIFEST"

# 5. Signieren (privater Schlüssel nur per Pipe; update-sign legt die .sig mit O_EXCL|O_NOFOLLOW neu an)
step "5/7 Ed25519-Signatur"
mkdir -m 700 "$WORK/tools" "$WORK/verify"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$SRC_DIR/Packaging/update-sign.swift" -o "$WORK/tools/update-sign" 2>"$WORK/tools/build.log" \
  || { cat "$WORK/tools/build.log" >&2; die "Signierwerkzeug ließ sich nicht bauen."; }
fresh "$SIG"
if [[ -n "$KEY_FILE" ]]; then
  "$WORK/tools/update-sign" sign "$MANIFEST" "$SIG" < "$KEY_FILE"
  TEST_PUB="$("$WORK/tools/update-sign" pubkey < "$KEY_FILE")"
  echo "   Testschlüssel aus --key-file (nur Trockenlauf)."
else
  security find-generic-password -s "$KC_SERVICE" -a "$KC_ACCOUNT" -w | "$WORK/tools/update-sign" sign "$MANIFEST" "$SIG" \
    || die "Signieren fehlgeschlagen (Schlüsselbund-Eintrag $KC_SERVICE/$KC_ACCOUNT?)."
  TEST_PUB=""
  echo "   Signiert mit dem Schlüssel aus dem Schlüsselbund ($KC_SERVICE/$KC_ACCOUNT)."
fi

# 6. Selbst-Check mit dem ECHTEN Updater-Code (Public Key, Schema, URL-Regeln, ZIP-Verzeichnis, Baum, Info.plist, Apple-Signatur)
step "6/7 Selbst-Check mit Sources/AppUpdater.swift"
cat > "$WORK/verify/main.swift" <<'SWIFT'
import Foundation
let a = CommandLine.arguments
func fail(_ s: String) -> Never { FileHandle.standardError.write(("SELBST-CHECK FEHLGESCHLAGEN: " + s + "\n").data(using: .utf8)!); exit(1) }
let fm = FileManager.default
guard let manifest = fm.contents(atPath: a[1]), let sig = fm.contents(atPath: a[2]) else { fail("Dateien fehlen") }
let pub = a.count > 5 && !a[5].isEmpty ? a[5] : AppUpdater.Configuration.productionPublicKey
do {
    try AppUpdater.verifySignature(manifest: manifest, signatureFile: sig, publicKeyBase64: pub)
    let m = try AppUpdater.decodeManifest(manifest, configuration: .production)
    let zipURL = URL(fileURLWithPath: a[3])
    guard zipURL.lastPathComponent == m.archiveFileName else { fail("ZIP-Name passt nicht zum Manifest") }
    guard let attrs = try? fm.attributesOfItem(atPath: zipURL.path), (attrs[.size] as? NSNumber)?.int64Value == m.size else { fail("ZIP-Größe ≠ Manifest") }
    try AppUpdater.inspectZip(zipURL)
    let extract = URL(fileURLWithPath: a[4], isDirectory: true)
    try AppUpdater.makePrivateDirectory(extract)
    try AppUpdater.unzip(zipURL, into: extract)
    let app = try AppUpdater.validateExtractedTree(extract)
    try AppUpdater.validateBundleInfo(app, manifest: m, bundleID: "com.m01n.superbubble")
    try AppUpdater.verifyCodeSignature(app)
    print("   Signatur gültig (\(pub == AppUpdater.Configuration.productionPublicKey ? "App-Schlüssel aus AppUpdater.swift" : "Testschlüssel")), Manifest \(m.version) Build \(m.build) gültig, ZIP-Verzeichnis, Baum, Info.plist und Apple-Signatur wie in der App: OK")
} catch let e as UpdateError {
    fail("\(e)")
} catch { fail("\(error)") }
SWIFT
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$SRC_DIR/Sources/AppUpdater.swift" "$SRC_DIR/Sources/L10n.swift" "$WORK/verify/main.swift" \
  -o "$WORK/tools/update-verify" 2>"$WORK/tools/verify-build.log" || { cat "$WORK/tools/verify-build.log" >&2; die "Prüfwerkzeug ließ sich nicht bauen."; }
[[ "$(shasum -a 256 "$ZIP" | cut -d' ' -f1)" == "$SHA" ]] || die "ZIP-Hash hat sich verändert."
"$WORK/tools/update-verify" "$MANIFEST" "$SIG" "$ZIP" "$WORK/verify/extract" "$TEST_PUB"
if [[ -z "$KEY_FILE" ]]; then
  APP_PUB="$(grep -Eo 'productionPublicKey = "[A-Za-z0-9+/=]{44}"' "$SRC_DIR/Sources/AppUpdater.swift" | cut -d'"' -f2)"
  "$WORK/tools/update-sign" verify "$MANIFEST" "$SIG" "$APP_PUB" | sed 's/^/   update-sign: /'
fi

MANIFEST_SHA="$(shasum -a 256 "$MANIFEST" | cut -d' ' -f1)"
SIG_SHA="$(shasum -a 256 "$SIG" | cut -d' ' -f1)"
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
TMPR="$REMOTE_BASE/.publish-tmp-$RUN_ID"
echo
echo "Dateien in $OUT:"
printf '   %-44s %10s Byte  sha256 %s\n' "$ZIP_NAME" "$SIZE" "$SHA" \
  "latest.json" "$(stat -f %z "$MANIFEST")" "$MANIFEST_SHA" "latest.json.sig" "$(stat -f %z "$SIG")" "$SIG_SHA"
echo "Ziel: $REMOTE:$REMOTE_DIR/ (SSH-Port $SSH_PORT)  ->  https://$HOST/updates/"

# 7. Upload
if [[ $DRY -eq 1 ]]; then
  step "7/7 Trockenlauf: würde veröffentlichen (Server NICHT angefasst)"
  echo "   1. mkdir -m 700 $TMPR   (privat, außerhalb des Webroots, selbes Dateisystem)"
  echo "   2. rsync $ZIP_NAME, latest.json, latest.json.sig  ->  $TMPR/"
  echo "   3. Packaging/publish-remote.sh auf dem Server, unter flock $REMOTE_BASE/.publish.lock:"
  echo "      a) Hashes im Temp-Ordner prüfen"
  echo "      b) $REMOTE_DIR/$ZIP_NAME: vorhanden + gleicher SHA-256 -> wiederverwenden; vorhanden + anderer SHA-256 -> ABBRUCH ohne Änderung;"
  echo "         fehlt -> chmod 644, mv -n, remote sha256sum == $SHA"
  echo "      c) latest.json.sig  ->  mv -f, remote sha256sum == $SIG_SHA"
  echo "      d) latest.json (zuletzt)  ->  mv -f, remote sha256sum == $MANIFEST_SHA"
  echo "      e) Temp-Ordner entfernen (auch im Fehlerfall)"
  echo "   4. curl https://$HOST/updates/latest.json.sig und latest.json  ==  lokale Bytes"
  echo
  echo "TROCKENLAUF OK: $OUT"
  exit 0
fi

step "7/7 Upload nach $REMOTE:$REMOTE_DIR"
if [[ $YES -ne 1 ]]; then
  read -r -p "   Superbubble $VERSION (Build $BUILD) jetzt veröffentlichen? Tippe „ja“: " answer
  [[ "$answer" == "ja" ]] || die "Abgebrochen, nichts hochgeladen."
fi
SSH=(ssh -i "$SSH_KEY" -p "$SSH_PORT" -o IdentitiesOnly=yes -o BatchMode=yes)
RSYNC_SSH="ssh -i $SSH_KEY -p $SSH_PORT -o IdentitiesOnly=yes -o BatchMode=yes"
"${SSH[@]}" "$REMOTE" "test -d '$REMOTE_DIR' && mkdir -m 700 '$TMPR'" || die "Zielordner fehlt oder Temp-Ordner nicht anlegbar."
remote_cleanup() { "${SSH[@]}" "$REMOTE" "rm -rf '$TMPR'" >/dev/null 2>&1 || true; }
trap 'remote_cleanup; cleanup' EXIT
COPYFILE_DISABLE=1 rsync -rt --no-owner --no-group --chmod=Fu+rw,Fugo-x,Fgo-rw -e "$RSYNC_SSH" "$ZIP" "$MANIFEST" "$SIG" "$REMOTE:$TMPR/" || die "Upload in den Temp-Ordner fehlgeschlagen."
"${SSH[@]}" "$REMOTE" sh -s -- "$REMOTE_BASE" "$REMOTE_DIR" "$TMPR" "$ZIP_NAME" "$SHA" "$MANIFEST_SHA" "$SIG_SHA" \
  < "$SRC_DIR/Packaging/publish-remote.sh" | sed 's/^/   /' || die "Veröffentlichung auf dem Server abgebrochen (siehe oben)."
for f in latest.json.sig latest.json; do
  got="$(curl -fsS --proto '=https' --max-time 30 -H 'Cache-Control: no-cache' "https://$HOST/updates/$f" | shasum -a 256 | cut -d' ' -f1)"
  want="$([[ $f == latest.json ]] && echo "$MANIFEST_SHA" || echo "$SIG_SHA")"
  [[ "$got" == "$want" ]] || die "https://$HOST/updates/$f liefert andere Bytes als hochgeladen."
done
echo
echo "VERÖFFENTLICHT: Superbubble $VERSION (Build $BUILD) – https://$HOST/updates/latest.json"
