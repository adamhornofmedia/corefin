#!/bin/zsh
# Bez Xcode kompilátor nenajde plugin maker pro testy spolehlivě, proto cesta napevno.
cd "$(dirname "$0")"
P="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
[[ -d $P ]] && exec swift test -Xswiftc -plugin-path -Xswiftc "$P" "$@"
exec swift test "$@"
