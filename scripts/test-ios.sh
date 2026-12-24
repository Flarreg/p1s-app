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
# No hardware keyboard: with one connected, UIKit's keyboard focus system
# searches the whole screen on every change, which adds hundreds of
# milliseconds to each screen switch under test and isn't what a touch-only
# iPad does.
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false || true
xcrun simctl boot "$UDID" || true

echo "==> UI tests"
LOG="$BUILD/test.log"
# xcodebuild hands TEST_RUNNER_* variables to the tests without the prefix.
if [[ -n "${TOUR_MODE:-}" ]]; then export TEST_RUNNER_TOUR_MODE="$TOUR_MODE"; fi
# Each picture is also written here the moment it's taken, so a run that
# hits the job's time limit still keeps every picture taken so far (the
# test results bundle is only readable once the run ends cleanly).
export TEST_RUNNER_SHOT_DIR="$ROOT/ios/build/shots-live"
mkdir -p "$TEST_RUNNER_SHOT_DIR"
ARGS=()
# Several tests can be named, separated by commas.
if [[ -n "${ONLY:-}" ]]; then
  IFS=',' read -ra PICKED <<< "$ONLY"
  for t in "${PICKED[@]}"; do ARGS+=(-only-testing:"$t"); done
fi
set +e
if [[ "${PROFILE:-}" == "launch" ]]; then
  # Research only: three launches under the App Launch template, with no
  # test seeding, the way a person opens the app (demo printer on).
  SETTINGS=(CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=""
    DEBUG_INFORMATION_FORMAT=dwarf-with-dsym)
  xcodebuild build -project "$ROOT/ios/P1S.xcodeproj" -scheme P1S -configuration Release \
    -derivedDataPath "$BUILD/dd" -destination "id=$UDID" "${SETTINGS[@]}" >"$LOG" 2>&1
  APP=$(find "$BUILD/dd/Build/Products" -name 'P1S.app' -maxdepth 3 -type d | head -1)
  echo "app: ${APP:-none}" | tee -a "$BUILD/xctrace.log"
  xcrun simctl install "$UDID" "$APP" >>"$BUILD/xctrace.log" 2>&1
  # One launch first to set the demo printer up and let the system cache settle.
  xcrun simctl launch "$UDID" app.p1s.control -pref.demo.active "<true/>" >>"$BUILD/xctrace.log" 2>&1
  sleep 12
  for n in 1 2 3; do
    xcrun simctl terminate "$UDID" app.p1s.control >>"$BUILD/xctrace.log" 2>&1 || true
    sleep 3
    xcrun xctrace record --template 'App Launch' --device "$UDID" --time-limit 15s \
      --output "$BUILD/launch$n.trace" --launch -- "$APP" -pref.demo.active "<true/>" >>"$BUILD/xctrace.log" 2>&1 || true
    xcrun xctrace export --input "$BUILD/launch$n.trace" --toc >"$BUILD/launch$n-toc.xml" 2>>"$BUILD/xctrace.log" || true
    for schema in life-cycle-period app-launch-phase dyld-library-load static-initializer-time os-signpost; do
      xcrun xctrace export --input "$BUILD/launch$n.trace" \
        --xpath "/trace-toc/run[@number=\"1\"]/data/table[@schema=\"$schema\"]" \
        >"$BUILD/launch$n-$schema.xml" 2>>"$BUILD/xctrace.log" || true
    done
    xcrun xctrace export --input "$BUILD/launch$n.trace" \
      --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' \
      >"$BUILD/launch$n-prof.xml" 2>>"$BUILD/xctrace.log" || true
    gzip -f "$BUILD/launch$n-prof.xml" || true
  done
  STATUS=0
elif [[ -n "${PROFILE:-}" ]]; then
  # Time Profiler on the app while the self-driven speed test runs: build
  # first, then attach to the app once it relaunches for that test.
  SETTINGS=(CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" ENABLE_TESTABILITY=YES
    DEBUG_INFORMATION_FORMAT=dwarf-with-dsym)
  xcodebuild build-for-testing -project "$ROOT/ios/P1S.xcodeproj" -scheme P1S -configuration Release \
    -derivedDataPath "$BUILD/dd" -destination "id=$UDID" "${SETTINGS[@]}" >"$LOG" 2>&1
  xcodebuild test-without-building -project "$ROOT/ios/P1S.xcodeproj" -scheme P1S -configuration Release \
    -derivedDataPath "$BUILD/dd" -destination "id=$UDID" -resultBundlePath "$BUILD/tests.xcresult" \
    -only-testing:P1SUITests/ScreenTourTests/testSelfTour "${SETTINGS[@]}" >>"$LOG" 2>&1 &
  TEST_PID=$!
  APP_PID=""
  # Wait for the app's relaunch with -UITestSelfTour, then take the newest
  # process named P1S (the launch itself can show up first under another pid).
  for _ in $(seq 1 600); do
    if pgrep -f -- "-UITestSelfTour" >/dev/null 2>&1; then
      sleep 1
      APP_PID=$(pgrep -n -x P1S || true)
      [[ -n "$APP_PID" ]] && break
    fi
    sleep 0.5
  done
  ps -o pid,command -p "${APP_PID:-1}" >>"$BUILD/xctrace.log" 2>&1 || true
  echo "==> Profiling app pid ${APP_PID:-none}"
  if [[ -n "$APP_PID" ]]; then
    xcrun xctrace record --template 'Time Profiler' --device "$UDID" --attach "$APP_PID" --time-limit 90s \
      --output "$BUILD/prof.trace" >>"$BUILD/xctrace.log" 2>&1 || true
  fi
  wait $TEST_PID
  STATUS=$?
  if [[ -d "$BUILD/prof.trace" ]]; then
    # Put the app's own function names in the trace; without its dSYM most
    # of the app's frames export as "?".
    DSYM=$(find "$BUILD/dd/Build/Products" -name 'P1S.app.dSYM' -maxdepth 3 | head -1)
    if [[ -n "$DSYM" ]]; then
      xcrun xctrace symbolicate --input "$BUILD/prof.trace" --output "$BUILD/prof-sym.trace" \
        --dsym "$DSYM" >>"$BUILD/xctrace.log" 2>&1 && rm -rf "$BUILD/prof.trace" && mv "$BUILD/prof-sym.trace" "$BUILD/prof.trace"
    fi
    echo "dSYM: ${DSYM:-none}" >>"$BUILD/xctrace.log"
    xcrun xctrace export --input "$BUILD/prof.trace" --toc >"$BUILD/prof-toc.xml" 2>>"$BUILD/xctrace.log" || true
    xcrun xctrace export --input "$BUILD/prof.trace" \
      --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' \
      >"$BUILD/prof.xml" 2>>"$BUILD/xctrace.log" || true
    gzip -f "$BUILD/prof.xml" || true
  fi
else
xcodebuild test -project "$ROOT/ios/P1S.xcodeproj" -scheme P1S -configuration Release \
  -destination "id=$UDID" -resultBundlePath "$BUILD/tests.xcresult" ${ARGS[@]+"${ARGS[@]}"} \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" \
  ENABLE_TESTABILITY=YES >"$LOG" 2>&1
STATUS=$?
fi
set -e
grep -E "Test Case .*(passed|failed)|error: |METRIC |measured \[" "$LOG" | head -n 400 || true
echo "==> Crash logs from the simulator, if any"
find "$HOME/Library/Logs/DiagnosticReports" -name 'P1S*' -newer "$BUILD/include" 2>/dev/null | while read -r f; do
  echo "--- $f"; head -n 120 "$f"
done
exit $STATUS
