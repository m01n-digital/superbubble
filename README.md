# Superbubble

**Free native macOS dictation app made for working with AI: press a key, speak your prompt, and an animated bubble listens at the edge of your screen. Shout to get CAPITALS, or park files in its belly tray.**

**[Website & download: superbubble.m01n.com](https://superbubble.m01n.com/)** · **[Releases (signed DMG)](https://github.com/m01n-digital/superbubble/releases/latest)**

Built in Swift and Metal with no WebView, **Superbubble** (by [m01n](https://m01n.com/) / m01n digital) runs speech recognition on your Mac with Whisper or Cohere Transcribe 2 and pastes straight where your cursor is. Raise your voice mid-sentence and only the shouted words arrive in CAPITAL LETTERS. Drag files or screenshots straight into the bubble's belly to keep them visible on screen, then pull them out into any app with tangible resistance and a pop.

`macOS 14+` · `Apple Silicon` · `Swift + Metal` · `No WebView` · `whisper.cpp` · `transcribe.cpp` · `MIT` · `EN / DE`

[At a glance](#at-a-glance) · [Features](#features) · [Requirements](#requirements) · [Privacy & network](#privacy--network) · [Build from source](#build-from-source) · [Third-party](#third-party-components) · [Deutsch](#deutsch)

<table>
  <tr>
    <td align="center" valign="bottom">
      <img src="docs/media/shout-bubble.png" width="168" alt="Superbubble glowing red with steam puffs and an angry vein while shouting"><br>
      <sub><b>Shout → CAPITALS</b><br>Glows red when you raise your voice</sub>
    </td>
    <td align="center" valign="bottom">
      <img src="docs/media/refraction-bubble.png" width="323" alt="Lava bubble with transparency and refraction hovering over Swift code"><br>
      <sub><b>Transparency with refraction</b><br>Live backdrop refraction over your editor</sub>
    </td>
    <td align="center" valign="bottom">
      <img src="docs/media/belly-tray.png" width="181" alt="Mint bubble holding five files in its belly tray while pulling one out"><br>
      <sub><b>Belly tray</b><br>Park up to 8 files and pull them out with a pop</sub>
    </td>
  </tr>
</table>

## At a glance

| Capability | What you get |
|---|---|
| **Shout → CAPITALS** | Raise your voice mid-dictation and only the shouted words arrive in CAPITAL LETTERS while the bubble glows red. |
| **Belly tray** | Built-in visual clipboard inside the bubble's belly: drag in up to 8 files, folders, or screenshots and pull them out into any app with elastic resistance and a pop. |
| **8 bubble styles** | *Classic* sits at the screen edge. Five 3D styles (*Neon Gel*, *Refraction*, *Velvet Star*, *Berry Cluster*, *Velvet Flower*) and two 2D styles (*Afterglow*, *Echo*) float freely. The two 2D styles have their own colours. |
| **Transparency with refraction** | Optional live refraction of whatever sits behind the bubble (Apple Silicon, 16 GB RAM+), with 8 edge positions including the MacBook notch and 3 sizes in Classic. |
| **Local speech recognition** | Recording and transcription run on your Mac with Whisper or Cohere Transcribe 2 on `127.0.0.1`. Both support automatic language detection and repetition protection. |
| **Dictionary & snippets** | Custom Whisper vocabulary hints, case-insensitive fixed replacements, and multi-line text snippets (`⌥↩`). |
| **Everyday dictation** | Tap or hold to dictate (`⌘ Right` by default), Escape cancels cleanly, microphone picker, filler-word cleanup, optional media muting, searchable history (up to 200 entries), and autostart. |
| **Native macOS feel** | Written in Swift and Metal with no WebView, optional click-through mode, fast duck-and-pop across macOS Spaces, and instant EN / DE interface switching. |
| **One-click signed updates** | Built-in updater verifies an Ed25519 manifest signature, SHA-256 checksum, Apple code signature, and Hardened Runtime before replacing the app. |

## Features

### Shout → CAPITALS

When you are dictating a prompt and want an AI to really get a constraint, raise your voice on those words. Superbubble detects sustained loud speech with the same engine that makes the bubble swell, glow red, and puff steam:

> **You say:** "Summarise the report in three sentences and *(shouted)* don't invent any numbers!"  
> **Superbubble pastes:** `Summarise the report in three sentences and DON'T INVENT ANY NUMBERS!`

Only words that fall mostly inside the shouted passage turn into capitals (German `ß` becomes `SS`). Everything spoken calmly before and after stays normal, and whenever the detection is uncertain the app inserts your regular text so no word is ever lost. Enabled by default and toggleable in Settings under **General → Dictation behavior**.

### Belly tray

Superbubble includes a visual file clipboard directly inside the bubble's belly:

- **Drop up to 8 items:** Drag files, folders, or screenshots straight to the edge of your screen (the bubble comes out to meet you) or onto the menu bar icon.
- **Visible while holding:** As long as the belly holds items, the bubble stays quietly at the screen edge with its standby face so you can see what is parked inside.
- **Pull out with a pop:** Grab any item from the belly and pull it out into an AI chat, browser, editor, or Finder. The bubble stretches with elastic resistance, gives two-stage trackpad haptics, and releases with a crisp pop sound.
- **Non-destructive:** The belly stores references to your original files (temporary pasted images are cleaned up automatically). Right-click the bubble to list all items, reveal one in Finder, or clear the belly. Restarting for an update clears the belly while leaving all original files untouched.

### The bubble & transparency with refraction

In normal use outside of dictation and an active belly tray (with screen-edge preview off), Superbubble stays hidden and idle. While active, the Metal-rendered bubble reacts to every syllable (babbling, whispering, shouting, thinking, *Aha!*, *Huh?*) and can be poked or stretched with the mouse:

- **8 styles:** **Classic** sits at the screen edge and supports the belly tray and bezel shadows. Drag any of the other seven styles anywhere on screen.
  - **3D:** **Neon Gel**, **Refraction**, **Velvet Star**, **Berry Cluster** and **Velvet Flower** (with a 3D face) respond to loudness and timbre with smooth metaball growth. Metal raymarching renders the shapes in colour harmonies derived from your chosen colour using OKLCh. **Refraction** falls back to an opaque crystal look without Screen Recording permission or below 16 GB RAM.
  - **2D:** In **Afterglow**, each syllable sends a wave of light through a red and blue gradient. In **Echo**, rings light up as you speak. Both use their own colours. Your saved colour returns when you switch back to Classic or a 3D style.
- **Colours, positions and sizes:** For Classic and the five 3D styles, choose Mint, Cobalt, Sun Yellow, Lava, Slime Green, Raspberry or a custom colour with the macOS colour picker. Classic has eight positions at the corners and edge centres, with Top Centre just under the MacBook notch. Hold `⌥ Option` and drag it to another edge or display. Sizes are Small, Medium and Large.
- **Transparency with refraction:** On Apple Silicon Macs with at least 16 GB unified memory (60 Hz recommended on Pro/Max/Ultra or 14+ GPU cores; 30 Hz on 16 GB base chips), the bubble can refract the real screen content behind it in real time, complete with configurable density, light direction, and 3D bezel and notch shadows.
- **Stays out of your way:** Optional click-through mode (with `⌥ Option` still letting you grab the bubble), optional hover peek to fade slightly under the pointer, and fast duck-and-pop when switching macOS Spaces or working beside full-screen apps.

<table>
  <tr>
    <td align="center">
      <img src="docs/media/settings-bubble.png" width="540" alt="Superbubble native macOS settings window showing Figure and Appearance with eight screen positions for Classic including the MacBook notch, three sizes and expression previews"><br>
      <sub>Classic in macOS Settings with 8 screen positions (including the MacBook notch), 3 sizes and live expression previews</sub>
    </td>
  </tr>
</table>

### Everyday dictation & comfort

- **Flexible trigger & modes:** Defaults to Right `⌘` in *Hold or tap (automatic)* mode (tap to start/stop, or hold for push-to-talk). Also supports Right `⌥`, Right `⌃`, `Fn`/Globe, or a custom shortcut, plus dedicated *Hold only (push to talk)* and *Tap only (start / stop)* modes. Pressing `Esc` cancels an active dictation without leaking the key to the app behind it.
- **11 dictation languages + auto:** German, English, French, Spanish, Italian, Dutch, Polish, Portuguese, Turkish, Ukrainian, and Japanese, plus automatic detection. Turkish and Ukrainian require Whisper. For dictations under two seconds in automatic mode, Whisper uses the system language. Cohere detects the language itself. The app interface switches immediately between English and German without restarting.
- **4 local Whisper models:** Small, Large v3 Turbo (compact Q5), Large v3 Turbo, and Large v3, with a RAM-based recommendation during the 3-step first-run setup. Updating keeps your selected model.
- **Optional Cohere Transcribe 2:** Choose it in setup, Settings or the menu bar. The 2.35 GB Q8_0 model runs locally in verbatim mode and tends to retain filler words and repetitions. It ignores Whisper vocabulary hints. Fixed replacements still apply. We have tested it only on a Mac with 64 GB of RAM.
- **Dictionary & multi-line snippets:** Add domain terms and names as Whisper hints, define whole-word case-insensitive replacements, and insert line breaks with `⌥↩` for reusable multi-line prompt blocks or signatures.
- **Audio & cleanup:** Pick a dedicated microphone (with automatic fallback to the system default), optionally mute playing media during dictation, strip filler words (*uh*, *um*, German *äh*, *ähm*, plus stuttered duplicate words), and play built-in sounds (toggleable).
- **History, paste safety & updates:** Stores up to 200 dictations locally with instant search, one-click copy/repaste of the last dictation, and *Transcribe Again* if recognition fails. Target-window protection avoids pasting into the wrong app if you switched windows (keeping the text on the clipboard instead), optional clipboard restore brings back your previous clipboard after ~0.25 s, autostart is opt-in, and the built-in updater installs verified releases in one click.
- **Long-dictation stability:** Multi-minute dictations disable carried context between 30-second Whisper windows while keeping your dictionary active. Whisper can retry a suspected loop once without context. Cohere already runs without a vocabulary prompt. If loop protection blocks a result, the recording stays in History.
- **Microphone warning & speech rescue:** If no usable microphone is available (for example a closed MacBook lid with an external display, a missing device, or a muted input), the bubble turns grey with a flat red cross, shows a short reason label next to it, and plays a low error tone instead of pretending to record. The check runs before the start and keeps watching for a dead signal during recording. Normal shortcuts such as `⌘C` do not trigger a false alarm. If the microphone drops out in the middle of a dictation, the speech already recorded is rescued and transcribed, and dictation continues after short digital silences.

## Requirements

- macOS 14 Sonoma or later
- Apple Silicon (M1 or later); there is no Intel build
- Microphone and Accessibility permission (to paste the text); the app asks on first launch
- Screen Recording permission is optional and only requested if you enable transparency with refraction (requires Apple Silicon with at least 16 GB unified memory)

## Privacy & network

- **Speech recognition on your Mac.** Recording, speech recognition ([whisper.cpp](https://github.com/ggml-org/whisper.cpp) for Whisper or [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) for Cohere), history, and dictionary stay on your Mac, as does the screen image behind the bubble used by transparency with refraction (Screen Recording permission; nothing is saved or sent). The selected engine is only reachable via `127.0.0.1`.
- **Where your text goes.** The recognised text is pasted where your cursor is and, for that, placed on the macOS clipboard. Depending on your settings, macOS can share the clipboard with your other devices (Universal Clipboard). Whatever you paste into an AI service is sent to that service.
- **Network access.** Superbubble connects to the internet only for:
  - the model you request in setup, Settings or the menu bar. Whisper comes from [ggerganov/whisper.cpp](https://huggingface.co/ggerganov/whisper.cpp) and Cohere from [handy-computer/cohere-transcribe-2.0-gguf](https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf). Both use pinned revisions and SHA-256 verification.
  - the update check at `superbubble.m01n.com`: automatically about once a day (*Check for updates automatically*, can be switched off in the settings) or when you click *Check for Updates*. The request sends the app version as User-Agent (`Superbubble/<version>`);
  - the update download from `superbubble.m01n.com`, when you click to download an update.

## Build from source

You need the Xcode command line tools (`swiftc`, `codesign`). No Xcode project, no package manager.

```bash
bash build.sh
```

This compiles the app, checks the shaders and localisations, and signs it ad hoc. The result is `/tmp/superbubble-work/superbubble-build/Superbubble.app` (change with `LAB_OUT_DIR=/some/folder`). The script does not start, install, or quit anything.

For dictation, build both local engines. You need Git, internet access and [uv](https://github.com/astral-sh/uv) for CMake and Ninja in a local virtual environment. From the repository root, use a fresh working directory without spaces and run the following commands in order. The Cohere build uses the Whisper headers downloaded in the first step.

```bash
export PKG_WORK_DIR="$(mktemp -d /tmp/superbubble.XXXXXXXX)"
bash Packaging/build-engine.sh
bash Packaging/build-cohere.sh
SUPERBUBBLE_ENGINE="$PKG_WORK_DIR/engine/whisper-server" bash build.sh
```

The app now includes both Metal engines and their notices. The scripts pin whisper.cpp v1.9.5 (with the local `window_context` patch for long dictations) and transcribe.cpp at `ca0b6865da8b0e49237cb9d710c37000b814a95c`. Keep the working directory through the final build so the licence texts are available. Launch the resulting app and choose a model to download to `~/Library/Application Support/Superbubble/models/`.

### Build & release notes

- **Self-built permissions:** A self-built, ad hoc signed copy is meant for your own Mac. macOS asks for the Microphone, Accessibility, and Screen Recording permissions again for every new build.
- **Update signature verification:** Self-built copies still check the official update feed (`https://superbubble.m01n.com/updates/latest.json`). The client accepts an update only if the manifest carries a valid Ed25519 signature for the public key in this repository (only the public key is here), the archive matches the size and SHA-256 from the manifest, and the app inside passes Apple's code signature check (strict, including nested code and all architectures) against a fixed requirement: Apple certificate chain (`anchor apple generic`), bundle ID `com.m01n.superbubble`, team ID `UA3AACQWP2` in the leaf certificate. In addition the signature must use the Hardened Runtime and carry that team ID. The client does not check the certificate type (Developer ID Application) separately; `Packaging/publish-update.sh` checks it before publishing.
- **Signed releases & custom forks:** `Packaging/build-release.sh` builds a Developer ID-signed, notarised DMG. It needs your own Apple developer account (`PKG_SIGN_ID`, `PKG_NOTARY_PROFILE`). `Packaging/publish-update.sh` signs and uploads update packages. If you publish your own builds, use your own key pair (`Packaging/update-sign.swift`), host and team ID in `Sources/AppUpdater.swift`, and a bundle ID of your own.
- **Development checks (`tools/`):** `tools/` holds the test and check tools used during development (`bash tools/<name>/run.sh`). They write only to folders under `/tmp`. Code comments and most tool output are in German. `notchcheck`, `randschattencheck`, and `positionscheck` compare bit for bit against the published 0.3.1 baseline (commit `5f87529`) by default (pass another commit as the second argument; release 0.3.2 adds Space-switching duck-and-pop on top). Checks that need unpublished development states stop with exit code 3: the comparison run of `optikcheck` (`bash tools/optikcheck/run.sh belege` works without it), `bash tools/fixcheck/run.sh belly`, and the before/after sheets `tools/notchcheck/beleg.sh` and `tools/randschattencheck/beleg.sh`. `bash tools/fixcheck/run.sh schleife` checks the repetition-loop detection used by the long-dictation loop guard. `bash tools/fixcheck/run.sh mikro` checks microphone detection, dead-signal monitoring, and speech rescue without a real microphone, and `Superbubble --mikrotest` renders the warning bubble in all eight styles.

## Third-party components

The Cohere engine includes transcribe.cpp, ggml, Silero VAD and miniz under the MIT licence. The separately downloaded Cohere Transcribe 2 weights use Apache 2.0.

`whisper.cpp/ggml`, `cpp-httplib`, `nlohmann/json`, the Silero VAD model, and the OpenAI Whisper model weights are under the MIT licence. Two more components are compiled into the engine from the `whisper.cpp` source: `stb_vorbis 1.22` (MIT or public domain; Superbubble uses it under the MIT licence) and `miniaudio 0.11.24` (public domain or MIT-0; Superbubble uses it under MIT-0). Details, additional copyright notices, and full licence texts are in [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md), [`Packaging/licenses/`](Packaging/licenses/), and [`Resources/ggml-silero-v6.2.0.LICENSE.txt`](Resources/ggml-silero-v6.2.0.LICENSE.txt). Every app bundle with an embedded engine, self-built or release, contains them as `Contents/Resources/THIRD-PARTY-NOTICES.txt`. The Whisper models are not part of this repository; the app downloads them on request.

## Licence

MIT, see [`LICENSE`](LICENSE). Copyright (c) 2026 [m01n](https://m01n.com/) (m01n digital).

---

## Deutsch

**Superbubble** ist eine kostenlose native macOS-Diktier-App von [m01n](https://m01n.com/) (m01n digital), gemacht für die Arbeit mit KI (Swift + Metal, ohne WebView). Taste drücken, Prompt sprechen, loslassen oder nochmal drücken: Der Text landet direkt an deinem Cursor, während am Bildschirmrand eine animierte Bubble mitplappert.

**[Produktseite & Download: superbubble.m01n.com](https://superbubble.m01n.com/)** · **[Releases (signierte DMG)](https://github.com/m01n-digital/superbubble/releases/latest)**

### Das Wichtigste auf einen Blick

- **Schreien → GROSSBUCHSTABEN:** Wirst du beim Diktieren laut, glüht die Bubble rot auf und genau die geschrienen Abschnitte landen in GROSSBUCHSTABEN. Der Rest bleibt normal; im Zweifel kommt der reguläre Text ohne Textverlust.
- **Bauch-Ablage:** Eingebaute visuelle Zwischenablage direkt im Bubble-Bauch. Ziehe bis zu 8 Dateien, Ordner oder Screenshots in die Bubble (oder aufs Menüleisten-Symbol), behalte sie im Blick und ziehe sie mit spürbarem Widerstand, Trackpad-Haptik und einem Plopp in jede andere App oder den Finder heraus. Die Originaldateien bleiben unberührt.
- **Transparenz mit Lichtbrechung:** Auf Apple-Silicon-Macs ab 16 GB Arbeitsspeicher scheint der echte Bildschirminhalt hinter der Bubble gebrochen und eingefärbt durch. Für Klassisch und die fünf 3D-Stile wählst du Mint, Kobalt, Sonnengelb, Lava, SlimeGrün, Himbeere oder eine eigene Farbe über den macOS-Farbwähler. Klassisch bietet acht Randpositionen inklusive MacBook-Notch. Dazu kommen drei Größen, ein optionaler Durchklick-Modus und schnelles Ab- und Wiederauftauchen beim Wechsel zwischen macOS-Schreibtischen.
- **8 Bubble-Stile:** **Klassisch** sitzt am Bildschirmrand und bietet Bauch-Ablage und Rahmenschatten. Die fünf frei schwebenden 3D-Stile **Neon-Gel**, **Lichtbrechung**, **Samt-Stern**, **Beeren-Cluster** und **Samt-Blume** mit 3D-Gesicht reagieren auf Lautstärke und Klangfarbe. **Lichtbrechung** zeigt ohne Bildschirmaufnahme-Freigabe oder unter 16 GB RAM einen deckenden Kristall. Auch die beiden 2D-Stile schweben frei. Bei **Nachlicht** bewegt sich mit jeder Silbe eine Lichtwelle durch einen rot-blauen Verlauf. Bei **Nachhall** leuchten Ringe auf. Beide haben eigene Farben. Deine Farbwahl bleibt für die anderen sechs Stile gespeichert.
- **Mikrofon-Warnung:** Ist kein nutzbares Mikrofon da (zum Beispiel zugeklapptes MacBook am externen Bildschirm, fehlendes Gerät oder stummer Eingang), wird die Bubble grau und zeigt ein flaches rotes Kreuz, ein kurzes Grund-Label und einen tiefen Fehlerton, statt eine Aufnahme nur vorzutäuschen. Die Prüfung läuft vor dem Start und achtet während der Aufnahme auf ein totes Signal; normale Kürzel wie `⌘C` lösen keinen Fehlalarm aus. Fällt das Mikrofon mitten im Diktat aus, wird die bereits gesprochene Sprache gerettet und transkribiert, und nach kurzen digitalen Stillepausen läuft das Diktat weiter.
- **Sprachmodelle:** Die Einrichtung empfiehlt je nach Arbeitsspeicher eines von vier Whisper-Modellen. Beim Update bleibt deine Wahl erhalten. In der Einrichtung, im Menü oder in den Einstellungen kannst du auch Cohere Transcribe 2 wählen. Es schreibt Füllwörter und Wiederholungen häufiger mit. Cohere nutzt die Wortliste nicht. Feste Ersetzungen gelten weiterhin. Das Modell braucht einmalig 2,35 GB Download. Wir haben es bisher nur auf einem Mac mit 64 GB RAM getestet.
- **Alltags-Komfort:** 11 Diktiersprachen plus Automatik (Türkisch und Ukrainisch nur mit Whisper, Spracherkennung bei Kurzdiktaten unter zwei Sekunden mit Whisper in der Systemsprache), sofort umschaltbare Oberfläche auf Deutsch und Englisch, lokales Wörterbuch und mehrzeilige Textbausteine (`⌥↩`), Füllwörter-Filter, Schleifenschutz für mehrminütige Diktate (bei Whisper mit automatischem Zweitlauf ohne Kontext), Mikrofonwahl, optionales Stummschalten laufender Medien beim Diktieren, durchsuchbare History (bis zu 200 Einträge), Autostart und ein Ed25519-signierter Ein-Klick-Updater.

### Datenschutz & Netzwerk

- **Auf deinem Mac:** Aufnahme, Spracherkennung (`whisper.cpp` oder `transcribe.cpp` lokal auf `127.0.0.1`), History, Wörterbuch und der Bildschirmausschnitt hinter der Bubble für Transparenz mit Lichtbrechung (Bildschirmaufnahme-Freigabe, nichts wird gespeichert oder gesendet) bleiben auf dem Mac.
- **Wohin dein Text geht:** Der erkannte Text wird an deinem Cursor eingefügt und liegt dafür in der macOS-Zwischenablage. Je nach macOS-Einstellung kann die Zwischenablage mit deinen anderen Geräten geteilt werden (geräteübergreifende Zwischenablage / Universal Clipboard). Was du in eine KI einfügst, geht an diese KI.
- **Netzwerkzugriffe gibt es nur für:**
  - den Download des gewählten Whisper- oder Cohere-Modells von Hugging Face auf Klick in der Einrichtung, in den Einstellungen oder im Menü. Die App prüft Größe und SHA-256.
  - die Update-Prüfung bei `superbubble.m01n.com`: automatisch etwa einmal am Tag (*Automatisch nach Updates suchen*, in den Einstellungen abschaltbar) oder auf Klick auf *Nach Updates suchen*. Dabei wird die App-Version als User-Agent gesendet (`Superbubble/<Version>`);
  - den Download eines Updates von `superbubble.m01n.com`, wenn du ihn anklickst.

### Voraussetzungen & Bauen aus dem Quelltext

- **Voraussetzungen:** macOS 14 Sonoma oder neuer, Apple Silicon (kein Intel-Build), Freigaben für Mikrofon und Bedienungshilfen (Bildschirmaufnahme nur optional für Transparenz mit Lichtbrechung ab 16 GB RAM).
- **Selbst bauen:** Mit den Xcode Command Line Tools baut `bash build.sh` die Oberfläche. Zum Diktieren brauchst du zusätzlich Git, uv und Internetzugang. Folge der [Bauanleitung für beide Engines](#build-from-source) oben. Der erste Schritt lädt auch die Header für den zweiten. Lass den Arbeitsordner bis zum Schluss stehen, damit das Skript die Lizenztexte ins App-Paket übernehmen kann.

### Lizenz & Drittkomponenten

MIT, siehe [`LICENSE`](LICENSE), Copyright (c) 2026 [m01n](https://m01n.com/) (m01n digital). Die Modellgewichte von Cohere Transcribe 2 stehen unter Apache 2.0. Drittkomponenten (`transcribe.cpp`, `miniz`, `whisper.cpp/ggml`, `cpp-httplib`, `nlohmann/json`, Silero VAD, OpenAI Whisper weights, `stb_vorbis 1.22` unter MIT, `miniaudio 0.11.24` unter MIT-0): siehe [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md), [`Packaging/licenses/`](Packaging/licenses/) und [`Resources/ggml-silero-v6.2.0.LICENSE.txt`](Resources/ggml-silero-v6.2.0.LICENSE.txt).
