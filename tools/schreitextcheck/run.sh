#!/usr/bin/env bash
# Abschnittsweise Großschreibung beim Schreien prüfen (kein App-Start, kein Mikrofon, eigener Port).
# Erzeugt Test-Sprache mit `say` (Stimme Anna, de_DE): drei Sätze, ruhig (-12 dB) bzw. gebrüllt (+12 dB, weich begrenzt).
# Aufruf: run.sh [arbeitsordner] [engine] [modell] [vad-modell] [port]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/../../Sources"
WORK="${1:-/tmp/superbubble-work/schreitextcheck}"
# Nie die installierten Apps oder ihre Datenordner (auch nicht lesend): Engine aus dem eigenen Release-Arbeitsordner,
# VAD aus dem Quellbaum, Modell nur über einen ausdrücklich genannten Pfad (sonst entfällt der Ende-zu-Ende-Teil).
ENGINE="${2:-/tmp/superbubble-work/superbubble-package/engine/whisper-server}"
MODEL="${3:-${SCHREITEXT_MODEL:-}}"
VAD="${4:-$HERE/../../Resources/ggml-silero-v6.2.0.bin}"
case "$ENGINE$MODEL$VAD" in
  *"/Applications/"*|*"Application Support/Bubblehead"*|*"Application Support/Superbubble"*)
    echo "FEHLER: Engine/Modell/VAD dürfen nicht aus installierten Apps oder deren Datenordnern kommen." >&2; exit 2 ;;
esac
PORT="${5:-18979}"
mkdir -p "$WORK/src" "$WORK/mischen-src"
say -v Anna -o "$WORK/s1.wav" --data-format=LEI16@16000 "Heute habe ich ganz ruhig den Einkauf erledigt und den Tisch gedeckt."
say -v Anna -o "$WORK/s2.wav" --data-format=LEI16@16000 "Jetzt reicht es mir aber wirklich, räum sofort dein Zimmer auf!"
say -v Anna -o "$WORK/s3.wav" --data-format=LEI16@16000 "Danach haben wir gemütlich zusammen Tee getrunken."
# Langer Satz für die Wortgrenzen: whisper-server bricht verbose_json-Segmente nach ~60 Zeichen um (gemessen 27.11.2026).
say -v Anna -o "$WORK/wortgrenzen.wav" --data-format=LEI16@16000 "Ich habe heute Vormittag gegoogelt, ob die Autistin angerannt kam. Weißt du, was ich meine? Am Vormittag war es ruhig, aber dann ist sie zur Haltestelle angerannt."
cp "$HERE/main.swift" "$WORK/src/main.swift"
cp "$HERE/mischen.swift" "$WORK/mischen-src/main.swift"   # Anweisungen auf oberster Ebene nur in main.swift erlaubt
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$SRC/AudioCapture.swift" "$SRC/L10n.swift" "$WORK/mischen-src/main.swift" -o "$WORK/mischen" \
  -framework AVFoundation -framework Accelerate
"$WORK/mischen" "$WORK"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$SRC/AudioCapture.swift" "$SRC/L10n.swift" "$SRC/ShoutText.swift" "$SRC/WhisperService.swift" "$SRC/MemoryDefaults.swift" \
  "$WORK/src/main.swift" -o "$WORK/schreitextcheck" -framework AVFoundation -framework Accelerate
if [[ -x "$ENGINE" && -f "$MODEL" && -f "$VAD" ]]; then
  "$WORK/schreitextcheck" "$WORK" "$ENGINE" "$MODEL" "$VAD" "$PORT"
else
  echo "Hinweis: Engine/Modell/VAD nicht gefunden – Ende-zu-Ende-Teil entfällt."
  "$WORK/schreitextcheck" "$WORK"
fi
