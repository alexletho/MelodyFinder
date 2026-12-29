#!/bin/bash
# Builds the app and packs it into MelodyFinder-<version>.dmg: open it and drag the app onto Applications.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh --no-install
app="build/Melody Finder.app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Melody Finder.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "Melody Finder" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "MelodyFinder-$version.dmg"
echo "Made: $PWD/MelodyFinder-$version.dmg"
