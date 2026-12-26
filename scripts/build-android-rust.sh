#!/usr/bin/env bash
# Builds the shared Rust library for Android and the Kotlin code that calls it.
#
#   arm64-v8a: the phone (Razr Ultra 2025)
#   x86_64:    the emulator used for the picture tour
#
# Needs: cargo-ndk, the two Rust targets, and ANDROID_NDK_HOME.
set -euo pipefail
cd "$(dirname "$0")/.."

out=android/app/src/main/jniLibs
rm -rf "$out"
cargo ndk -t arm64-v8a -t x86_64 -o "$out" build --release -p p1s-ffi --lib

# Kotlin bindings, read from a host build of the same crate (the metadata
# UniFFI needs is the same on every target), then patched so Kotlin accepts
# them (see the script for why).
cargo build -p p1s-ffi --lib
host_lib="${CARGO_TARGET_DIR:-target}/debug/libp1s_ffi.so"
rm -rf android/app/src/main/java/uniffi
cargo run -q -p p1s-ffi --bin uniffi-bindgen -- generate --library "$host_lib" \
  --language kotlin --out-dir android/app/src/main/java --no-format
python3 scripts/android-patch-bindings.py android/app/src/main/java/uniffi/p1s_ffi/p1s_ffi.kt

# The .so files ship stripped: the release build keeps symbols for the
# bindings step above, which used the host library.
strip_tool=$(ls "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin/llvm-strip | head -n 1)
for so in "$out"/*/libp1s_ffi.so; do "$strip_tool" --strip-unneeded "$so"; done
ls -la "$out"/*/
