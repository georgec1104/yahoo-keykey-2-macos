#!/bin/bash
# Build App/AppIcon.icns from the source artwork App/AppIcon.png.
#
# App/AppIcon.png (512×512) is the source of truth. In this fork it is the fork's own artwork —
# a white "Y" on a black rounded square, drawn by tools/draw-icons.swift — rather than Yahoo's
# logo, which is a trademark this project has no licence to use.
# This script downsamples it to every standard iconset size with `sips` and assembles the
# icns with `iconutil`. Self-contained and reproducible: edit App/AppIcon.png and re-run.
#
# Requires: sips, iconutil (both ship with macOS).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/App/AppIcon.png"
WORK="$(mktemp -d)"
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
trap 'rm -rf "$WORK"' EXIT

if [ ! -f "$SRC" ]; then
  echo "ERROR: source artwork missing: $SRC" >&2
  exit 1
fi

echo "==> Rendering iconset PNGs from $SRC"
# Standard macOS iconset sizes. The source master is 512×512, so we downsample only
# (no upscaling) — matching the size set of the original Yahoo icon.
for base in 16 32 128 256 512; do
  sips -z "$base" "$base" "$SRC" --out "$ICONSET/icon_${base}x${base}.png" >/dev/null
done

echo "==> Assembling AppIcon.icns"
iconutil -c icns "$ICONSET" -o "$ROOT/App/AppIcon.icns"
echo "==> Done: $ROOT/App/AppIcon.icns"

# The input-source picker / menu show a per-input-mode icon referenced from
# Info.plist (tsInputMode*IconFileKey). Without it macOS draws a generic gray
# placeholder. The menu icon is the same white-Y-on-black artwork, drawn at
# its own pixel sizes as App/MenuIcon.png (16×16) and App/MenuIcon@2x.png
# (32×32) by tools/draw-icons.swift; they are only converted to TIFF here.
echo "==> Rendering input-mode TIFFs (YahooKeyKey.tiff + @2x)"
sips -s format tiff "$ROOT/App/MenuIcon.png" --out "$ROOT/App/YahooKeyKey.tiff" >/dev/null
sips -s format tiff "$ROOT/App/MenuIcon@2x.png" --out "$ROOT/App/YahooKeyKey@2x.tiff" >/dev/null
