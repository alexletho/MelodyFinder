#!/bin/bash
# Builds "Melody Finder.app". Needs Xcode. Usage: ./build.sh [folder to install into, default ~/Applications]
# ./build.sh --no-install only builds it into build/.
set -euo pipefail
cd "$(dirname "$0")"
target="${1:-$HOME/Applications}"
# GitHub takes no files over 100 MB, so the Demucs network is stored in parts.
weights="Resources/Demucs.mlpackage/Data/com.apple.CoreML/weights/weight.bin"
sum=cc4aa08ff106482edacc487bc772dbd2a04ee33ca493727daf67d35d87ca0757
if ! echo "$sum  $weights" | shasum -a 256 -c - >/dev/null 2>&1; then
  mkdir -p "$(dirname "$weights")"
  cat Resources/Demucs-weights/weight.bin.gz.* | gunzip > "$weights"
  echo "$sum  $weights" | shasum -a 256 -c - >/dev/null || { echo "The Demucs network is damaged. Clone the project again."; exit 1; }
fi
swift build -c release --product MelodyFinder
app="build/Melody Finder.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/MelodyFinder" "$app/Contents/MacOS/MelodyFinder"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp LICENSES.md "$app/Contents/Resources/"
for m in BasicPitch Demucs; do
  xcrun coremlcompiler compile "Resources/$m.mlpackage" "$app/Contents/Resources" >/dev/null
done
rm -rf build/icon.iconset; mkdir -p build/icon.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/icon.png --out "build/icon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/icon.png --out "build/icon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns build/icon.iconset -o "$app/Contents/Resources/icon.icns"
codesign --force --sign - "$app"
if [ "$target" = "--no-install" ]; then echo "Built: $PWD/$app"; exit 0; fi
mkdir -p "$target"
rm -rf "$target/Melody Finder.app"
cp -R "$app" "$target/"
echo "Installed: $target/Melody Finder.app"
