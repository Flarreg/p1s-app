#!/usr/bin/env bash
# Build P1S.ipa on Linux (tested target: Arch) for ESign or another
# sideloader that re-signs on the device. Not yet run end to end: see
# BUILDING.md for what each step needs.
#
# Needs, once:
#   - Rust (rustup), clang and llvm (pacman -S clang llvm)
#   - The Swift toolchain 6.1 or newer (AUR swift-bin, or swift.org's Linux tarball)
#   - xtool (github.com/xtool-org/xtool, AppImage) and `xtool setup`, which
#     asks for Xcode.xip downloaded with your own Apple ID and unpacks the
#     iOS SDK from it.
#
#   scripts/build-ipa-linux.sh    → ios/build/linux/P1S.ipa
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="$ROOT/ios/build/linux"
TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"
rm -rf "$OUT"
mkdir -p "$OUT/rust" "$OUT/module" "$ROOT/ios/P1S/Bridge"

# xtool keeps the iOS SDK it unpacked here (override with IOS_SDK=...).
SDK="${IOS_SDK:-$(ls -d "$HOME"/.local/share/xtool/sdk/*/iPhoneOS*.sdk 2>/dev/null | head -n1 || true)}"
[[ -d "$SDK" ]] || SDK="$(find "$HOME/.local/share" "$HOME/.xtool" -maxdepth 6 -type d -name 'iPhoneOS*.sdk' 2>/dev/null | head -n1 || true)"
if [[ ! -d "$SDK" ]]; then
  echo "No iOS SDK found. Run 'xtool setup' first, or set IOS_SDK=/path/to/iPhoneOS.sdk" >&2
  exit 1
fi
echo "==> iOS SDK: $SDK"

echo "==> Rust library for iOS (arm64)"
rustup target add aarch64-apple-ios >/dev/null
export IPHONEOS_DEPLOYMENT_TARGET=17.0 SDKROOT="$SDK"
export CC_aarch64_apple_ios=clang AR_aarch64_apple_ios=llvm-ar
export CFLAGS_aarch64_apple_ios="--target=arm64-apple-ios17.0 -isysroot $SDK"
# Only the static library: the shared one would need Apple's linker.
cargo rustc -p p1s-ffi --release --target aarch64-apple-ios --lib --crate-type staticlib
cp "$TARGET_DIR/aarch64-apple-ios/release/libp1s_ffi.a" "$OUT/rust/"

echo "==> Swift bindings"
cargo build -p p1s-ffi --release
cargo run -q -p p1s-ffi --release --bin uniffi-bindgen -- generate \
  --library "$TARGET_DIR/release/libp1s_ffi.so" --language swift --out-dir "$OUT/bindings"
cp "$OUT/bindings/p1s_ffi.swift" "$ROOT/ios/P1S/Bridge/p1s_ffi.swift"
cp "$OUT/bindings/p1s_ffiFFI.h" "$OUT/module/"
cat > "$OUT/module/module.modulemap" <<'MAP'
module p1s_ffiFFI {
    header "p1s_ffiFFI.h"
    link "p1s_ffi"
    export *
}
MAP

echo "==> Info.plist"
sed -e 's/$(EXECUTABLE_NAME)/P1S/' -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/app.p1s.control/' \
    -e 's/$(PRODUCT_NAME)/P1S/' -e 's/$(MARKETING_VERSION)/0.1.0/' -e 's/$(CURRENT_PROJECT_VERSION)/1/' \
    "$ROOT/ios/P1S/Resources/Info.plist" > "$OUT/Info.plist"

echo "==> App (xtool)"
cd "$ROOT/ios"
xtool dev build --ipa

IPA="$(find "$ROOT/ios/xtool" -maxdepth 2 -name '*.ipa' | head -n1 || true)"
if [[ -n "$IPA" ]]; then
  cp "$IPA" "$OUT/P1S.ipa"
else
  # Older xtool: package the .app ourselves (Payload/P1S.app, zipped).
  APP="$(find "$ROOT/ios/xtool" -maxdepth 2 -name '*.app' -type d | head -n1)"
  mkdir -p "$OUT/Payload" && cp -R "$APP" "$OUT/Payload/P1S.app"
  (cd "$OUT" && zip -qry P1S.ipa Payload)
fi
echo "Done: $OUT/P1S.ipa  (open it in ESign to sign and install)"
