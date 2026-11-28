#!/usr/bin/env bash
# Prüft den gemeinsamen WhisperService mit Silero-VAD an unverändertem App-Code, echter Engine, eigenem Port, ohne Mikrofon/GUI:
#   run.sh fehlend    <engine> <modell> [port]                      fehlendes/falsches VAD-Modell -> klarer Fehler
#   run.sh proben     <engine> <modell> <vad-modell> <port> <wav>…   Texte je Probe (leer = leerer Erfolg)
#   run.sh controller <engine> <modell> <vad-modell> <geraeusch.wav> [port]   leerer Text über den Controller (retry)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/../../Sources"
WORK="${VADCHECK_WORK:-/tmp/superbubble-work/vadcheck/pruefung}"
mkdir -p "$WORK"
SWIFTC=(swiftc -O -swift-version 5 -target arm64-apple-macos14.0)
prep() { mkdir -p "$WORK/src-$1"; cp "$HERE/$2" "$WORK/src-$1/main.swift"; echo "$WORK/src-$1/main.swift"; }
freeport() { if lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; then echo "Port $1 ist belegt – Prüfung wird nicht gestartet." >&2; exit 3; fi; }
case "${1:-}" in
  fehlend)
    PORT="${4:-18973}"; freeport "$PORT"
    "${SWIFTC[@]}" "$SRC/WhisperService.swift" "$SRC/L10n.swift" "$SRC/ShoutText.swift" "$SRC/AudioCapture.swift" "$(prep dienst dienst_main.swift)" -o "$WORK/vadcheck-dienst" -framework Foundation -framework AVFoundation -framework Accelerate
    "$WORK/vadcheck-dienst" fehlend "$2" "$3" "$PORT" "$WORK/fehlend-daten" ;;
  proben)
    PORT="$5"; freeport "$PORT"
    "${SWIFTC[@]}" "$SRC/WhisperService.swift" "$SRC/L10n.swift" "$SRC/ShoutText.swift" "$SRC/AudioCapture.swift" "$(prep dienst dienst_main.swift)" -o "$WORK/vadcheck-dienst" -framework Foundation -framework AVFoundation -framework Accelerate
    ENG="$2"; MOD="$3"; VAD="$4"; shift 5
    "$WORK/vadcheck-dienst" proben "$ENG" "$MOD" "$VAD" "$PORT" "$@" ;;
  controller)
    PORT="${6:-18973}"; freeport "$PORT"
    "${SWIFTC[@]}" "$SRC/DictationController.swift" "$SRC/MediaDucking.swift" "$SRC/SoundEffects.swift" "$SRC/HotkeyMonitor.swift" "$SRC/TextCleanup.swift" "$SRC/L10n.swift" "$SRC/AudioCapture.swift" "$SRC/WhisperService.swift" "$SRC/ShoutText.swift" "$SRC/ModelStore.swift" \
      "$SRC/HistoryStore.swift" "$SRC/PasteService.swift" "$SRC/MemoryDefaults.swift" "$(prep controller controller_main.swift)" -o "$WORK/vadcheck-controller" \
      -framework Cocoa -framework AVFoundation -framework Accelerate -framework ApplicationServices -framework CryptoKit
    "$WORK/vadcheck-controller" "$2" "$3" "$4" "$5" "$WORK/controller-daten" "$PORT" ;;
  *) echo "Aufruf: run.sh fehlend|proben|controller …" >&2; exit 64 ;;
esac
