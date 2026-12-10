#!/bin/bash
# Build CedarNotes.app. Needs only Xcode Command Line Tools (xcode-select --install).
set -euo pipefail

cd "$(dirname "$0")"

# Inject Google OAuth credentials into the generated config source.
# With no config/oauth-client.json this generates a placeholder build:
# everything works except Google sign-in, which reports it is not configured.
./Scripts/gen-oauth-config.sh

if ! command -v swift >/dev/null 2>&1; then
    echo "Swift not found. Install the Xcode Command Line Tools first:"
    echo "    xcode-select --install"
    exit 1
fi

echo "==> Building (this can take a couple of minutes the first time)"
if [ "${CI:-}" = "true" ]; then
    # CI: universal binary so the artifact runs natively on Apple Silicon and Intel.
    if ! swift build -c release --arch arm64 --arch x86_64; then
        echo "==> Build failed; re-running arm64 only to surface compiler errors"
        swift build -c release --arch arm64 2>&1 | grep -E "error|warning: var|\.swift:[0-9]+" | grep -v sqlite3 | head -40 || true
        exit 1
    fi
    BIN=".build/apple/Products/Release/CedarNotes"
else
    swift build -c release
    BIN=".build/release/CedarNotes"
fi

APP="CedarNotes.app"
echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/diarize.py "$APP/Contents/Resources/"
cp Resources/setup-diarization.sh "$APP/Contents/Resources/"
chmod +x "$APP/Contents/Resources/setup-diarization.sh"

if [ -d Resources/AppIcon.iconset ] && command -v iconutil >/dev/null 2>&1; then
    echo "==> Building app icon"
    iconutil -c icns Resources/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
fi

# Re-sign after all resources are in place so the icon is covered.
echo "==> Signing (ad-hoc, for this Mac only)"
codesign --force --deep --sign - -r='designated => identifier "com.cedarnotes.app"' "$APP"

echo ""
echo "Done. Next:"
echo "  1. Move CedarNotes.app to /Applications (or keep it here)"
echo "  2. Open it. macOS will ask for Screen Recording, Microphone, and"
echo "     Speech Recognition permissions; approve each one."
echo "  3. Optional, for 'who said what' speaker labels:"
echo "     bash CedarNotes.app/Contents/Resources/setup-diarization.sh"
