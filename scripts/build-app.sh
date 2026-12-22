#!/bin/zsh
# Builds build/Sweep.app (release, Apple Silicon and Intel in one) and signs it.
# Signing: with an "Apple Development" certificate when the keychain has one, so macOS keeps the Photos permission
# from one build to the next. Without it: ad hoc, and macOS asks for Photos access again after every build.
# Usage: scripts/build-app.sh [--install]    (--install moves the old /Applications/Sweep.app to the Trash first)
set -euo pipefail
cd "${0:A:h}/.."

FLAGS=(-c release --arch arm64 --arch x86_64 --product Sweep -Xswiftc -Osize)
swift build "${FLAGS[@]}"
BIN=$(swift build "${FLAGS[@]}" --show-bin-path)/Sweep
lipo -info "$BIN"

APP=build/Sweep.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/"
strip -x "$APP/Contents/MacOS/Sweep" # local symbols only; keeps crash reports readable enough, saves space
cp Resources/Info.plist "$APP/Contents/"
cp Resources/Sweep.icns "$APP/Contents/Resources/"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(date +%y%m%d.%H%M)" "$APP/Contents/Info.plist"

IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep -o '"Apple Development: [^"]*"' | head -1 | tr -d '"' || true)
if [[ -n "$IDENTITY" ]]; then
  codesign --force --options runtime --timestamp=none --entitlements Resources/Sweep.entitlements --sign "$IDENTITY" "$APP"
  echo "Signed with $IDENTITY"
else
  codesign --force --entitlements Resources/Sweep.entitlements --sign - "$APP"
  echo "Signed ad hoc (no Apple Development certificate found)"
fi
codesign --verify --strict "$APP" && echo "Signature verified"
echo "Built $APP: $(du -sh "$APP" | cut -f1), version $(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist") build $(plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist")"

if [[ "${1:-}" == "--install" ]]; then
  if [[ -d /Applications/Sweep.app ]]; then
    if pgrep -x Sweep >/dev/null; then echo "NOTE Sweep is running; the new version starts next time it opens"; fi
    mv /Applications/Sweep.app ~/.Trash/"Sweep $(date +%H%M%S).app"
  fi
  cp -R "$APP" /Applications/
  echo "Installed /Applications/Sweep.app"
fi
