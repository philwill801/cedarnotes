#!/bin/bash
# Produces the shippable CedarNotes.app: arm64-only slice of the universal build,
# re-signed adhoc.
#
# Why arm64-only: on macOS 27 (Golden Gate) the universal (fat) CedarNotes binary
# is held at exec before dyld loads any library (AppleSystemPolicy hold on the fat
# layout, reproduced 2026-12-02; the identical arm64-only slice launches cleanly,
# as do bare and bundled C/Swift probes). x86_64 compile health is still covered
# by the build + runtime-verify workflows; the shipped artifact is Apple Silicon.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=CedarNotes.app
BIN="$APP/Contents/MacOS/CedarNotes"
lipo -thin arm64 "$BIN" -output "$BIN.arm64"
mv "$BIN.arm64" "$BIN"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
file "$BIN"
