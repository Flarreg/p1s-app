#!/usr/bin/env bash
# Builds OpenCascade (OCCT) for Android and links the CAD kernel
# (cad/kernel/cad_kernel.cpp, the same C layer the iPad uses) into one
# shared library per ABI, for the Android CAD tab:
#
#   ABI=arm64-v8a scripts/build-occt-android.sh   # the phone
#   ABI=x86_64    scripts/build-occt-android.sh   # the emulator
#   → build/occt-android/<abi>/libcadkernel.so
#
# Needs ANDROID_NDK_HOME, CMake and Ninja. Takes 30–60 minutes per ABI.
# Same modules as the iPad build (scripts/build-occt.sh): modelling and data
# exchange only, no viewer, no FreeType, FreeImage or TBB.
set -euo pipefail

OCCT_TAG="${OCCT_TAG:-V7_9_3}"
ABI="${ABI:-arm64-v8a}"
API=29
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NDK="${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME}"
WORK="${OCCT_WORK:-$ROOT/build/occt-work-android}"
OUT="$ROOT/build/occt-android/$ABI"
case "$ABI" in
  arm64-v8a) TARGET=aarch64-linux-android$API ;;
  x86_64) TARGET=x86_64-linux-android$API ;;
  *) echo "ABI must be arm64-v8a or x86_64" >&2; exit 1 ;;
esac
mkdir -p "$WORK" "$OUT"
cd "$WORK"

if [[ ! -d src ]]; then
  git clone --depth 1 --branch "$OCCT_TAG" https://github.com/Open-Cascade-SAS/OCCT.git src
fi

cmake -S src -B "build-$ABI" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI="$ABI" \
  -DANDROID_PLATFORM="android-$API" \
  -DANDROID_STL=c++_static \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_FLAGS="-ffunction-sections -fdata-sections" \
  -DCMAKE_CXX_FLAGS="-ffunction-sections -fdata-sections -fvisibility-inlines-hidden" \
  -DCMAKE_INSTALL_PREFIX="$WORK/install-$ABI" \
  -DBUILD_LIBRARY_TYPE=Static \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_MODULE_FoundationClasses=ON \
  -DBUILD_MODULE_ModelingData=ON \
  -DBUILD_MODULE_ModelingAlgorithms=ON \
  -DBUILD_MODULE_ApplicationFramework=ON \
  -DBUILD_MODULE_DataExchange=ON \
  -DBUILD_MODULE_Visualization=OFF \
  -DBUILD_MODULE_Draw=OFF \
  -DBUILD_DOC_Overview=OFF \
  -DBUILD_SAMPLES_QT=OFF \
  -DUSE_FREETYPE=OFF -DUSE_FREEIMAGE=OFF -DUSE_RAPIDJSON=OFF -DUSE_DRACO=OFF \
  -DUSE_TBB=OFF -DUSE_VTK=OFF -DUSE_OPENGL=OFF -DUSE_GLES2=OFF -DUSE_TK=OFF -DUSE_XLIB=OFF \
  -DUSE_OPENVR=OFF -DUSE_FFMPEG=OFF -DUSE_EIGEN=OFF -DUSE_D3D=OFF

cmake --build "build-$ABI" --parallel "$(nproc)"
cmake --install "build-$ABI" >/dev/null

INC="$(dirname "$(find "$WORK/install-$ABI" -type f -name Standard.hxx -print -quit)")"
LIBS=$(find "$WORK/install-$ABI" -name 'libTK*.a' | sort)
BIN="$(ls -d "$NDK"/toolchains/llvm/prebuilt/*/bin | head -n 1)"

# Only the cad_ functions are exported; everything else stays inside.
cat > "$WORK/exports.map" <<'MAP'
{ global: cad_*; local: *; };
MAP

"$BIN/clang++" --target="$TARGET" -std=c++17 -O2 -fPIC \
  -Wno-deprecated-declarations -I"$INC" \
  -shared -o "$OUT/libcadkernel.so" "$ROOT/cad/kernel/cad_kernel.cpp" \
  -Wl,--start-group $LIBS -Wl,--end-group \
  -static-libstdc++ -Wl,--gc-sections -Wl,--version-script="$WORK/exports.map" \
  -Wl,-z,max-page-size=16384 -llog -lm
"$BIN/llvm-strip" --strip-unneeded "$OUT/libcadkernel.so"
echo "$OCCT_TAG" > "$OUT/VERSION"
echo "Done: $OUT/libcadkernel.so ($(du -sh "$OUT/libcadkernel.so" | cut -f1))"
