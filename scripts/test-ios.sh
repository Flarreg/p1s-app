#!/usr/bin/env bash
# Run the app's UI tests on an iPad simulator. Needs macOS with Xcode, Rust,
# XcodeGen and the simulator build of OpenCascade in ios/Frameworks/occt
# (the occt-iossim release). Results: ios/build/tests.xcresult and test.log.
#
#   scripts/test-ios.sh                 # every UI test
#   ONLY=P1SUITests/LibraryStressTests/testRapidOpenClose scripts/test-ios.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"
BUILD="$ROOT/ios/build"
rm -rf "$BUILD" "$ROOT/ios/Frameworks/P1sFfi.xcframework"
mkdir -p "$BUILD/include" "$ROOT/ios/Frameworks" "$ROOT/ios/P1S/Bridge"

echo "==> Rust library for the simulator"
rustup target add aarch64-apple-ios-sim >/dev/null
cargo build -p p1s-ffi --release --target aarch64-apple-ios-sim

echo "==> Swift bindings"
cargo build -p p1s-ffi --release
cargo run -q -p p1s-ffi --release --bin uniffi-bindgen -- generate \
  --library "$TARGET_DIR/release/libp1s_ffi.dylib" --language swift --out-dir "$BUILD/bindings"
cp "$BUILD/bindings/p1s_ffi.swift" "$ROOT/ios/P1S/Bridge/p1s_ffi.swift"
cp "$BUILD/bindings/p1s_ffiFFI.h" "$BUILD/include/"
cp "$BUILD/bindings/p1s_ffiFFI.modulemap" "$BUILD/include/module.modulemap"
xcodebuild -create-xcframework \
  -library "$TARGET_DIR/aarch64-apple-ios-sim/release/libp1s_ffi.a" -headers "$BUILD/include" \
  -output "$ROOT/ios/Frameworks/P1sFfi.xcframework"

echo "==> Xcode project"
(cd "$ROOT/ios" && xcodegen generate --quiet)

echo "==> Simulator"
# An iPad (10th generation) on the newest iOS runtime, as the owner uses;
# any iPad if that model isn't offered.
RUNTIME=$(xcrun simctl list runtimes -j | python3 -c 'import json,sys; r=[x for x in json.load(sys.stdin)["runtimes"] if x["platform"]=="iOS" and x["isAvailable"]]; print(r[-1]["identifier"] if r else "")')
UDID=""
if [[ -n "$RUNTIME" ]]; then
  UDID=$(xcrun simctl create "P1S test iPad" "com.apple.CoreSimulator.SimDeviceType.iPad-10th-generation" "$RUNTIME" 2>/dev/null || true)
fi
if [[ -z "$UDID" ]]; then
  UDID=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; d=[x for v in json.load(sys.stdin)["devices"].values() for x in v if "iPad" in x["name"]]; print(d[0]["udid"] if d else "")')
fi
[[ -n "$UDID" ]] || { echo "No iPad simulator available" >&2; exit 1; }
xcrun simctl list devices | grep "$UDID" || true
xcrun simctl boot "$UDID" || true

echo "==> UI tests"
LOG="$BUILD/test.log"
ARGS=()
# Several tests can be named, separated by commas.
if [[ -n "${ONLY:-}" ]]; then
  IFS=',' read -ra PICKED <<< "$ONLY"
  for t in "${PICKED[@]}"; do ARGS+=(-only-testing:"$t"); done
fi
set +e
xcodebuild test -project "$ROOT/ios/P1S.xcodeproj" -scheme P1S -configuration Release \
  -destination "id=$UDID" -resultBundlePath "$BUILD/tests.xcresult" ${ARGS[@]+"${ARGS[@]}"} \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" \
  ENABLE_TESTABILITY=YES >"$LOG" 2>&1
STATUS=$?
set -e
grep -E "Test Case .*(passed|failed)|error: |METRIC |measured \[" "$LOG" | head -n 400 || true
echo "==> Crash logs from the simulator, if any"
find "$HOME/Library/Logs/DiagnosticReports" -name 'P1S*' -newer "$BUILD/include" 2>/dev/null | while read -r f; do
  echo "--- $f"; head -n 120 "$f"
done
exit $STATUS
