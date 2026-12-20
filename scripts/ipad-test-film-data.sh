#!/bin/bash
# Xcode embeds a separate SwiftPM bundle in the integration-test plug-in.
# Use the host's sealed data so tests exercise exactly the shipped loader.
set -euo pipefail
host="$(dirname "$TEST_HOST")"
dest="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Photons_PhotonsCore.bundle/FilmData"
[[ "$dest" == */PhotonsIPadTests.xctest/Photons_PhotonsCore.bundle/FilmData ]]
test -d "$dest"
test ! -L "$dest"
cp "$host/Photons_PhotonsCore.bundle/FilmData/PhotonsFilm.pfp" "$dest/"
rm -f "$dest"/*.film "$dest"/*.mtf
