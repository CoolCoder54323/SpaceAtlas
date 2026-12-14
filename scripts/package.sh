#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
# Use a neutral path for SwiftPM's absolute build-time bundle fallback.
scratch=$(mktemp -d /tmp/SpaceAtlas.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
swift build --configuration release --scratch-path "$scratch" -Xswiftc -debug-prefix-map -Xswiftc "$PWD=SpaceAtlas"
binary_dir=$(swift build --configuration release --scratch-path "$scratch" --show-bin-path)
output_dir=${SPACE_ATLAS_OUTPUT_DIR:-"$PWD/dist"}
mkdir -p "$output_dir"
stage=$(mktemp -d "$output_dir/.package.XXXXXXXX")
cleanup() {
    if [[ -d "$stage/previous.app" && ! -e "$output_dir/Space Atlas.app" ]]; then
        mv "$stage/previous.app" "$output_dir/Space Atlas.app" || return 1
    fi
    rm -rf -- "$stage" "$scratch"
}
trap cleanup EXIT

app="$stage/Space Atlas.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/AppIcon.iconset"
cp scripts/Info.plist "$app/Contents/Info.plist"
cp "$binary_dir/SpaceAtlas" "$app/Contents/MacOS/SpaceAtlas"
cp LICENSE "$app/Contents/Resources/LICENSE"
mkdir -p "$app/Contents/Resources/Sounds" "$app/Contents/Resources/Scenes"
cp Sources/SpaceAtlas/Resources/Sounds/*.wav "$app/Contents/Resources/Sounds/"
cp Sources/SpaceAtlas/Resources/StarryNight.png "$app/Contents/Resources/StarryNight.png"
cp Sources/SpaceAtlas/Resources/Scenes/*.jpg "$app/Contents/Resources/Scenes/"
cp Sources/SpaceAtlas/Resources/DialTransition.metallib "$app/Contents/Resources/DialTransition.metallib"

swift scripts/make-icon.swift "$stage/icon.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$stage/icon.png" --out "$stage/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -z "$retina" "$retina" "$stage/icon.png" --out "$stage/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
strip -S "$app/Contents/MacOS/SpaceAtlas"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
ditto -c -k --keepParent "$app" "$stage/SpaceAtlas-macOS.zip"
if [[ -e "$output_dir/Space Atlas.app" ]]; then
    existing_id=$(plutil -extract CFBundleIdentifier raw -o - "$output_dir/Space Atlas.app/Contents/Info.plist")
    if [[ "$existing_id" != "io.github.coolcoder54323.spaceatlas" ]]; then
        echo "Refusing to replace a different app in $output_dir" >&2
        exit 1
    fi
    mv "$output_dir/Space Atlas.app" "$stage/previous.app"
fi
mv "$app" "$output_dir/Space Atlas.app"
mv -f "$stage/SpaceAtlas-macOS.zip" "$output_dir/SpaceAtlas-macOS.zip"
printf 'Built %s\n' "$output_dir/Space Atlas.app" "$output_dir/SpaceAtlas-macOS.zip"
