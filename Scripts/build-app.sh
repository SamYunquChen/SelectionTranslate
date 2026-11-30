#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
build_options=(--configuration release "$@")
swift build "${build_options[@]}" --product SelectionTranslate
bin_dir=$(swift build "${build_options[@]}" --show-bin-path)

mkdir -p "$PWD/build"
staging=$(mktemp -d "$PWD/build/package.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/SelectionTranslate.app"
mkdir -p "$app/Contents/MacOS"
install -m 755 "$bin_dir/SelectionTranslate" "$app/Contents/MacOS/SelectionTranslate"
install -m 644 Support/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign "${SELECTION_TRANSLATE_SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
ditto "$app" "$PWD/build/SelectionTranslate.app"
printf '%s\n' "$PWD/build/SelectionTranslate.app"
