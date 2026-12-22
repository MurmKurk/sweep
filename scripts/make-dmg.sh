#!/bin/zsh
# Packs build/Sweep.app into dist/Sweep-<version>.dmg for other people: the app and a shortcut to Applications to drag it onto.
# The copy inside is signed ad hoc: a development certificate puts your name in it, and another Mac blocks it just the same.
set -euo pipefail
cd "${0:A:h}/.."
APP=build/Sweep.app
[[ -d $APP ]] || { echo "Build first: scripts/build-app.sh"; exit 1; }
VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
STAGE=$(mktemp -d)
mkdir -p dist
cp -R "$APP" "$STAGE/"
codesign --force --entitlements Resources/Sweep.entitlements --sign - "$STAGE/Sweep.app"
ln -s /Applications "$STAGE/Applications"
OUT=dist/Sweep-$VERSION.dmg
rm -f "$OUT"
hdiutil create -volname "Sweep $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$OUT" >/dev/null
hdiutil verify "$OUT" >/dev/null && echo "DMG $OUT ($(ls -lh "$OUT" | awk '{print $5}')) verified"
