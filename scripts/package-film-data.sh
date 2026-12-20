#!/bin/bash
# macOS host tool, including when the build destination is an iPad.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
unset SDKROOT MACOSX_DEPLOYMENT_TARGET IPHONEOS_DEPLOYMENT_TARGET SWIFT_EXEC
xcrun --sdk macosx swiftc -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    "$root/Sources/PhotonsCore/FilmStock.swift" "$root/Sources/PhotonsCore/FilmResourcePack.swift" "$root/scripts/film-pack/main.swift" -o "$tmp/film-pack"
case "$1" in
    seal-inputs|restore-inputs|verify-inputs)
        umask 077  # Only private build inputs and the build key are owner-only.
        "$tmp/film-pack" "$1" "$root/Resources/FilmVault" "$root/Sources/PhotonsCore/FilmData" ;;
    beta|verify)
        umask 022  # The installed app can run under a different user than the installer.
        "$tmp/film-pack" "$1" "$2" "$root/Sources/PhotonsCore/FilmData" ;;
    *) echo "Expected seal-inputs, restore-inputs, verify-inputs, beta APP or verify APP" >&2; exit 1 ;;
esac
