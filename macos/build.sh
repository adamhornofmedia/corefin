#!/bin/zsh
# Sestaví dist/Jellintosh.app. Stačí Command Line Tools, Xcode není potřeba.
#   ./build.sh          vydání      ./build.sh debug     rychlé sestavení pro vývoj
set -e
cd "$(dirname "$0")"
C=${1:-release}
swift build -c $C --product Jellintosh
BIN=$(swift build -c $C --show-bin-path)
A="dist/Jellintosh.app/Contents"
mkdir -p "$A/MacOS" "$A/Resources"
cp Info.plist "$A/"
rm -f "$A/MacOS/Jellintosh"   # přepsání na místě by shodilo běžící aplikaci
cp "$BIN/Jellintosh" "$A/MacOS/"
cp ../shared/*.json airplay-profile.json "$A/Resources/"
rm -rf "$A/Resources/licence"; cp -R ../licence "$A/Resources/"
if [[ ! -f "$A/Resources/Icon.icns" || icon.swift -nt "$A/Resources/Icon.icns" ]]; then
  T=$(mktemp -d)/Icon.iconset; mkdir "$T"
  swift icon.swift "$T"; iconutil -c icns "$T" -o "$A/Resources/Icon.icns"
fi
[[ $C == release ]] && strip -x "$A/MacOS/Jellintosh"
codesign --force --sign - "dist/Jellintosh.app"
echo "Hotovo: $PWD/dist/Jellintosh.app"
