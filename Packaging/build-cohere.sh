#!/usr/bin/env bash
# Nach build-engine.sh (Werkzeuge und geprüfte Whisper-Header).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd -P)/Cohere"
WORK="$(cd "${PKG_WORK_DIR:?}" && pwd -P)"
SRC="$WORK/src/transcribe.cpp"
PIN=ca0b6865da8b0e49237cb9d710c37000b814a95c
export PATH="$WORK/tools/cmakevenv/bin:/usr/bin:/bin:/usr/sbin:/sbin"
if [[ ! -d "$SRC/.git" ]]; then
  git clone --no-checkout https://github.com/handy-computer/transcribe.cpp "$SRC"
  git -C "$SRC" checkout --detach "$PIN"
fi
check_source() {
  [[ "$(git -C "$1" rev-parse HEAD)" == "$2" && -z "$(git -C "$1" status --porcelain)" ]] || exit 2
}
check_source "$SRC" "$PIN"
check_source "$WORK/src/whisper.cpp" d1be6fde11ac6e0407606b4e42fe72d34add8037
BUILD="$WORK/cohere-build"
CPU=armv8.4-a+dotprod+fp16
FLAGS="-Werror=unguarded-availability-new -ffile-prefix-map=$WORK=. -ffile-prefix-map=$HERE=Cohere"
cmake -S "$HERE" -B "$BUILD" -G Ninja -DSOURCES="$WORK/src" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DCMAKE_C_FLAGS="$FLAGS" -DCMAKE_CXX_FLAGS="$FLAGS" -DCMAKE_OBJC_FLAGS="$FLAGS" -DCMAKE_OBJCXX_FLAGS="$FLAGS" \
  -DTRANSCRIBE_BUILD_TESTS=OFF -DTRANSCRIBE_BUILD_EXAMPLES=OFF -DTRANSCRIBE_BUILD_SHARED=OFF \
  -DTRANSCRIBE_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_METAL_MACOSX_VERSION_MIN=14.0 \
  -DGGML_NATIVE=OFF -DGGML_CPU_ARM_ARCH="$CPU" -DGGML_OPENMP=OFF -DBUILD_SHARED_LIBS=OFF \
  > "$WORK/logs/cohere-configure.log" 2>&1
cmake --build "$BUILD" --target cohere-server -j "$(sysctl -n hw.ncpu)" > "$WORK/logs/cohere-build.log" 2>&1
BIN="$BUILD/cohere-server"
[[ "$(lipo -archs "$BIN")" == arm64 ]]
xcrun vtool -show-build "$BIN" | tee "$WORK/logs/cohere-vtool.txt"
grep -Eq 'minos 14\.0$' "$WORK/logs/cohere-vtool.txt"
otool -L "$BIN" | tee "$WORK/logs/cohere-otool.txt"
if tail -n +2 "$WORK/logs/cohere-otool.txt" | grep -vE '^[[:space:]]+(/usr/lib/|/System/Library/)'; then exit 4; fi
strings -a "$BIN" > "$WORK/logs/cohere-strings.txt"
if grep -F -e "$WORK" -e "$HERE" "$WORK/logs/cohere-strings.txt"; then exit 5; fi
if grep -E '/Users/|/opt/homebrew|/usr/local/Cellar|/tmp/[^/]+/(src|cohere-build)/|/private/var/folders/' "$WORK/logs/cohere-strings.txt"; then exit 5; fi
grep -q 'kernel_mul_mv' "$WORK/logs/cohere-strings.txt"
install -m 755 "$BIN" "$WORK/engine/cohere-server"
{
  echo "transcribe.cpp $PIN arm64 $CPU macOS 14.0 Metal embedded"
  (cd "$HERE" && shasum -a 256 CMakeLists.txt server.cpp)
  (cd "$WORK/engine" && shasum -a 256 cohere-server)
} > "$WORK/engine/cohere-manifest.txt"
