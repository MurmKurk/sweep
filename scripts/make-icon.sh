#!/bin/zsh
# Makes Resources/Sweep.icns and docs/icon.webp. The app draws its own icon, on the stage where the photos tear.
# Only needed after a change in Sources/Sweep/Studio/Emblem.swift. Needs cwebp (brew install webp).
# Usage: scripts/make-icon.sh
set -euo pipefail
cd "${0:A:h}/.."
OUT=build/icon
mkdir -p "$OUT" docs
swift build -c release --scratch-path .build/studio-release -Xswiftc -DSTUDIO
.build/studio-release/release/Sweep --icon "$OUT"
iconutil -c icns "$OUT/Sweep.iconset" -o Resources/Sweep.icns
cwebp -quiet -q 90 -alpha_q 100 -resize 512 0 "$OUT/icon.png" -o docs/icon.webp
ls -l Resources/Sweep.icns docs/icon.webp
