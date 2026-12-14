#!/usr/bin/env bash
# Gezielte Prüfungen der Korrekturrunde vom 17.11.2026 an unverändertem App-Code, ohne die Lab-App zu starten:
#   paste    Einfüge-Entscheidung (alle Kombinationen)
#   modell   atomarer Modelltausch in einem eigenen Testordner
#   autostart  Autostart (SMAppService) nur auf Klick, in Testläufen gesperrt
#   migration  SuperbubbleMigration: APFS-Klon, Quelle read-only, nie überschreiben, Symlinks/.part/fremd ignoriert, nie im Testlauf
#   update   Selbst-Updater: Ed25519, URL-/Redirect-Regeln, Limits, SHA-256, Baum, Codesignatur, Installierbarkeit, --apply-update
#   space    Figur/Ziel-Marke auf allen Schreibtischen (Spaces), Heilung verlorener Space-Zuordnung, Zero-Idle
#   menu     Menüleisten-Menü, Rechtsklick-Kontextmenü, Hauptmenü, Rechtsklick greift nie, Einstellungsfenster-Logik
#   whisper  Verifikation, Abbruch, Timeout und echter verwaister Test-Listener (isolierter Port), danach die Zweitlauf-Prüfung
#   schleife   Schleifen-Wächter TranscriptGuard (reine Funktionen): Satz- und Wortgruppen-Schleifen, Engine-Einheiten, Negativproben, Urteil je Lauf
#   zweitlauf  Zweitlauf ohne Fenster-Kontext über WhisperService und Diktier-Controller gegen den Test-Listener (läuft auch in „whisper“),
#              dazu Zweitlauf ohne verwertbaren Text, widersprüchliche Läufe und Auftragswechsel mit Wiedereintritt
#   dienst   Abbruch während Modellladen / laufender Inferenz mit echter Engine: run.sh dienst <engine> <modell> <kurz.wav> <lang.wav> [port]
#   controller  derselbe Abbruch über den Diktier-Controller (History/Aufnahme bleiben): run.sh controller <engine> <modell> <lang.wav> [port]
#   mikro    Mikrofon-Erkennung vor dem Start (Deckel, Geräteliste, Stummschaltung), Überwachung auf totes Signal, Rettung bereits
#            gesprochener Sprache bei Mikrofonausfall. Ohne echtes Mikrofon, ohne Ton, ohne Engine; liest Geräte-Eigenschaften nur.
# dienst/controller brauchen seit der VAD-Einbindung das VAD-Modell: Umgebungsvariable BUBBLEHEAD_VADMODEL=<Pfad zu ggml-silero-v6.2.0.bin> (nur für diese Prüfungen).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/../../Sources"
WORK="${FIXCHECK_WORK:-/tmp/superbubble-work/fixcheck}"
mkdir -p "$WORK"
SWIFTC=(swiftc -O -swift-version 5 -target arm64-apple-macos14.0)
# Swift erlaubt Anweisungen auf oberster Ebene nur in einer Datei namens main.swift -> Prüfprogramm dorthin kopieren.
prep() { mkdir -p "$WORK/src-$1"; cp "$HERE/$2" "$WORK/src-$1/main.swift"; echo "$WORK/src-$1/main.swift"; }
# Alle App-Quellen außer der App-main.swift (für Prüfungen, die viele Typen brauchen).
APPFILES=(); for f in "$SRC"/*.swift; do [[ "$(basename "$f")" == "main.swift" ]] || APPFILES+=("$f"); done
APPFW=(-framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore -framework AVFoundation -framework Accelerate
       -framework ApplicationServices -framework CryptoKit -framework ServiceManagement -framework Security -framework IOKit)
case "${1:-}" in
  paste)
    "${SWIFTC[@]}" "$SRC/PasteService.swift" "$SRC/L10n.swift" "$SRC/DictationController.swift" "$SRC/MediaDucking.swift" "$SRC/SoundEffects.swift" "$SRC/HotkeyMonitor.swift" "$SRC/TextCleanup.swift" "$SRC/AudioCapture.swift" "$SRC/WhisperService.swift" \
      "$SRC/ShoutText.swift" "$SRC/ModelStore.swift" "$SRC/HistoryStore.swift" "$SRC/MemoryDefaults.swift" "$(prep paste paste_main.swift)" -o "$WORK/pastecheck" \
      -framework Cocoa -framework ApplicationServices -framework AVFoundation -framework Accelerate -framework CryptoKit -framework IOKit
    "$WORK/pastecheck" "$SRC" "$WORK" ;;
  modell)
    "${SWIFTC[@]}" "$SRC/ModelStore.swift" "$SRC/L10n.swift" "$SRC/MemoryDefaults.swift" "$(prep modell model_main.swift)" -o "$WORK/modelcheck" -framework Foundation -framework CryptoKit
    "$WORK/modelcheck" "$WORK/modelltausch" ;;
  autostart)
    "${SWIFTC[@]}" "$SRC/LaunchAtLogin.swift" "$SRC/L10n.swift" "$(prep autostart autostart_main.swift)" -o "$WORK/autostartcheck" -framework Foundation -framework ServiceManagement
    "$WORK/autostartcheck" "$SRC/AppDelegate.swift" ;;
  migration)
    "${SWIFTC[@]}" "${APPFILES[@]}" "$(prep migration migration_main.swift)" -o "$WORK/migrationcheck" "${APPFW[@]}"
    "$WORK/migrationcheck" "$WORK/migration-feld" "$SRC" ;;
  d1)
    "${SWIFTC[@]}" "${APPFILES[@]}" "$(prep d1 d1_main.swift)" -o "$WORK/d1check" "${APPFW[@]}"
    "$WORK/d1check" "$WORK" "$HERE/../../Resources" ;;
  belly)
    case "$WORK" in /tmp/?*|/private/tmp/?*) ;; *) echo "Bauch-Prüfung benötigt einen temporären Arbeitsordner." >&2; exit 2 ;; esac
    ROOT="$(cd "$HERE/../.." && pwd)"
    # Interne Regressionsprüfung gegen den nicht veröffentlichten Entwicklungsstand 67941cd (nicht im öffentlichen Prüfangebot).
    git -C "$ROOT" cat-file -e 67941cd:Resources/Shaders.metal 2>/dev/null || {
      echo "fixcheck belly: braucht den Entwicklungsstand 67941cd, der nicht Teil dieses Repositorys ist (interne Prüfung)." >&2; exit 3; }
    git -C "$ROOT" show 67941cd:Resources/Shaders.metal > "$WORK/belly-reference.metal"
    "${SWIFTC[@]}" "${APPFILES[@]}" "$(prep belly belly_main.swift)" -o "$WORK/bellycheck" "${APPFW[@]}"
    "$WORK/bellycheck" "$ROOT/Resources" "$WORK/belly-reference.metal" "$WORK" ;;
  space)
    # Figur + Ziel-Marke auf allen Schreibtischen: Konfiguration, Fehlerzustand vom 28.11.2026 an EIGENEN Fenstern nachgestellt,
    # Heilung bei wake()/Space-Wechsel, Zero-Idle verborgen. Schaltet nie Spaces um, aktiviert keine App, keine Aufnahme.
    "${SWIFTC[@]}" "${APPFILES[@]}" "$(prep space space_main.swift)" -o "$WORK/spacecheck" "${APPFW[@]}" -framework ScreenCaptureKit -framework CoreMedia -framework CoreVideo
    case "$WORK" in /tmp/?*|/private/tmp/?*) ;; *) echo "Space-Prüfung benötigt einen temporären Arbeitsordner." >&2; exit 2 ;; esac
    "$WORK/spacecheck" "$HERE/../../Resources" "$SRC" "$WORK" ;;
  menu)
    "${SWIFTC[@]}" "${APPFILES[@]}" "$(prep menu menu_main.swift)" -o "$WORK/menucheck" "${APPFW[@]}"
    "$WORK/menucheck" "$HERE/../../Resources/Shaders.metal" "$WORK/menu-feld" "$SRC" ;;
  update)
    # Selbst-Updater gegen lokalen Loopback-Server (127.0.0.1, ephemerer Ed25519-Testschlüssel). Kein Internet, kein Schlüsselbund,
    # /Applications wird nur lesend geprüft. Braucht ein frisch gebautes Bundle: run.sh update [<Superbubble.app>]
    case "$WORK" in /tmp/?*|/private/tmp/?*) ;; *) echo "Update-Prüfung benötigt einen temporären Arbeitsordner." >&2; exit 2 ;; esac
    APP="${2:-${LAB_OUT_DIR:-/tmp/superbubble-work/superbubble-build}/Superbubble.app}"
    case "$APP" in /Applications*) echo "Update-Prüfung nie gegen /Applications." >&2; exit 2 ;; esac
    [[ -x "$APP/Contents/MacOS/Superbubble" ]] || { echo "Gebautes Bundle fehlt: $APP (erst build.sh)" >&2; exit 2; }
    "${SWIFTC[@]}" "${APPFILES[@]}" "$(prep update update_main.swift)" -o "$WORK/updatecheck" "${APPFW[@]}"
    "$WORK/updatecheck" "$WORK" "$APP" "$SRC" ;;
  mikro)
    case "$WORK" in /tmp/?*|/private/tmp/?*) ;; *) echo "Mikrofon-Prüfung benötigt einen temporären Arbeitsordner." >&2; exit 2 ;; esac
    "${SWIFTC[@]}" "$SRC/DictationController.swift" "$SRC/MediaDucking.swift" "$SRC/SoundEffects.swift" "$SRC/HotkeyMonitor.swift" "$SRC/TextCleanup.swift" "$SRC/L10n.swift" "$SRC/AudioCapture.swift" "$SRC/WhisperService.swift" "$SRC/ShoutText.swift" "$SRC/ModelStore.swift" \
      "$SRC/HistoryStore.swift" "$SRC/PasteService.swift" "$SRC/MemoryDefaults.swift" "$SRC/TranscriptGuard.swift" "$(prep mikro mikro_main.swift)" -o "$WORK/mikrocheck" \
      -framework Cocoa -framework AVFoundation -framework Accelerate -framework ApplicationServices -framework CryptoKit -framework IOKit
    "$WORK/mikrocheck" "$WORK" "$HERE/../../Resources" ;;
  schleife)
    "${SWIFTC[@]}" "$SRC/TranscriptGuard.swift" "$(prep schleife schleife_main.swift)" -o "$WORK/schleifecheck" -framework Foundation
    "$WORK/schleifecheck" ;;
  whisper|zweitlauf)
    case "$WORK" in /tmp/?*|/private/tmp/?*) ;; *) echo "Whisper-Test benötigt einen temporären Arbeitsordner." >&2; exit 2 ;; esac
    FIELD="$(mktemp -d "$WORK/whisper.XXXXXX")"
    trap 'rm -rf "$FIELD"' EXIT
    clang -Wall -Wextra -Werror "$HERE/whisper_listener.c" -o "$FIELD/whisper-server"
    codesign --force --sign - --options runtime "$FIELD/whisper-server"
    if [[ "$1" == "whisper" ]]; then
      "${SWIFTC[@]}" "$SRC/WhisperService.swift" "$SRC/L10n.swift" "$SRC/ShoutText.swift" "$(prep whisper whisper_main.swift)" -o "$WORK/whispercheck" -framework Foundation
      codesign --force --sign - --options runtime "$WORK/whispercheck"
      "$WORK/whispercheck" "$FIELD" "$HERE/../../Resources"
    fi
    # Zweitlauf: derselbe Listener spielt die Engine nach Skript (WHISPER_TEST_SCRIPT), mit dem echten Schleifen-Wächter.
    "${SWIFTC[@]}" "$SRC/DictationController.swift" "$SRC/MediaDucking.swift" "$SRC/SoundEffects.swift" "$SRC/HotkeyMonitor.swift" "$SRC/TextCleanup.swift" "$SRC/L10n.swift" "$SRC/AudioCapture.swift" "$SRC/WhisperService.swift" "$SRC/ShoutText.swift" "$SRC/ModelStore.swift" \
      "$SRC/HistoryStore.swift" "$SRC/PasteService.swift" "$SRC/MemoryDefaults.swift" "$SRC/TranscriptGuard.swift" "$(prep zweitlauf zweitlauf_main.swift)" -o "$WORK/zweitlaufcheck" \
      -framework Cocoa -framework AVFoundation -framework Accelerate -framework ApplicationServices -framework CryptoKit -framework IOKit
    codesign --force --sign - --options runtime "$WORK/zweitlaufcheck"
    "$WORK/zweitlaufcheck" "$FIELD" "$HERE/../../Resources" ;;
  dienst)
    PORT="${6:-18973}"
    if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then echo "Port $PORT ist belegt – Prüfung wird nicht gestartet." >&2; exit 3; fi
    "${SWIFTC[@]}" "$SRC/WhisperService.swift" "$SRC/L10n.swift" "$SRC/ShoutText.swift" "$SRC/TranscriptGuard.swift" "$(prep dienst service_main.swift)" -o "$WORK/servicecheck" -framework Foundation
    "$WORK/servicecheck" "$2" "$3" "$4" "$5" "$PORT" ;;
  controller)
    PORT="${5:-18973}"
    if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then echo "Port $PORT ist belegt – Prüfung wird nicht gestartet." >&2; exit 3; fi
    "${SWIFTC[@]}" "$SRC/DictationController.swift" "$SRC/MediaDucking.swift" "$SRC/SoundEffects.swift" "$SRC/HotkeyMonitor.swift" "$SRC/TextCleanup.swift" "$SRC/L10n.swift" "$SRC/AudioCapture.swift" "$SRC/WhisperService.swift" "$SRC/ShoutText.swift" "$SRC/ModelStore.swift" \
      "$SRC/HistoryStore.swift" "$SRC/PasteService.swift" "$SRC/MemoryDefaults.swift" "$SRC/TranscriptGuard.swift" "$(prep controller controller_main.swift)" -o "$WORK/controllercheck" \
      -framework Cocoa -framework AVFoundation -framework Accelerate -framework ApplicationServices -framework CryptoKit -framework IOKit
    "$WORK/controllercheck" "$2" "$3" "$4" "$WORK/controller-daten" "$PORT" ;;
  *) echo "Aufruf: run.sh paste|modell|autostart|migration|belly|space|menu|update|d1|mikro|whisper|schleife|zweitlauf|dienst|controller …" >&2; exit 64 ;;
esac
