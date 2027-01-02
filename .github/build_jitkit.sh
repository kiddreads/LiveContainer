#!/bin/sh
# Builds JITKit (the "Built in" JIT enabler) for iOS and puts the signed dylib in $1.
# Needs a Rust toolchain from rustup.
set -e
out="$1"
[ -n "$out" ] || { echo "usage: build_jitkit.sh <Frameworks folder>" >&2; exit 1; }
command -v rustup >/dev/null 2>&1 || . "$HOME/.cargo/env"
rustup target add aarch64-apple-ios
(cd JITKit && cargo build --locked --release --target aarch64-apple-ios)
lib="$out/libblockintouch_jit.dylib"
cp JITKit/target/aarch64-apple-ios/release/libblockintouch_jit.dylib "$lib"
install_name_tool -id @rpath/libblockintouch_jit.dylib "$lib"
nm -gU "$lib" > jit-symbols.txt
grep -q _bit_jit_run jit-symbols.txt
grep -q _bit_jit_pair_start jit-symbols.txt
rm jit-symbols.txt
ldid -S "$lib"
ls -la "$lib"
