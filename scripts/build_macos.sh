#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/macos_signing_identity.sh
signing_identity="$(select_macos_signing_identity "${INSTALL_DIR:-$HOME/Applications}/FieldHT.app" .build/macOS/FieldHT.app)"
configuration="${CONFIGURATION:-debug}"
scratch=".build/macos"
install=0
run=0
for argument in "$@"; do
    case "$argument" in
        --install) install=1 ;;
        --run) install=1; run=1 ;;
        *) printf 'Unknown option: %s\n' "$argument" >&2; exit 1 ;;
    esac
done
swift build --scratch-path "$scratch" -c "$configuration" --product FieldHTMac
binary_dir="$(swift build --scratch-path "$scratch" -c "$configuration" --show-bin-path)"
mkdir -p .build/macOS
stage="$(mktemp -d .build/macOS/.FieldHT.XXXXXX)"
install_stage=""
trap 'rm -rf "$stage"; if [[ -n "$install_stage" ]]; then rm -rf "$install_stage"; fi' EXIT
bundle="$stage/FieldHT.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources/Licenses/SBC"
cp "$binary_dir/FieldHTMac" "$bundle/Contents/MacOS/FieldHTMac"
cp macOS/Resources/Info.plist "$bundle/Contents/Info.plist"
cp ThirdParty/SBC/LICENSE ThirdParty/SBC/NOTICE "$bundle/Contents/Resources/Licenses/SBC/"
aprs_bundle="$(find "$binary_dir" -maxdepth 1 -type d -name '*_FieldHTAPRSUI.bundle' -print -quit)"
if [[ -z "$aprs_bundle" ]]; then
    printf 'The APRS symbol resource bundle is missing.\n' >&2
    exit 1
fi
ditto "$aprs_bundle" "$bundle/Contents/Resources/$(basename "$aprs_bundle")"
iconset="$scratch/FieldHT.iconset"
mkdir -p "$iconset"
icon_source="FieldHT/Assets.xcassets/AppIcon.appiconset/Icon-iOS-Default-1024x1024@1x.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$icon_source" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -z "$retina" "$retina" "$icon_source" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$bundle/Contents/Resources/FieldHT.icns"
codesign --force --sign "$signing_identity" --options runtime \
    --entitlements macOS/Resources/FieldHTMac.entitlements "$bundle"
codesign --verify --deep --strict "$bundle"
destination=".build/macOS/FieldHT.app"
if [[ -d "$destination" ]]; then mv "$destination" "$stage/Previous.app"; fi
if ! mv "$bundle" "$destination"; then
    if [[ -d "$stage/Previous.app" ]]; then mv "$stage/Previous.app" "$destination"; fi
    exit 1
fi
printf '\nBuilt %s/%s\n' "$PWD" "$destination"
if [[ "$install" == 1 ]]; then
    if pgrep -x FieldHTMac >/dev/null; then
        printf 'Quit FieldHT before installing the new build.\n' >&2; exit 1
    fi
    install_dir="${INSTALL_DIR:-$HOME/Applications}"
    mkdir -p "$install_dir"
    install_stage="$(mktemp -d "$install_dir/.FieldHT.XXXXXX")"
    ditto "$destination" "$install_stage/FieldHT.app"
    codesign --verify --deep --strict "$install_stage/FieldHT.app"
    if [[ -d "$install_dir/FieldHT.app" ]]; then mv "$install_dir/FieldHT.app" "$install_stage/Previous.app"; fi
    if ! mv "$install_stage/FieldHT.app" "$install_dir/FieldHT.app"; then
        if [[ -d "$install_stage/Previous.app" ]]; then mv "$install_stage/Previous.app" "$install_dir/FieldHT.app"; fi
        exit 1
    fi
    printf 'Installed %s/FieldHT.app\n' "$install_dir"
    if [[ "$run" == 1 ]]; then open "$install_dir/FieldHT.app"; fi
fi
