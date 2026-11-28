#!/usr/bin/env bash
# Baut die gebündelte Whisper-Engine (whisper-server) für Superbubble aus der offiziellen
# whisper.cpp-Quelle: arm64, macOS 14.0, statisch gelinkt, Metal mit eingebetteten Shadern.
# Nutzt kein Homebrew-whisper/ggml/libomp. cmake/ninja kommen aus einer lokalen venv im Arbeitsordner.
# Installiert nichts global.
set -euo pipefail

WORK="${PKG_WORK_DIR:-/tmp/superbubble-work/superbubble-package}"   # gleicher Standard wie build-release.sh
WHISPER_TAG="v1.9.5"
WHISPER_COMMIT="d1be6fde11ac6e0407606b4e42fe72d34add8037"
WHISPER_REPO="https://github.com/ggml-org/whisper.cpp"
MACOS_MIN="14.0"
ARM_ARCH="armv8.4-a+dotprod+fp16"   # Basis Apple M1; bewusst kein -mcpu=native (Build-Rechner ist M5)

SRC="$WORK/src/whisper.cpp"
BUILD="$WORK/engine-build"
PREFIX="$WORK/engine-prefix"
OUT="$WORK/engine"
VENV="$WORK/tools/cmakevenv"

mkdir -p "$WORK/src" "$WORK/tools" "$WORK/logs" "$OUT"

# 1. Werkzeuge lokal (keine globale Installation)
if [[ ! -x "$VENV/bin/cmake" || ! -x "$VENV/bin/ninja" ]]; then
  uv venv -q "$VENV"
  uv pip install -q --python "$VENV/bin/python" cmake ninja
fi
export PATH="$VENV/bin:/usr/bin:/bin:/usr/sbin:/sbin"   # Homebrew bewusst nicht im PATH

# 2. Quelle auf exakten Commit
if [[ ! -d "$SRC/.git" ]]; then
  git -c advice.detachedHead=false clone -q --depth 1 --branch "$WHISPER_TAG" "$WHISPER_REPO" "$SRC"
fi
HEAD_COMMIT="$(git -C "$SRC" rev-parse HEAD)"
if [[ "$HEAD_COMMIT" != "$WHISPER_COMMIT" ]]; then
  echo "FEHLER: whisper.cpp steht auf $HEAD_COMMIT, erwartet $WHISPER_COMMIT" >&2; exit 2
fi
if [[ -n "$(git -C "$SRC" status --porcelain)" ]]; then
  echo "FEHLER: whisper.cpp-Quelle hat lokale Änderungen" >&2; exit 2
fi

# 3. Konfigurieren + bauen
rm -rf "$BUILD" "$PREFIX"
AVAIL="-Wunguarded-availability-new"
cmake -S "$SRC" -B "$BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_MIN" \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_C_FLAGS="$AVAIL" -DCMAKE_CXX_FLAGS="$AVAIL" -DCMAKE_OBJC_FLAGS="$AVAIL" \
  -DBUILD_SHARED_LIBS=OFF \
  -DGGML_NATIVE=OFF \
  -DGGML_CPU_ARM_ARCH="$ARM_ARCH" \
  -DGGML_METAL=ON \
  -DGGML_METAL_EMBED_LIBRARY=ON \
  -DGGML_METAL_MACOSX_VERSION_MIN="$MACOS_MIN" \
  -DGGML_BLAS=ON -DGGML_ACCELERATE=ON \
  -DGGML_OPENMP=OFF \
  -DWHISPER_BUILD_TESTS=OFF \
  -DWHISPER_BUILD_EXAMPLES=ON \
  -DWHISPER_BUILD_SERVER=ON \
  -DWHISPER_SDL2=OFF -DWHISPER_CURL=OFF -DWHISPER_COREML=OFF -DWHISPER_FFMPEG=OFF \
  > "$WORK/logs/engine-configure.log" 2>&1
cmake --build "$BUILD" --target whisper-server -j "$(sysctl -n hw.ncpu)" > "$WORK/logs/engine-build.log" 2>&1

BIN="$BUILD/bin/whisper-server"
[[ -x "$BIN" ]] || { echo "FEHLER: $BIN fehlt" >&2; exit 3; }
cp -f "$BIN" "$OUT/whisper-server"
chmod 755 "$OUT/whisper-server"

# 4. Prüfungen: Architektur, minos, keine fremden dylibs
file "$OUT/whisper-server"
xcrun vtool -show-build "$OUT/whisper-server" | tee "$WORK/logs/engine-vtool.txt"
otool -L "$OUT/whisper-server" | tee "$WORK/logs/engine-otool.txt"
if otool -L "$OUT/whisper-server" | tail -n +2 | grep -vE '^\s+(/usr/lib/|/System/Library/)' | grep -q .; then
  echo "FEHLER: whisper-server linkt Nicht-System-Bibliotheken" >&2; exit 4
fi
if otool -l "$OUT/whisper-server" | grep -A2 LC_RPATH | grep -q path; then
  echo "HINWEIS: LC_RPATH vorhanden:"; otool -l "$OUT/whisper-server" | grep -A2 LC_RPATH
fi
MINOS="$(xcrun vtool -show-build "$OUT/whisper-server" | awk '/minos/{print $2}')"
[[ "$MINOS" == "$MACOS_MIN" ]] || { echo "FEHLER: minos $MINOS statt $MACOS_MIN" >&2; exit 5; }
if grep -E "only available on macOS|unguarded-availability" "$WORK/logs/engine-build.log" >/dev/null; then
  echo "WARNUNG: Verfügbarkeits-Warnungen im Build-Log:" >&2
  grep -E "only available on macOS|unguarded-availability" "$WORK/logs/engine-build.log" | sort -u >&2
fi
for p in /opt/homebrew /usr/local/Cellar /Users/; do
  if strings "$OUT/whisper-server" | grep -q "$p"; then
    echo "HINWEIS: String '$p' im Binary:"; strings "$OUT/whisper-server" | grep "$p" | sort -u | head -5
  fi
done

{
  echo "whisper.cpp $WHISPER_TAG $HEAD_COMMIT"
  echo "macos-min $MACOS_MIN arch arm64 cpu $ARM_ARCH"
  echo "cmake $(cmake --version | head -1 | awk '{print $3}')"
  echo "sdk $(xcrun --show-sdk-version) clang $(clang --version | head -1)"
  shasum -a 256 "$OUT/whisper-server"
} > "$OUT/engine-manifest.txt"
cat "$OUT/engine-manifest.txt"
echo "Engine: $OUT/whisper-server"
