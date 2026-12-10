#!/bin/bash
# Run only on disposable Apple Silicon CI; no prompts acknowledged and no TCC writes.
# Finder Replace is modeled by moving the old bundle aside and copying the exact
# packaged candidate to the same path. This does not verify the Finder UI itself.
set -euo pipefail
APP="$PWD/CedarNotes.app"
BIN=Contents/MacOS/CedarNotes
PLIST=Contents/Info.plist
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
REPO=https://github.com/philwill801/cedarnotes/releases/download
mkdir -p "$WORK/installed" "$WORK/old12" "$WORK/old13" "$WORK/clean"
for version in 1.1.2 1.1.3; do
  curl -fsSL -o "$WORK/$version.zip" "$REPO/v$version/cedarnotes-v$version.zip"
done
ditto -x -k "$WORK/1.1.2.zip" "$WORK/old12"
ditto -x -k "$WORK/1.1.3.zip" "$WORK/old13"
ditto -c -k --keepParent "$APP" "$WORK/candidate.zip"
TARGET="$WORK/installed/CedarNotes.app"
ditto "$WORK/old12/CedarNotes.app" "$TARGET"
# Exercise the released v1.1.2 helper; its test hook suppresses live resets and reopening.
"$WORK/old12/CedarNotes.app/$BIN" --updater-install-test "$WORK/1.1.3.zip" "$TARGET"
DEFINITION=$(codesign -d -r- "$TARGET" 2>&1)
if grep -Fxq 'designated => identifier "com.cedarnotes.app"' <<< "$DEFINITION"; then
  echo 'FAIL: legacy update did not reproduce the stripped signing requirement'
  exit 1
fi
printf '%s\n' 'PASS: released 1.1.2 helper stripped packaged 1.1.3 requirement (TCC suppressed)'
"$TARGET/$BIN" --selftest tests/ImporterTests/fixtures --selftest-work "$WORK/seed"
export CEDARNOTES_DB_DIR="$WORK/seed/db"
mkdir -p "$CEDARNOTES_DB_DIR/audio"
printf '%s' 'synthetic recording marker' > "$CEDARNOTES_DB_DIR/audio/migration-fixture.wav"
defaults write com.cedarnotes.app askBeforeRecording -bool false
defaults write com.cedarnotes.app autoDetect -bool false
# Model Finder Replace at the original path. Reopen the app to read and verify its existing data.
mv "$TARGET" "$WORK/archived-old.app"
ditto -x -k "$WORK/candidate.zip" "$WORK/installed"
codesign --verify --deep --strict "$TARGET"
cmp "$APP/$BIN" "$TARGET/$BIN"
"$TARGET/$BIN" --migration-data-check
# Verify a clean extraction and executable launch with the same release-format archive.
ditto -x -k "$WORK/candidate.zip" "$WORK/clean"
CLEAN="$WORK/clean/CedarNotes.app"
codesign --verify --deep --strict "$CLEAN"
"$CLEAN/$BIN" --updater-test
# Testing the actual corrected updater requires two versions. Build the second
# package by bumping just the release metadata and re-signing the test fixture;
# the executable code is identical, while the bundle signature hash changes.
mkdir -p "$WORK/next"
NEXT="$WORK/next/CedarNotes.app"
ditto "$APP" "$NEXT"
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 1.1.5' "$NEXT/$PLIST"
codesign --force --deep --sign - -r='designated => identifier "com.cedarnotes.app"' "$NEXT"
OLD_HASH=$(codesign -dv "$TARGET" 2>&1 | sed -n 's/^CDHash=//p')
NEW_HASH=$(codesign -dv "$NEXT" 2>&1 | sed -n 's/^CDHash=//p')
test -n "$OLD_HASH"; test -n "$NEW_HASH"; test "$OLD_HASH" != "$NEW_HASH"
ditto -c -k --keepParent "$NEXT" "$WORK/next.zip"
"$TARGET/$BIN" --updater-install-test "$WORK/next.zip" "$TARGET"
cmp "$NEXT/Contents/_CodeSignature/CodeResources" "$TARGET/Contents/_CodeSignature/CodeResources"
"$TARGET/$BIN" --migration-data-check
printf '%s\n' 'PASS: corrected 1.1.4 -> test 1.1.5 preserves signing requirement and fixture data (not a TCC grant test)'
