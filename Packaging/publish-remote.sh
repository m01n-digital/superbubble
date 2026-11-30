#!/bin/sh
# Server-Teil von `Packaging/publish-update.sh` (läuft per `ssh … sh -s -- <argumente> < publish-remote.sh` auf dem Update-Server).
#   publish-remote.sh <basis> <updates-ordner> <temp-ordner> <zip-name> <zip-sha256> <manifest-sha256> <sig-sha256>
# Erwartet die drei Dateien bereits im privaten Temp-Ordner <basis>/.publish-tmp-<lauf-id>/ (selbes Dateisystem wie der Webroot).
# Ablauf unter einer Sperre außerhalb des Webroots (<basis>/.publish.lock):
#   1. Hashes der hochgeladenen Dateien prüfen.
#   2. ZIP: existiert es schon, nur bei identischem SHA-256 wiederverwenden, sonst harter Abbruch ohne Änderung
#      (eine veröffentlichte, als immutable cachebare ZIP-Adresse bekommt nie andere Bytes). Neu: chmod 644, `mv -n`, prüfen.
#   3. latest.json.sig per `mv -f`, prüfen.
#   4. latest.json zuletzt per `mv -f`, prüfen.
# Läuft das Skript als root, werden die drei hochgeladenen Dateien vor dem Verschieben auf 0:0 gesetzt (kein Eigentümer des
# Upload-Rechners im Webroot, z. B. keine macOS-UID 501); als Nicht-root bleibt der Eigentümer unverändert (lokale Tests).
# Der Temp-Ordner wird in jedem Fall entfernt. Exit: 0 ok, 2 Aufruf/Umgebung, 3 Sperre, 4 ZIP-Konflikt, 5 Prüfung fehlgeschlagen.
set -eu
[ "$#" -eq 7 ] || { echo "Aufruf: publish-remote.sh <basis> <updates> <temp> <zip> <zip-sha> <manifest-sha> <sig-sha>" >&2; exit 2; }
BASE=$1 DIR=$2 TMPD=$3 ZIP=$4 ZSHA=$5 MSHA=$6 SSHA=$7
case "$TMPD" in "$BASE"/.publish-tmp-*) ;; *) echo "Temp-Ordner unerwartet: $TMPD" >&2; exit 2 ;; esac
case "$TMPD" in *..*|*/./*) echo "Temp-Ordner unerwartet: $TMPD" >&2; exit 2 ;; esac
trap 'rm -rf "$TMPD"' EXIT
case "$ZIP" in Superbubble-*-build*-arm64.zip) ;; *) echo "ZIP-Name unerwartet: $ZIP" >&2; exit 2 ;; esac
case "$ZIP" in */*|*..*) echo "ZIP-Name unerwartet: $ZIP" >&2; exit 2 ;; esac
[ -d "$DIR" ] && [ ! -L "$DIR" ] || { echo "Zielordner fehlt: $DIR" >&2; exit 2; }
[ -d "$TMPD" ] && [ ! -L "$TMPD" ] || { echo "Temp-Ordner fehlt: $TMPD" >&2; exit 2; }
sha() { sha256sum "$1" | cut -d' ' -f1; }
# Gerätenummern getrennt lesen: nur zwei erfolgreiche, nichtleere, numerische und gleiche Werte gelten als „selbes
# Dateisystem“ (zwei gescheiterte `stat` mit leerer Ausgabe dürfen nie als gleich durchgehen).
d1=$(stat -c %d "$TMPD") || d1=""
d2=$(stat -c %d "$DIR") || d2=""
case "$d1$d2" in *[!0-9]*) d1="" ;; esac
[ -n "$d1" ] && [ -n "$d2" ] && [ "$d1" = "$d2" ] || { echo "Temp-Ordner liegt nicht nachweislich auf dem Dateisystem des Webroots" >&2; exit 2; }

exec 9>"$BASE/.publish.lock"
flock -w 120 9 || { echo "Eine andere Veröffentlichung läuft noch" >&2; exit 3; }

for f in "$ZIP:$ZSHA" "latest.json:$MSHA" "latest.json.sig:$SSHA"; do
  name=${f%%:*}; want=${f#*:}
  [ -f "$TMPD/$name" ] && [ ! -L "$TMPD/$name" ] || { echo "Upload fehlt: $name" >&2; exit 5; }
  [ "$(sha "$TMPD/$name")" = "$want" ] || { echo "Upload beschädigt: $name" >&2; exit 5; }
done

if [ -e "$DIR/$ZIP" ] || [ -L "$DIR/$ZIP" ]; then
  if [ -f "$DIR/$ZIP" ] && [ ! -L "$DIR/$ZIP" ] && [ "$(sha "$DIR/$ZIP")" = "$ZSHA" ]; then
    echo "ZIP $ZIP ist bereits mit identischen Bytes veröffentlicht: wiederverwendet"
  else
    echo "ABBRUCH: $ZIP existiert bereits mit ANDEREN Bytes. Nichts geändert (veröffentlichte ZIP-Adressen sind unveränderlich)." >&2
    exit 4
  fi
else
  chmod 644 "$TMPD/$ZIP"
  [ "$(id -u)" -ne 0 ] || chown 0:0 "$TMPD/$ZIP"
  mv -n "$TMPD/$ZIP" "$DIR/$ZIP"
  [ -f "$DIR/$ZIP" ] && [ "$(sha "$DIR/$ZIP")" = "$ZSHA" ] || { echo "ZIP nach dem Verschieben falsch" >&2; exit 5; }
  echo "ZIP $ZIP veröffentlicht"
fi

chmod 644 "$TMPD/latest.json.sig" "$TMPD/latest.json"
[ "$(id -u)" -ne 0 ] || chown 0:0 "$TMPD/latest.json.sig" "$TMPD/latest.json"
mv -f "$TMPD/latest.json.sig" "$DIR/latest.json.sig"
[ "$(sha "$DIR/latest.json.sig")" = "$SSHA" ] || { echo "latest.json.sig nach dem Verschieben falsch" >&2; exit 5; }
echo "latest.json.sig veröffentlicht"
mv -f "$TMPD/latest.json" "$DIR/latest.json"
[ "$(sha "$DIR/latest.json")" = "$MSHA" ] || { echo "latest.json nach dem Verschieben falsch" >&2; exit 5; }
echo "latest.json veröffentlicht"
