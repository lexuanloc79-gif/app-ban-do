#!/usr/bin/env bash
# Build thư viện native đọc DWG / DGN v7 / DGN v8 (cadkit, Rust, MIT hoặc Apache-2.0)
# cho Android và đặt vào android/app/src/main/jniLibs.
# Cần: Rust (rustup) và Android NDK (ANDROID_NDK_HOME).
set -euo pipefail
VER=0.5.8
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-}}"
if [ -z "$ANDROID_NDK_HOME" ]; then echo "Cần đặt biến ANDROID_NDK_HOME"; exit 1; fi

command -v cargo-ndk >/dev/null || cargo install cargo-ndk --locked
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android

TMP="$(mktemp -d)"
cd "$TMP"
curl -fsSL "https://static.crates.io/crates/cadkit-capi/cadkit-capi-$VER.crate" | tar xz
cd "cadkit-capi-$VER"

export CARGO_PROFILE_RELEASE_OPT_LEVEL=s
export CARGO_PROFILE_RELEASE_STRIP=symbols
export RUSTFLAGS="${RUSTFLAGS:-} -C link-arg=-Wl,-z,max-page-size=16384"
cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 \
  -o "$ROOT/android/app/src/main/jniLibs" build --release --locked
ls -R "$ROOT/android/app/src/main/jniLibs"
