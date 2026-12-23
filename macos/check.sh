#!/bin/zsh
# Rychlé sestavení s čitelným výpisem chyb.
cd "$(dirname "$0")"; swift build "$@" 2>&1 | sed $'s/\x1b\\[[0-9;]*m//g' | grep -E '^/.*(error|warning: var)|^error|Build comp' | grep -v 'Command line' | sort -u | cut -c1-280 | head -40
