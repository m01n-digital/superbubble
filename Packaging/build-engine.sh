#!/usr/bin/env bash
# Baut die gebündelte Whisper-Engine (whisper-server) für Superbubble aus der offiziellen
# whisper.cpp-Quelle: arm64, macOS 14.0, statisch gelinkt, Metal mit eingebetteten Shadern.
# Nutzt kein Homebrew-whisper/ggml/libomp. cmake/ninja kommen aus einer lokalen venv im Arbeitsordner.
# Installiert nichts global.
# Patches aus Packaging/patches/*.patch werden auf eine frische Kopie der Quelle angewendet;
# die Upstream-Quelle selbst bleibt unverändert auf dem gepinnten Commit.
set -euo pipefail

PKG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_DIR="$PKG_DIR/patches"

WORK="${PKG_WORK_DIR:-/tmp/superbubble-work/superbubble-package}"   # gleicher Standard wie build-release.sh
WHISPER_TAG="v1.9.5"
WHISPER_COMMIT="d1be6fde11ac6e0407606b4e42fe72d34add8037"
WHISPER_REPO="https://github.com/ggml-org/whisper.cpp"
MACOS_MIN="14.0"
ARM_ARCH="armv8.4-a+dotprod+fp16"   # Basis Apple M1; bewusst kein -mcpu=native (Build-Rechner ist M5)

SRC="$WORK/src/whisper.cpp"
SRC_PATCHED="$WORK/src-patched/whisper.cpp"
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

# 2b. Patches auf eine frische Kopie anwenden ($SRC bleibt sauber, wiederholte Aufrufe bleiben möglich)
PATCHES=()
for p in "$PATCH_DIR"/*.patch; do [[ -f "$p" ]] && PATCHES+=("$p"); done
rm -rf "$SRC_PATCHED"
mkdir -p "$(dirname "$SRC_PATCHED")"
cp -R "$SRC" "$SRC_PATCHED"
for p in "${PATCHES[@]+"${PATCHES[@]}"}"; do
  if ! git -C "$SRC_PATCHED" apply --check "$p"; then
    echo "FEHLER: Patch passt nicht auf whisper.cpp $WHISPER_COMMIT: $(basename "$p")" >&2; exit 2
  fi
  git -C "$SRC_PATCHED" apply "$p"
  echo "Patch angewendet: $(basename "$p")"
done
if [[ -n "$(git -C "$SRC" status --porcelain)" ]]; then
  echo "FEHLER: whisper.cpp-Quelle wurde beim Patchen verändert" >&2; exit 2
fi

# 3. Konfigurieren + bauen
rm -rf "$BUILD" "$PREFIX"
rm -f "$OUT/engine-manifest.txt"   # ein Manifest gibt es nur zu einem Binary, das alle Prüfungen unten bestanden hat
# Lokale Quell- und Build-Pfade aus dem Binary heraushalten: __FILE__ steht in den Assert-Meldungen von ggml/whisper.
# -ffile-prefix-map deckt in Clang __FILE__ und Debug-Pfade ab, die beiden anderen Flags stehen zur Klarheit dabei.
# Jeder Ordner in der übergebenen und in der aufgelösten Schreibweise (/tmp ist auf macOS ein Symlink nach /private/tmp).
case "$WORK" in *[[:space:]]*) echo "FEHLER: Arbeitsordner mit Leerraum im Pfad: $WORK" >&2; exit 2 ;; esac
PREFIX_MAP=""
map_prefix() {   # map_prefix <Ordner> <neutraler Name>
  local d
  for d in "$1" "$(cd "$1" && pwd -P)"; do
    case " $PREFIX_MAP " in *" -ffile-prefix-map=$d=$2 "*) continue ;; esac
    PREFIX_MAP+=" -ffile-prefix-map=$d=$2 -fdebug-prefix-map=$d=$2 -fmacro-prefix-map=$d=$2"
  done
}
mkdir -p "$BUILD"
map_prefix "$SRC_PATCHED" whisper.cpp
map_prefix "$BUILD" engine-build
AVAIL="-Wunguarded-availability-new$PREFIX_MAP"
cmake -S "$SRC_PATCHED" -B "$BUILD" -G Ninja \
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
if [[ -f "$PATCH_DIR/whisper-server-window-context.patch" ]] && ! grep -qx 'window_context' < <(strings -a "$OUT/whisper-server"); then
  echo "FEHLER: Patch window_context ist im Binary nicht enthalten" >&2; exit 6
fi
# Keine lokalen Pfade im Binary: Homebrew, Benutzerordner, der Arbeitsordner dieses Builds (übergebene und aufgelöste
# Schreibweise) und der Standard-Arbeitsordner. Die Strings stehen in einer Datei, gesucht wird ohne Pipe
# (kein SIGPIPE, pipefail verschluckt keinen Treffer). Ein Treffer bricht hart ab; ein Manifest entsteht dann nicht.
strings -a "$OUT/whisper-server" > "$WORK/logs/engine-strings.txt"
LEAKS=0
for p in /opt/homebrew /usr/local/Cellar /Users/ "$WORK" "$(cd "$WORK" && pwd -P)" /tmp/superbubble-work; do
  HITS="$(grep -cF -- "$p" "$WORK/logs/engine-strings.txt" || true)"
  if [[ "$HITS" != "0" ]]; then
    echo "FEHLER: lokaler Pfad '$p' steht $HITS-mal im Binary:" >&2
    grep -F -- "$p" "$WORK/logs/engine-strings.txt" | sort -u | sed -n '1,5p' >&2
    LEAKS=1
  fi
done
[[ "$LEAKS" == "0" ]] || exit 7

{
  echo "whisper.cpp $WHISPER_TAG $HEAD_COMMIT"
  for p in "${PATCHES[@]+"${PATCHES[@]}"}"; do
    echo "patch $(basename "$p") $(shasum -a 256 "$p" | awk '{print $1}')"
  done
  echo "prefix-map whisper.cpp"   # Quellpfade im Binary neutralisiert; build-release.sh verlangt diese Zeile für den Cache
  echo "macos-min $MACOS_MIN arch arm64 cpu $ARM_ARCH"
  echo "cmake $(cmake --version | head -1 | awk '{print $3}')"
  echo "sdk $(xcrun --show-sdk-version) clang $(clang --version | head -1)"
  shasum -a 256 "$OUT/whisper-server"
} > "$OUT/engine-manifest.txt"
cat "$OUT/engine-manifest.txt"
echo "Engine: $OUT/whisper-server"
