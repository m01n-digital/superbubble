#!/usr/bin/env bash
# Pflicht-Sichtprüfung: echter Bundle-Fenstertest (offscreen, kein Fokus-Klau, keine Bildschirmaufnahme) in Deutsch UND Englisch,
# jeweils Hell- und Dunkelmodus.
# Aufruf: run.sh [Superbubble.app] [arbeitsordner unter /tmp]
# Jeder Lauf bekommt einen FRISCHEN, neu angelegten Laufordner <arbeitsordner>/fenstertest-<zeitstempel>/ (daten/ + fenster/);
# es wird nichts gelöscht. Danach werden nur die erzeugten PNGs veröffentlicht nach:
#   <arbeitsordner>/fenster/einstellungen-<bereich>-{hell,dunkel}.png, einstellungen-<bereich>-en-{hell,dunkel}.png,
#   history-{hell,dunkel}.png, history-en-{hell,dunkel}.png (24 Einzel-PNGs),
#   einstellungen-allgemein-offen-<v>.png und einrichtung-{modell,mikrofon,bedienungshilfen,fertig}-<v>.png
#   (20 Einrichtungs-PNGs, <v> = hell, dunkel, en-hell, en-dunkel) und
#   <arbeitsordner>/superbubble-ui-<v>.png (4 Kontaktbögen) sowie <arbeitsordner>/superbubble-einrichtung-<v>.png (4 Kontaktbögen)
set -euo pipefail
APP="${1:-/tmp/superbubble-work/superbubble-build/Superbubble.app}"
WORK="${2:-/tmp/superbubble-work/fenstertest}"
case "$WORK" in /tmp/?*|/private/tmp/?*) ;; *) echo "FEHLER: Arbeitsordner muss unter /tmp liegen: $WORK" >&2; exit 2 ;; esac
mkdir -p "$WORK"
RUN="$WORK/fenstertest-$(date +%Y%m%d-%H%M%S)-$$"
mkdir "$RUN"            # schlägt fehl, falls er schon existiert -> nie fremde Daten benutzen
# Sich ausschließende Testmodi müssen VOR jedem Start abgewiesen werden (Exit != 0, keine Bilder, kein Modelltest/Download).
set +e
"$APP/Contents/MacOS/Superbubble" --fenstertest --modelltest 0 --daten "$RUN/konflikt-daten" --ausgabe "$RUN/konflikt-fenster" 2>"$RUN/konflikt.log"
MIX=$?
set -e
if [[ "$MIX" == 0 || -e "$RUN/konflikt-fenster" || -e "$RUN/konflikt-daten" ]] || ! grep -q "schließen sich aus" "$RUN/konflikt.log"; then
  echo "FEHLER: --fenstertest --modelltest wurde nicht abgewiesen (Exit $MIX)" >&2; exit 1
fi
echo "Moduskonflikt --fenstertest --modelltest abgewiesen: Exit $MIX, $(cat "$RUN/konflikt.log")"
"$APP/Contents/MacOS/Superbubble" --fenstertest --daten "$RUN/daten" --ausgabe "$RUN/fenster"
PNGS=(); SETUP=()
for v in hell dunkel en-hell en-dunkel; do
  for b in allgemein figur modell woerterbuch diagnose; do PNGS+=("$RUN/fenster/einstellungen-$b-$v.png"); done
  PNGS+=("$RUN/fenster/history-$v.png")
  SETUP+=("$RUN/fenster/einstellungen-allgemein-offen-$v.png")
  for s in modell mikrofon bedienungshilfen fertig; do SETUP+=("$RUN/fenster/einrichtung-$s-$v.png"); done
done
# Optik & Licht: „Figur & Aussehen“ mit eingeschalteter Götterspeise-Vorschau (4 PNGs, nur Abbildung, nichts gespeichert).
# Dazu dieselbe Karte auf einem M2 mit 8 GiB: Götterspeise gesperrt, klassisches Gel bleibt aktiv (4 PNGs), und die Seite mit
# aktiver eigener Farbe (7. Farbfeld, Wunschfarbe Violett, 4 PNGs, dazu 4 PNGs bei 700 pt Mindestbreite).
OPTIK=("$RUN"/fenster/einstellungen-optik-{hell,dunkel,en-hell,en-dunkel}.png "$RUN"/fenster/einstellungen-optik-gesperrt-{hell,dunkel,en-hell,en-dunkel}.png
       "$RUN"/fenster/einstellungen-figur-eigene-{hell,dunkel,en-hell,en-dunkel}.png    # eigene Farbe (Farb-ID 6) aktiv
       "$RUN"/fenster/einstellungen-figur-eigene-700-{hell,dunkel,en-hell,en-dunkel}.png)   # dasselbe bei 700 pt Mindestbreite
SHEETS=("$RUN"/fenster/superbubble-ui-{hell,dunkel,en-hell,en-dunkel}.png)
SETUPSHEETS=("$RUN"/fenster/superbubble-einrichtung-{hell,dunkel,en-hell,en-dunkel}.png)
for f in "${PNGS[@]}" "${OPTIK[@]}" "${SHEETS[@]}" "${SETUP[@]}" "${SETUPSHEETS[@]}"; do
  [[ -s "$f" ]] || { echo "FEHLER: fehlt oder leer: $f" >&2; exit 1; }
done
[[ "${#PNGS[@]}" == 24 && "${#SHEETS[@]}" == 4 ]] || { echo "FEHLER: ${#PNGS[@]} Einzel-PNGs / ${#SHEETS[@]} Kontaktbögen statt 24 / 4" >&2; exit 1; }
[[ "${#SETUP[@]}" == 20 && "${#SETUPSHEETS[@]}" == 4 ]] || { echo "FEHLER: ${#SETUP[@]} Einrichtungs-PNGs / ${#SETUPSHEETS[@]} Einrichtungs-Bögen statt 20 / 4" >&2; exit 1; }
mkdir -p "$WORK/fenster"
cp "${PNGS[@]}" "${OPTIK[@]}" "${SHEETS[@]}" "${SETUP[@]}" "${SETUPSHEETS[@]}" "$WORK/fenster/"
cp "${SHEETS[@]}" "${SETUPSHEETS[@]}" "$WORK/"
echo "Fenstertest: Laufordner $RUN; 24 + 16 Optik + 20 Einzel-PNGs in $WORK/fenster, Kontaktbögen $WORK/superbubble-ui-{hell,dunkel,en-hell,en-dunkel}.png und $WORK/superbubble-einrichtung-{hell,dunkel,en-hell,en-dunkel}.png"
