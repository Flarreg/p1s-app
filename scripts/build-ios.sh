#!/usr/bin/env bash
# Build the unsigned P1S.ipa for sideloading (ESign, AltStore, Sideloadly…).
# Needs macOS with Xcode, Rust (rustup) and XcodeGen (`brew install xcodegen`).
#
#   scripts/build-ios.sh            # → ios/build/P1S.ipa
#   SIMULATOR=1 scripts/build-ios.sh  # also adds an Apple-silicon simulator slice
#   LIVE=1 scripts/build-ios.sh       # → ios/build/P1S-live.ipa, with the Lock Screen extension
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"
BUILD="$ROOT/ios/build"
rm -rf "$BUILD" "$ROOT/ios/Frameworks/P1sFfi.xcframework"
if [[ ! -f "$ROOT/ios/Frameworks/occt/lib/libOCCT.a" ]]; then
  echo "OpenCascade is missing: run scripts/build-occt.sh and copy build/occt-ios to ios/Frameworks/occt," >&2
  echo "or download the occt-ios release (gh release download occt-ios) and unpack it there." >&2
  exit 1
fi
mkdir -p "$BUILD/include" "$ROOT/ios/Frameworks" "$ROOT/ios/P1S/Bridge"

echo "==> Rust library for iOS"
rustup target add aarch64-apple-ios >/dev/null
cargo build -p p1s-ffi --release --target aarch64-apple-ios
LIBS=(-library "$TARGET_DIR/aarch64-apple-ios/release/libp1s_ffi.a" -headers "$BUILD/include")
if [[ "${SIMULATOR:-0}" == 1 ]]; then
  rustup target add aarch64-apple-ios-sim >/dev/null
  cargo build -p p1s-ffi --release --target aarch64-apple-ios-sim
  LIBS+=(-library "$TARGET_DIR/aarch64-apple-ios-sim/release/libp1s_ffi.a" -headers "$BUILD/include")
fi

echo "==> Swift bindings"
cargo build -p p1s-ffi --release
cargo run -q -p p1s-ffi --release --bin uniffi-bindgen -- generate \
  --library "$TARGET_DIR/release/libp1s_ffi.dylib" --language swift --out-dir "$BUILD/bindings"
cp "$BUILD/bindings/p1s_ffi.swift" "$ROOT/ios/P1S/Bridge/p1s_ffi.swift"
cp "$BUILD/bindings/p1s_ffiFFI.h" "$BUILD/include/"
cp "$BUILD/bindings/p1s_ffiFFI.modulemap" "$BUILD/include/module.modulemap"

echo "==> XCFramework"
xcodebuild -create-xcframework "${LIBS[@]}" -output "$ROOT/ios/Frameworks/P1sFfi.xcframework"

echo "==> Xcode project"
if [[ "${LIVE:-0}" == 1 ]]; then
  # The Lock Screen build: the widget extension (ios/project-live.yml) and
  # the Live Activities key in the app's Info.plist, put back afterwards.
  # (A copy of the plist elsewhere made the app's own one a resource too,
  # and two files then claimed P1S.app/Info.plist.)
  PLIST="$ROOT/ios/P1S/Resources/Info.plist"
  cp "$PLIST" "$BUILD/Info.plist.orig"
  trap 'cp "$BUILD/Info.plist.orig" "$PLIST"' EXIT
  /usr/libexec/PlistBuddy -c "Add :NSSupportsLiveActivities bool true" "$PLIST"
  (cd "$ROOT/ios" && xcodegen generate --quiet --spec project-live.yml)
else
  (cd "$ROOT/ios" && xcodegen generate --quiet)
fi

echo "==> Archive (unsigned)"
# The full log is kept; on failure every compiler error is printed, not just the tail.
LOG="$BUILD/xcodebuild.log"
if ! xcodebuild -project "$ROOT/ios/P1S.xcodeproj" -scheme P1S -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -archivePath "$BUILD/P1S.xcarchive" archive \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" >"$LOG" 2>&1; then
  echo "==> Build failed. Errors:"
  grep -E '(error|fatal error): ' "$LOG" | sort -u | head -n 300 || true
  echo "==> Last lines of the log:"
  tail -n 40 "$LOG"
  exit 1
fi
tail -n 3 "$LOG"

echo "==> IPA"
mkdir -p "$BUILD/Payload"
cp -R "$BUILD/P1S.xcarchive/Products/Applications/P1S.app" "$BUILD/Payload/"
IPA=P1S.ipa
[[ "${LIVE:-0}" == 1 ]] && IPA=P1S-live.ipa
(cd "$BUILD" && rm -f "$IPA" && zip -qry "$IPA" Payload)
echo "Done: $BUILD/$IPA ($(du -h "$BUILD/$IPA" | cut -f1))"
