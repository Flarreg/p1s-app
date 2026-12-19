#!/usr/bin/env bash
# Build OpenCascade (OCCT) as one static library for iOS arm64, for the CAD
# tab. Needs macOS with Xcode, CMake and Ninja. Takes 30–60 minutes.
#
#   scripts/build-occt.sh                          # → build/occt-ios/{include,lib/libOCCT.a}
#   OCCT_SDK=iphonesimulator scripts/build-occt.sh # → build/occt-iossim (Apple-silicon
#                                                  #   simulator, for the UI tests)
#
# Only the modelling and data exchange modules are built: no viewer, no Draw,
# no FreeType, FreeImage or TBB. The app tessellates and draws shapes itself.
set -euo pipefail

OCCT_TAG="${OCCT_TAG:-V7_9_3}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK_NAME="${OCCT_SDK:-iphoneos}"
case "$SDK_NAME" in
  iphoneos) SUFFIX=ios ;;
  iphonesimulator) SUFFIX=iossim ;;
  *) echo "OCCT_SDK must be iphoneos or iphonesimulator" >&2; exit 1 ;;
esac
WORK="${OCCT_WORK:-$ROOT/build/occt-work-$SUFFIX}"
OUT="$ROOT/build/occt-$SUFFIX"
mkdir -p "$WORK"
cd "$WORK"

if [[ ! -d src ]]; then
  git clone --depth 1 --branch "$OCCT_TAG" https://github.com/Open-Cascade-SAS/OCCT.git src
fi

SDK="$(xcrun --sdk "$SDK_NAME" --show-sdk-path)"
cmake -S src -B build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_SYSROOT="$SDK" \
  -DCMAKE_C_FLAGS="$([[ $SDK_NAME == iphonesimulator ]] && echo '-target arm64-apple-ios17.0-simulator')" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
  -DCMAKE_CXX_FLAGS="-fvisibility-inlines-hidden $([[ $SDK_NAME == iphonesimulator ]] && echo '-target arm64-apple-ios17.0-simulator')" \
  -DCMAKE_INSTALL_PREFIX="$WORK/install" \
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

cmake --build build --parallel "$(sysctl -n hw.ncpu)"
cmake --install build >/dev/null

rm -rf "$OUT"
mkdir -p "$OUT/lib"
INC="$(find "$WORK/install" -type f -name Standard.hxx -print -quit)"
cp -R "$(dirname "$INC")" "$OUT/include"
LIBS=$(find "$WORK/install" -name 'libTK*.a' | sort)
echo "$LIBS" | sed 's#.*/##' > "$OUT/toolkits.txt"
libtool -static -o "$OUT/lib/libOCCT.a" $LIBS 2>/dev/null
strip -S "$OUT/lib/libOCCT.a"
echo "$OCCT_TAG" > "$OUT/VERSION"
echo "Done: $OUT ($(du -sh "$OUT/lib/libOCCT.a" | cut -f1), $(wc -l < "$OUT/toolkits.txt") toolkits)"
