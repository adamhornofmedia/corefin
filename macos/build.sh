#!/bin/zsh
# Sestaví dist/Corefin.app. Stačí Command Line Tools, Xcode není potřeba.
#   ./build.sh          vydání      ./build.sh debug     rychlé sestavení pro vývoj
set -e
cd "$(dirname "$0")"
C=${1:-release}
swift build -c $C --product Corefin
BIN=$(swift build -c $C --show-bin-path)
A="dist/Corefin.app/Contents"
mkdir -p "$A/MacOS" "$A/Resources"
cp Info.plist "$A/"
rm -f "$A/MacOS/Corefin"   # přepsání na místě by shodilo běžící aplikaci
cp "$BIN/Corefin" "$A/MacOS/"
cp ../shared/*.json airplay-profile.json "$A/Resources/"
rm -rf "$A"/Resources/*.lproj(N); cp -R Resources/*.lproj "$A/Resources/"
rm -rf "$A/Resources/licence"; cp -R ../licence "$A/Resources/"; cp ../LICENSE "$A/Resources/licence/Corefin-MIT.txt"
if [[ ! -f "$A/Resources/Icon.icns" || icon.swift -nt "$A/Resources/Icon.icns" ]]; then
  T=$(mktemp -d)/Icon.iconset; mkdir "$T"
  swift icon.swift "$T"; iconutil -c icns "$T" -o "$A/Resources/Icon.icns"
fi
[[ $C == release ]] && strip -x "$A/MacOS/Corefin"
codesign --force --sign - "dist/Corefin.app"
echo "Hotovo: $PWD/dist/Corefin.app"
