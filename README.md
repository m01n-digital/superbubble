# Superbubble

Superbubble is a dictation app for the Mac, made for working with AI. Press a key, talk, press again – your words are transcribed and pasted where your cursor is. While you speak, a bubble rises from the edge of your screen and talks along with you.

Product page: **https://superbubble.m01n.com/** · Direct download (signed and notarised DMG): **https://superbubble.m01n.com/download/Superbubble-0.3.1-arm64.dmg**

- **Talk instead of typing.** Long prompts, notes, messages – dictation goes straight into any app.
- **Shout → CAPITALS.** Raise your voice and only the shouted parts come out in CAPITAL LETTERS. Useful when you want an AI to really get the point.
- **The bubble.** An animated bubble with a face appears while you record, thinks while the text is being transcribed and disappears afterwards. Six colours (Mint, Cobalt, Sun Yellow, Lava, Slime Green, Raspberry), eight screen positions; you can poke it and drag it to another edge.
- **Speech recognition on your Mac.** Recording, speech recognition ([whisper.cpp](https://github.com/ggml-org/whisper.cpp) with the Whisper models), history and dictionary stay on your Mac, as does the screen image behind the bubble that the transparency effect uses (screen recording permission). The bundled engine is only reachable via 127.0.0.1.
- **Where your text goes.** The recognised text is pasted where your cursor is and, for that, placed on the macOS clipboard. Depending on your settings, macOS can share the clipboard with your other devices (Universal Clipboard). Whatever you paste into an AI service is sent to that service.
- **Network access.** Superbubble connects to the internet only for:
  - the Whisper model download from Hugging Face, when you click to download a model (setup or settings);
  - the update check at `superbubble.m01n.com`: automatically about once a day (*Check for updates automatically*, can be switched off in the settings) or when you click *Check for Updates*. The request sends the app version as User-Agent (`Superbubble/<version>`);
  - the update download from `superbubble.m01n.com`, when you click to download an update.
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
- Self-built copies still check the official update feed (`https://superbubble.m01n.com/updates/latest.json`). The client accepts an update only if the manifest carries a valid Ed25519 signature for the public key in this repository (only the public key is here), the archive matches the size and SHA-256 from the manifest, and the app inside passes Apple's code signature check (strict, including nested code and all architectures) against a fixed requirement: Apple certificate chain (`anchor apple generic`), bundle ID `com.m01n.superbubble`, team ID `UA3AACQWP2` in the leaf certificate. In addition the signature must use the Hardened Runtime and carry that team ID. The client does not check the certificate type (Developer ID Application) separately; `Packaging/publish-update.sh` checks it before publishing.
- `Packaging/build-release.sh` builds a Developer ID-signed, notarised DMG. It needs your own Apple developer account (`PKG_SIGN_ID`, `PKG_NOTARY_PROFILE`). `Packaging/publish-update.sh` signs and uploads update packages. If you publish your own builds, use your own key pair (`Packaging/update-sign.swift`), host and team ID in `Sources/AppUpdater.swift`, and a bundle ID of your own.
- `tools/` holds the test and check tools used during development (`bash tools/<name>/run.sh`). They write only to folders under `/tmp`. Code comments and most tool output are in German. `notchcheck`, `randschattencheck` and `positionscheck` compare bit for bit against the published state 0.3.1 (commit `5f87529`) by default; pass another commit as the second argument. Not part of the public checks, because they need unpublished development states (they stop with exit code 3): the comparison run of `optikcheck` (`bash tools/optikcheck/run.sh belege` works without it), `bash tools/fixcheck/run.sh belly` and the before/after sheets `tools/notchcheck/beleg.sh` and `tools/randschattencheck/beleg.sh`.

## Third-party components

whisper.cpp/ggml, cpp-httplib, nlohmann/json, the Silero VAD model and the OpenAI Whisper model weights are under the MIT licence. Two more components are compiled into the engine from the whisper.cpp source: stb_vorbis 1.22 (MIT or public domain; Superbubble uses it under the MIT licence) and miniaudio 0.11.24 (public domain or MIT-0; Superbubble uses it under MIT-0). Details, additional copyright notices and full licence texts: [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md), `Packaging/licenses/` and `Resources/ggml-silero-v6.2.0.LICENSE.txt`. Every app bundle with an embedded engine, self-built or release, contains them as `Contents/Resources/THIRD-PARTY-NOTICES.txt`. The Whisper models are not part of this repository; the app downloads them on request.

## Licence

MIT – see [`LICENSE`](LICENSE). Copyright (c) 2026 m01n.

---

## Deutsch

Superbubble ist eine Diktier-App für den Mac, gemacht für die Arbeit mit KI: Taste drücken, sprechen, nochmal drücken – der Text landet dort, wo der Cursor steht. Beim Sprechen taucht am Bildschirmrand eine Bubble auf und plappert mit. Wer schreit, bekommt die geschrienen Stellen in GROSSBUCHSTABEN.

Datenschutz: Aufnahme, Spracherkennung (whisper.cpp), History und Wörterbuch bleiben auf dem Mac, ebenso das Bildschirmbild hinter der Bubble, das der Transparenz-Effekt nutzt (Bildschirmaufnahme-Recht); die mitgelieferte Engine ist nur über 127.0.0.1 erreichbar. Der erkannte Text wird dort eingefügt, wo der Cursor steht, und liegt dafür in der macOS-Zwischenablage. Je nach Einstellung kann macOS die Zwischenablage mit deinen anderen Geräten teilen (geräteübergreifende Zwischenablage). Was du in eine KI einfügst, geht an diese KI.

Netzwerkzugriffe gibt es nur für:
- den Download eines Whisper-Modells von Hugging Face, wenn du ihn anklickst (Einrichtung oder Einstellungen);
- die Update-Prüfung bei `superbubble.m01n.com`: automatisch etwa einmal am Tag (*Automatisch nach Updates suchen*, in den Einstellungen abschaltbar) oder auf Klick auf *Nach Updates suchen*. Dabei geht die App-Version als User-Agent mit (`Superbubble/<Version>`);
- den Download eines Updates von `superbubble.m01n.com`, wenn du ihn anklickst.

Voraussetzungen: macOS 14 oder neuer, Apple Silicon. Produktseite: **https://superbubble.m01n.com/** · Direkter Download (signierte, notarisierte DMG): **https://superbubble.m01n.com/download/Superbubble-0.3.1-arm64.dmg**

Aus dem Quelltext bauen: `bash build.sh` (App ohne Sprach-Engine). Mit Engine: erst `bash Packaging/build-engine.sh` (braucht `git`, `uv` und Netz), dann `SUPERBUBBLE_ENGINE=/tmp/superbubble-work/superbubble-package/engine/whisper-server bash build.sh`; das Bundle enthält dann auch die Drittanbieter-Hinweise (`Contents/Resources/THIRD-PARTY-NOTICES.txt`). Details oben im englischen Teil.

Lizenz: MIT, Copyright (c) 2026 m01n. Drittkomponenten: siehe [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md) (stb_vorbis wird unter MIT genutzt, miniaudio unter MIT-0).
