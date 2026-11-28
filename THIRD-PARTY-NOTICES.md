# Third-party notices

Superbubble itself is MIT-licensed (see `LICENSE`). It ships with, or downloads at runtime, the following third-party components:

| Component | Where | License | License text |
|---|---|---|---|
| whisper.cpp v1.9.5 incl. ggml (`whisper-server`, built from source by `Packaging/build-engine.sh`, commit `d1be6fde11ac6e0407606b4e42fe72d34add8037`) | release bundle, `Contents/MacOS/whisper-server` | MIT | `Packaging/licenses/whisper.cpp-ggml-LICENSE.txt` |
| cpp-httplib 0.20.0 (part of whisper.cpp) | inside `whisper-server` | MIT | `Packaging/licenses/cpp-httplib-0.20.0-LICENSE.txt` |
| nlohmann/json 3.11.2 (part of whisper.cpp) | inside `whisper-server` | MIT | `Packaging/licenses/nlohmann-json-3.11.2-LICENSE.txt` |
| miniaudio 0.11.24, stb_vorbis 1.22 (part of whisper.cpp) | inside `whisper-server` | Public Domain or MIT-0 (dual) | see the whisper.cpp source tree |
| Silero VAD v6.2.0, ggml format | `Resources/ggml-silero-v6.2.0.bin` (885,098 bytes) | MIT, Copyright (c) 2020-present Silero Team | `Resources/ggml-silero-v6.2.0.LICENSE.txt`, provenance in `Resources/ggml-silero-v6.2.0.HERKUNFT.txt` |
| OpenAI Whisper model weights (ggml format: Small, Large v3 Turbo Q5_0, Large v3 Turbo, Large v3) | **not** included; downloaded on demand from `huggingface.co/ggerganov/whisper.cpp` (pinned commit `5359861c`), checked by SHA-256 | MIT | `Packaging/licenses/openai-whisper-model-LICENSE.txt` |

The release script (`Packaging/build-release.sh`) also writes these notices into the app bundle as `Contents/Resources/THIRD-PARTY-NOTICES.txt`.
