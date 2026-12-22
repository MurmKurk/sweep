#!/bin/zsh
# Makes the film and the pictures of the README. The app draws them itself, without a window, with photos that exist only
# in code. Needs ffmpeg and the WebP tools (brew install ffmpeg webp).
# Usage: scripts/make-film.sh [film|pictures]    (nothing: both)
set -euo pipefail
cd "${0:A:h}/.."
WHAT=${1:-all}
OUT=build/film
mkdir -p "$OUT/frames" docs
swift build -c release --scratch-path .build/studio-release -Xswiftc -DSTUDIO
SWEEP=.build/studio-release/release/Sweep

if [[ $WHAT != pictures ]]; then
  "$SWEEP" --film "$OUT"
  ffmpeg -y -loglevel error -i "$OUT/film.mov" -i "$OUT/film.wav" -vf "scale=1600:-2:flags=lanczos,format=yuv420p" -c:v libx264 -preset slow -crf 24 \
    -color_primaries bt709 -color_trc bt709 -colorspace bt709 -c:a aac -b:a 128k -shortest -movflags +faststart docs/sweep.mp4
  # GitHub shows an animation in a README, but not a film.
  find "$OUT/frames" -name '*.png' -delete
  ffmpeg -y -loglevel error -i "$OUT/film.mov" -vf "fps=20,scale=880:-2:flags=lanczos" "$OUT/frames/%04d.png"
  img2webp -loop 0 -lossy -q 30 -m 4 -d 50 "$OUT"/frames/*.png -o docs/sweep.webp
fi

if [[ $WHAT != film ]]; then
  "$SWEEP" --docs "$OUT"
  for picture in "$OUT"/*.png; do cwebp -quiet -q 86 -resize 1600 0 "$picture" -o "docs/${${picture:t}:r}.webp"; done
fi
ls -l docs
