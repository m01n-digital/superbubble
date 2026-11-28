# Superbubble

Superbubble is a dictation app for the Mac, made for working with AI. Press a key, talk, press again – your words are transcribed and pasted where your cursor is. While you speak, a bubble rises from the edge of your screen and talks along with you.

Download the signed and notarized app: **https://superbubble.m01n.com/**

- **Talk instead of typing.** Long prompts, notes, messages – dictation goes straight into any app.
- **Shout → CAPITALS.** Raise your voice and only the shouted parts come out in CAPITAL LETTERS. Useful when you want an AI to really get the point.
- **The bubble.** An animated bubble with a face appears while you record, thinks while the text is being transcribed and disappears afterwards. Six colours (Mint, Cobalt, Sun Yellow, Lava, Slime Green, Raspberry), eight screen positions; you can poke it and drag it to another edge.
- **Everything stays local.** Speech recognition runs on your Mac with [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and the Whisper models. Audio and text never leave your computer. The only network requests are the one-time model download you start yourself and the update check.
- Dictation in 11 languages plus automatic detection; user interface in German and English.
- Native Swift + Metal, no web view.

## Requirements

- macOS 14 Sonoma or later
- Apple Silicon (M1 or later); there is no Intel build
- Microphone and Accessibility permission (to paste the text); the app asks on first launch

## Build from source

You need the Xcode command line tools (`swiftc`, `codesign`). No Xcode project, no package manager.

```bash
bash build.sh
```

This compiles the app, checks the shaders and localisations and signs it ad hoc. The result is `/tmp/superbubble-work/superbubble-build/Superbubble.app` (change with `LAB_OUT_DIR=/some/folder`). The script does not start, install or quit anything.

This build has **no speech engine** yet: it starts and shows the bubble, but cannot dictate. To build the engine (`whisper-server` from whisper.cpp v1.9.5, static, Metal) you additionally need `git`, network access and [`uv`](https://github.com/astral-sh/uv) (it puts cmake/ninja into a local venv; nothing is installed globally):

```bash
bash Packaging/build-engine.sh          # result: /tmp/superbubble-work/superbubble-package/engine/whisper-server
SUPERBUBBLE_ENGINE=/tmp/superbubble-work/superbubble-package/engine/whisper-server bash build.sh
open /tmp/superbubble-work/superbubble-build/Superbubble.app
```

On first use, the app downloads the Whisper model you pick in its settings (from Hugging Face, pinned revision, SHA-256 checked) to `~/Library/Application Support/Superbubble/models/`.

Notes:

- A self-built, ad hoc signed copy is meant for your own Mac. macOS asks for the microphone, Accessibility and screen recording permissions again for every new build.
- Self-built copies still check the official update feed (`https://superbubble.m01n.com/updates/latest.json`). An update is only installed if its manifest carries a valid Ed25519 signature and the downloaded app is signed with m01n's Developer ID. Only the public key is in this repository.
- `Packaging/build-release.sh` builds a Developer ID-signed, notarised DMG. It needs your own Apple developer account (`PKG_SIGN_ID`, `PKG_NOTARY_PROFILE`). `Packaging/publish-update.sh` signs and uploads update packages. If you publish your own builds, use your own key pair (`Packaging/update-sign.swift`), host and team ID in `Sources/AppUpdater.swift`, and a bundle ID of your own.
- `tools/` holds the test and check tools used during development (`tools/<name>/run.sh`). They write only to folders under `/tmp`. Code comments and most tool output are in German.

## Third-party components

whisper.cpp/ggml, cpp-httplib, nlohmann/json, the Silero VAD model and the OpenAI Whisper model weights are all under the MIT licence (miniaudio and stb_vorbis inside whisper.cpp: public domain / MIT-0). Details and full licence texts: [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md), `Packaging/licenses/` and `Resources/ggml-silero-v6.2.0.LICENSE.txt`. The Whisper models are not part of this repository; the app downloads them on request.

## Licence

MIT – see [`LICENSE`](LICENSE). Copyright (c) 2026 m01n.

---

## Deutsch

Superbubble ist eine Diktier-App für den Mac, gemacht für die Arbeit mit KI: Taste drücken, sprechen, nochmal drücken – der Text landet dort, wo der Cursor steht. Beim Sprechen taucht am Bildschirmrand eine Bubble auf und plappert mit. Wer schreit, bekommt die geschrienen Stellen in GROSSBUCHSTABEN. Alles läuft lokal auf dem Mac (whisper.cpp); Aufnahme und Text verlassen den Rechner nicht.

Voraussetzungen: macOS 14 oder neuer, Apple Silicon. Fertige, signierte App: **https://superbubble.m01n.com/**

Aus dem Quelltext bauen: `bash build.sh` (App ohne Sprach-Engine). Mit Engine: erst `bash Packaging/build-engine.sh` (braucht `git`, `uv` und Netz), dann `SUPERBUBBLE_ENGINE=/tmp/superbubble-work/superbubble-package/engine/whisper-server bash build.sh`. Details oben im englischen Teil.

Lizenz: MIT, Copyright (c) 2026 m01n. Drittkomponenten: siehe [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md).
