#!/usr/bin/env bash
# Re-encodes the promo's device recordings for the site. Run from the repository root.
set -euo pipefail
src=videos/promo/assets/clips/v4
out=site/public/assets/media
mkdir -p "$out"
for name in live home diff ctrl files stash todo impl asst usage loc tour; do
  in="$src/v4_$name.mp4"
  ffmpeg -v error -y -i "$in" -an -vf "scale=720:1600:flags=lanczos,fps=30" \
    -c:v libx264 -preset veryslow -crf 30 -profile:v high -pix_fmt yuv420p -movflags +faststart "$out/$name.mp4"
  ffmpeg -v error -y -i "$in" -frames:v 1 -vf "scale=720:1600:flags=lanczos" -c:v libwebp -quality 72 "$out/$name.webp"
done
ffmpeg -v error -y -i videos/promo/out/codex-pocket-promo-1080p-v4.mp4 -vf "scale=1280:720:flags=lanczos" \
  -c:v libx264 -preset slow -crf 27 -profile:v high -pix_fmt yuv420p -c:a aac -b:a 112k -movflags +faststart "$out/promo.mp4"
ffmpeg -v error -y -i videos/promo/out/poster-v4.png -vf "scale=1200:-2,crop=1200:630" -q:v 4 "$out/og.jpg"
ffmpeg -v error -y -i videos/promo/out/poster-v4.png -vf "scale=1280:720" -c:v libwebp -quality 78 "$out/promo.webp"
