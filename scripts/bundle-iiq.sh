#!/bin/bash
# The Mac beta ships the upstream arm64 CLI as a separate, sandbox-inheriting helper.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
vendor="$root/Vendor/dnglab"
resources="$1/Contents/Resources"
(cd "$vendor" && shasum -a 256 -c SHA256SUMS)
mkdir -p "$resources/bin" "$resources/licenses"
unzip -p "$vendor/dnglab-macos-arm64.zip" dnglab > "$resources/bin/dnglab"
chmod 755 "$resources/bin/dnglab"
codesign --force --sign - --timestamp=none "$resources/bin/dnglab"
cp "$vendor/source.tar.gz" "$resources/licenses/dnglab-0.8.0-source.tar.gz"
cp "$vendor/LICENSE" "$resources/licenses/dnglab-LGPL-2.1.txt"
