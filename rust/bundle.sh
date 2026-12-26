#!/bin/sh
set -eu
cd "$(dirname "$0")"
cargo build --locked
app="dist/StreamGuard Rust 2.1.app"
mkdir -p "$app/Contents/MacOS"
install -m755 target/debug/streamguard "$app/Contents/MacOS/streamguard"
install -m644 Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify "$app"
