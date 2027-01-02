# Third-party notices

Superbubble itself is MIT-licensed (see `LICENSE`). It ships with, or downloads at runtime, the following third-party components:

| Component | Where | License | License text |
|---|---|---|---|
| whisper.cpp v1.9.5 incl. ggml (`whisper-server`, built from source by `Packaging/build-engine.sh`, commit `d1be6fde11ac6e0407606b4e42fe72d34add8037`, with the small local patch `Packaging/patches/whisper-server-window-context.patch` applied to `examples/server/server.cpp`) | app bundle with engine (release or self-built), `Contents/MacOS/whisper-server` | MIT | `Packaging/licenses/whisper.cpp-ggml-LICENSE.txt` |
| [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp/tree/ca0b6865da8b0e49237cb9d710c37000b814a95c) with ggml, Silero VAD and miniz | `cohere-server` | MIT | `LICENSE`, `ggml/LICENSE`, `src/third_party/silero_vad/LICENSE` and `src/third_party/miniz/LICENSE` from the pinned source |
| [Cohere Transcribe 2](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) ([GGUF Q8_0 conversion by handy-computer](https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/tree/c5ee570b152bafdede71a08da15a10526d889209)) | Separate download on request, SHA-256 verified | Apache-2.0 | Apache License 2.0 in the bundled notices |
| cpp-httplib 0.20.0 (`examples/server/httplib.h` in whisper.cpp) | inside both servers | MIT. The licence file says Copyright (c) 2017 yhirose; the compiled header says Copyright (c) 2025 Yuji Hirose | `Packaging/licenses/cpp-httplib-0.20.0-LICENSE.txt` |
| nlohmann/json 3.11.2 (`examples/json.hpp` in whisper.cpp) | inside both servers | MIT, Copyright (c) 2013-2022 Niels Lohmann. Adopted sections also name, under MIT: Evan Nemerson 2016-2021 (Hedley), The Abseil Authors 2018 (`cpp_future.hpp`), Björn Hoehrmann 2008-2009 (UTF-8 decoder), Florian Loitsch 2009 (Grisu2) | `Packaging/licenses/nlohmann-json-3.11.2-LICENSE.txt` |
| stb_vorbis 1.22 (`examples/stb_vorbis.c` in whisper.cpp) | inside `whisper-server` | Dual-licensed, MIT or public domain. **Superbubble uses the MIT licence** (Copyright (c) 2017 Sean Barrett), notice included | `Packaging/licenses/stb_vorbis-1.22-LICENSE.txt` |
| miniaudio 0.11.24 (`examples/miniaudio.h` in whisper.cpp) | inside `whisper-server` | Dual-licensed, public domain or MIT No Attribution (MIT-0). **Superbubble uses MIT-0** (Copyright 2025 David Reid); text included for reference | `Packaging/licenses/miniaudio-0.11.24-LICENSE.txt` |
| Silero VAD v6.2.0, ggml format | `Resources/ggml-silero-v6.2.0.bin` (885,098 bytes) | MIT, Copyright (c) 2020-present Silero Team | `Resources/ggml-silero-v6.2.0.LICENSE.txt`, provenance in `Resources/ggml-silero-v6.2.0.HERKUNFT.txt` |
| OpenAI Whisper model weights (ggml format: Small, Large v3 Turbo Q5_0, Large v3 Turbo, Large v3) | **not** included; downloaded on demand from `huggingface.co/ggerganov/whisper.cpp` (pinned commit `5359861c`), checked by SHA-256 | MIT | `Packaging/licenses/openai-whisper-model-LICENSE.txt` |

The local patch only adds a `window_context` request option to the `whisper-server` example so that long recordings do not carry decoded text from one 30-second window into the next; it does not change any licence terms (whisper.cpp stays MIT).

The licence texts for stb_vorbis and miniaudio are verbatim copies of the licence sections in those files at the pinned whisper.cpp commit.

Whenever the speech engine is embedded, both in a self-built copy (`SUPERBUBBLE_ENGINE=… bash build.sh`) and in the release build (`Packaging/build-release.sh`), `Packaging/write-notices.sh` writes these notices together with all licence texts into the app bundle as `Contents/Resources/THIRD-PARTY-NOTICES.txt`. The Silero licence and provenance files are always in `Contents/Resources/`.
