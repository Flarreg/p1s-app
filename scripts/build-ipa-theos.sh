#!/usr/bin/env bash
# Build P1S.ipa on Linux with Theos, for ESign or another sideloader that
# re-signs on the device. Not yet run end to end here (this machine has no
# Theos or iOS SDK); the Rust half has been cross-compiled for arm64 iOS.
#
# Needs, once:
#   - Theos with its Linux Swift toolchain and an iOS SDK in $THEOS/sdks
#     (bash -c "$(curl -fsSL https://raw.githubusercontent.com/theos/theos/master/bin/install-theos)")
#   - Rust (rustup), clang and llvm, python3
#   - Optional: ImageMagick (magick) for the home screen icon sizes
#
#   THEOS=/opt/theos scripts/build-ipa-theos.sh    → ios/build/theos/P1S.ipa
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
: "${THEOS:=${HOME}/theos}"
[[ -d "$THEOS" ]] || THEOS=/opt/theos
[[ -f "$THEOS/makefiles/common.mk" ]] || { echo "Theos not found. Set THEOS=/path/to/theos" >&2; exit 1; }
export THEOS
SDK="${IOS_SDK:-$(ls -d "$THEOS"/sdks/iPhoneOS*.sdk 2>/dev/null | sort -V | tail -n1 || true)}"
[[ -d "$SDK" ]] || { echo "No iOS SDK in $THEOS/sdks. Add one, or set IOS_SDK=/path/to/iPhoneOS.sdk" >&2; exit 1; }
echo "==> Theos: $THEOS   SDK: $SDK"

OUT="$ROOT/ios/build/theos"
TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"
# Theos doesn't notice a changed Rust library, so always start clean.
rm -rf "$OUT"
mkdir -p "$OUT/rust" "$OUT/module" "$OUT/Resources" "$ROOT/ios/P1S/Bridge"

echo "==> Rust library for iOS (arm64)"
rustup target add aarch64-apple-ios >/dev/null
export IPHONEOS_DEPLOYMENT_TARGET=17.0 SDKROOT="$SDK"
export CC_aarch64_apple_ios=clang AR_aarch64_apple_ios=llvm-ar
export CFLAGS_aarch64_apple_ios="--target=arm64-apple-ios17.0 -isysroot $SDK"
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

echo "==> Info.plist and icon"
sed -e 's/$(EXECUTABLE_NAME)/P1S/' -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/app.p1s.control/' \
    -e 's/$(PRODUCT_NAME)/P1S/' -e 's/$(MARKETING_VERSION)/0.1.0/' -e 's/$(CURRENT_PROJECT_VERSION)/1/' \
    "$ROOT/ios/P1S/Resources/Info.plist" > "$OUT/Resources/Info.plist"
ICON="$ROOT/ios/P1S/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
# Linux has no actool, so the icon goes in as loose PNGs named in Info.plist.
if command -v magick >/dev/null; then
  magick "$ICON" -resize 152x152 "$OUT/Resources/AppIcon76x76@2x~ipad.png"
  magick "$ICON" -resize 167x167 "$OUT/Resources/AppIcon83.5x83.5@2x~ipad.png"
  magick "$ICON" -resize 120x120 "$OUT/Resources/AppIcon60x60@2x.png"
else
  echo "    (no ImageMagick: using the 1024 px icon for every size)"
  for n in "AppIcon76x76@2x~ipad" "AppIcon83.5x83.5@2x~ipad" "AppIcon60x60@2x"; do cp "$ICON" "$OUT/Resources/$n.png"; done
fi
python3 - "$OUT/Resources/Info.plist" <<'PY'
import plistlib, sys
p = sys.argv[1]
d = plistlib.load(open(p, "rb"))
icons = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["AppIcon60x60", "AppIcon76x76", "AppIcon83.5x83.5"]}}
d["CFBundleIcons"] = icons
d["CFBundleIcons~ipad"] = icons
d["MinimumOSVersion"] = "17.0"
d["UIDeviceFamily"] = [1, 2]
plistlib.dump(d, open(p, "wb"))
PY

echo "==> Theos project"
ln -s "$ROOT/ios/P1S" "$OUT/Sources"
cat > "$OUT/Makefile" <<'MK'
TARGET := iphone:clang:latest:17.0
ARCHS = arm64
include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = P1S
P1S_FILES = $(shell find -L Sources -name '*.swift' -not -path '*/Resources/*')
P1S_SWIFTFLAGS = -swift-version 5 -I module
P1S_LDFLAGS = -Lrust -lp1s_ffi -lc++ -liconv
P1S_FRAMEWORKS = UIKit SwiftUI SceneKit WebKit Network Security UserNotifications UniformTypeIdentifiers ImageIO
P1S_INSTALL_PATH = /Applications

include $(THEOS_MAKE_PATH)/application.mk
MK

echo "==> App (Theos)"
cd "$OUT"
make clean >/dev/null 2>&1 || true
make package FINALPACKAGE=1 PACKAGE_FORMAT=ipa

IPA="$(find "$OUT/packages" -maxdepth 1 -name '*.ipa' | head -n1 || true)"
if [[ -z "$IPA" ]]; then
  # Older Theos without the ipa format: package the built .app ourselves.
  APP="$(find "$OUT/.theos" -type d -name 'P1S.app' | head -n1)"
  mkdir -p "$OUT/Payload" && cp -R "$APP" "$OUT/Payload/P1S.app"
  (cd "$OUT" && zip -qry P1S.ipa Payload)
  IPA="$OUT/P1S.ipa"
fi
[[ "$IPA" == "$OUT/P1S.ipa" ]] || cp "$IPA" "$OUT/P1S.ipa"
echo "Done: $OUT/P1S.ipa  (open it in ESign to sign and install)"
