#!/usr/bin/env bash
# Schreibt die Drittanbieter-Hinweise für ein App-Bundle MIT eingebetteter Sprach-Engine (whisper-server).
# Wird von build.sh (Eigenbau mit SUPERBUBBLE_ENGINE) und Packaging/build-release.sh benutzt, damit beide Wege
# dieselben Hinweise und Lizenztexte ins Bundle legen.
# Aufruf: write-notices.sh <ausgabedatei> <engine-manifest.txt> [transcribe.cpp]
#   engine-manifest.txt ist die Datei, die Packaging/build-engine.sh neben whisper-server schreibt. Ihre erste Zeile muss
#   den gepinnten whisper.cpp-Stand nennen; nur für genau diesen Stand sind die Angaben unten geprüft.
set -euo pipefail

PKG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIC="$PKG_DIR/licenses"
WHISPER_TAG="v1.9.5"
WHISPER_COMMIT="d1be6fde11ac6e0407606b4e42fe72d34add8037"

OUT="${1:-}"
MANIFEST="${2:-}"
[[ -n "$OUT" && -n "$MANIFEST" ]] || { echo "Aufruf: write-notices.sh <ausgabedatei> <engine-manifest.txt> [transcribe.cpp]" >&2; exit 2; }
[[ -f "$MANIFEST" ]] || { echo "FEHLER: Engine-Manifest '$MANIFEST' fehlt (wird von Packaging/build-engine.sh geschrieben)." >&2; exit 2; }
if [[ "$(head -1 "$MANIFEST")" != "whisper.cpp $WHISPER_TAG $WHISPER_COMMIT" ]]; then
  echo "FEHLER: Engine-Manifest nennt '$(head -1 "$MANIFEST")', erwartet 'whisper.cpp $WHISPER_TAG $WHISPER_COMMIT'." >&2
  echo "        Die Drittanbieter-Hinweise sind nur für diesen whisper.cpp-Stand geprüft." >&2
  exit 2
fi
LICENSES=(whisper.cpp-ggml cpp-httplib-0.20.0 nlohmann-json-3.11.2 stb_vorbis-1.22 miniaudio-0.11.24 openai-whisper-model)
for f in "${LICENSES[@]}"; do
  [[ -f "$LIC/$f-LICENSE.txt" ]] || { echo "FEHLER: Lizenztext $LIC/$f-LICENSE.txt fehlt." >&2; exit 2; }
done

{
  echo "Superbubble: Hinweise zu enthaltenen Drittkomponenten / Third-party notices"
  echo
  echo "Contents/MacOS/whisper-server ist ein statischer Build von whisper.cpp $WHISPER_TAG (Commit $WHISPER_COMMIT,"
  echo "https://github.com/ggml-org/whisper.cpp, MIT), mit lokalem Server-Patch Packaging/patches/whisper-server-window-context.patch"
  echo "auf examples/server/server.cpp. Darin einkompiliert:"
  echo "  - ggml (Teil von whisper.cpp, MIT)"
  echo "  - cpp-httplib 0.20.0 (examples/server/httplib.h, MIT). Die eingebundene Kopfdatei trägt den Vermerk"
  echo "    \"Copyright (c) 2025 Yuji Hirose. All rights reserved.\", die Lizenzdatei von v0.20.0 \"Copyright (c) 2017 yhirose\"."
  echo "  - nlohmann/json 3.11.2 (examples/json.hpp, MIT, Copyright (c) 2013-2022 Niels Lohmann). Übernommene Abschnitte"
  echo "    nennen zusätzlich, ebenfalls unter MIT:"
  echo "      Copyright (c) 2016-2021 Evan Nemerson <evan@nemerson.com> (thirdparty/hedley)"
  echo "      Copyright (c) 2018 The Abseil Authors (detail/meta/cpp_future.hpp)"
  echo "      Copyright (c) 2008-2009 Björn Hoehrmann <bjoern@hoehrmann.de> (detail/output/serializer.hpp, UTF-8-Decoder)"
  echo "      Copyright (c) 2009 Florian Loitsch <https://florian.loitsch.com/> (detail/conversions/to_chars.hpp, Grisu2)"
  echo "  - stb_vorbis 1.22 (examples/stb_vorbis.c, Sean Barrett): wahlweise MIT oder Public Domain."
  echo "    Superbubble nutzt es unter der MIT-Lizenz (Alternative A, Copyright (c) 2017 Sean Barrett)."
  echo "  - miniaudio 0.11.24 (examples/miniaudio.h, David Reid): wahlweise Public Domain oder MIT No Attribution (MIT-0)."
  echo "    Superbubble nutzt es unter MIT-0 (Alternative 2, Copyright 2025 David Reid); der Text steht unten zur Information."
  echo "Contents/Resources/ggml-silero-v6.2.0.bin ist das Silero-VAD-Modell v6.2.0 (MIT, Copyright (c) 2020-present Silero Team,"
  echo "siehe ggml-silero-v6.2.0.LICENSE.txt und ggml-silero-v6.2.0.HERKUNFT.txt)."
  echo "Die Whisper-Sprachmodelle (ggml-Fassung) sind nicht enthalten; die App lädt das gewählte Modell erst auf Klick von"
  echo "https://huggingface.co/ggerganov/whisper.cpp (Commit 5359861c) und prüft es per SHA-256. Wählbar sind alle vier Modelle:"
  echo "  - Whisper Small (ggml-small.bin)"
  echo "  - Whisper Large v3 Turbo, kompakt Q5_0 (ggml-large-v3-turbo-q5_0.bin)"
  echo "  - Whisper Large v3 Turbo (ggml-large-v3-turbo.bin)"
  echo "  - Whisper Large v3 (ggml-large-v3.bin)"
  echo "Die Whisper-Modellgewichte stehen unter der MIT-Lizenz von OpenAI."
  for f in "${LICENSES[@]}"; do
    echo; echo "================================================================"; echo "$f"; echo "================================================================"
    cat "$LIC/$f-LICENSE.txt"
  done
} > "$OUT"

# Cohere: Lizenztexte direkt aus der geprüften Quelle.
if [[ -n "${3:-}" ]]; then
  src="$3"
  pin=ca0b6865da8b0e49237cb9d710c37000b814a95c
  [[ "$(git -C "$src" rev-parse HEAD)" == "$pin" && -z "$(git -C "$src" status --porcelain)" ]] || exit 3
  {
    echo
    echo "cohere-server: https://github.com/handy-computer/transcribe.cpp ($pin)"
    echo "MIT: transcribe.cpp, ggml, Silero VAD, miniz. cpp-httplib und nlohmann/json wie oben."
    for f in LICENSE ggml/LICENSE src/third_party/silero_vad/LICENSE src/third_party/miniz/LICENSE; do
      echo; echo "transcribe.cpp/$f"; cat "$src/$f"
    done
    echo
    echo "Cohere Transcribe 2 (Cohere Labs), Apache-2.0. Separater Download, nicht im App-Bundle."
    echo "https://huggingface.co/CohereLabs/cohere-transcribe-2.0"
    echo "GGUF-Konvertierung und Q8_0-Quantisierung von handy-computer:"
    echo "https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/tree/c5ee570b152bafdede71a08da15a10526d889209"
    cat "$src/scripts/lib/phonon-LICENSE-Apache-2.0.txt"
  } >> "$OUT"
fi
