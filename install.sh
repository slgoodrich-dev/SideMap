#!/bin/sh
# Copies SideMap into the WoW Forever client. Run it any time, then /reload in game.
set -e
src=$(cd "$(dirname "$0")" && pwd)
addons="/d/World of Warcraft/_forever_/Interface/AddOns"

# The strip test's probe draws in the same corner; this addon replaces it.
rm -rf "$addons/SideMapProbe"
# Copied, not moved: Windows will not move a folder that a running shell or script is sitting in.
# The * skips .git and other dot entries. The old copy goes first, so files deleted here do not linger there.
rm -rf "$addons/SideMap"
mkdir -p "$addons/SideMap"
cp -r "$src"/* "$addons/SideMap/"
