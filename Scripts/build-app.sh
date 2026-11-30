#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
target="$(uname -m)-apple-macosx13.0"
cache="$PWD/.build/module-cache"
mkdir -p "$PWD/build" "$cache"
staging=$(mktemp -d "${TMPDIR:-/tmp}/selection-translate.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/SelectionTranslate.app"
mkdir -p "$app/Contents/MacOS"

swift_options=(-O -swift-version 5 -target "$target" -module-cache-path "$cache" -parse-as-library)
xcrun --sdk macosx swiftc "${swift_options[@]}" -emit-module -emit-library -static \
    -module-name TranslationCore -emit-module-path "$staging/TranslationCore.swiftmodule" \
    -o "$staging/libTranslationCore.a" Sources/TranslationCore/*.swift
xcrun --sdk macosx swiftc "${swift_options[@]}" -I "$staging" -L "$staging" -lTranslationCore \
    -o "$app/Contents/MacOS/SelectionTranslate" Sources/SelectionTranslate/*.swift

install -m 644 Support/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
signing_dir="$HOME/Library/Application Support/SelectionTranslate/Signing"
if [[ -z "${SELECTION_TRANSLATE_SIGN_IDENTITY:-}" && -e "$signing_dir" ]]; then
    keychain="$signing_dir/SelectionTranslate.keychain-db"
    identity=$(cat "$signing_dir/identity")
    if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
        printf 'Invalid SelectionTranslate signing identity.\n' >&2
        exit 1
    fi
    bundle_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")
    requirement="designated => identifier \"$bundle_id\" and certificate leaf = H\"$identity\""
    security unlock-keychain -p "$(cat "$signing_dir/password")" "$keychain"
    codesign --force --timestamp=none --keychain "$keychain" --sign "$identity" --requirements "=$requirement" "$app"
else
    codesign --force --sign "${SELECTION_TRANSLATE_SIGN_IDENTITY:--}" "$app"
fi
codesign --verify --strict "$app"
archive="$PWD/build/SelectionTranslate.zip"
ditto -c -k --keepParent --norsrc --noextattr "$app" "$staging/SelectionTranslate.zip"
mv -f "$staging/SelectionTranslate.zip" "$archive"
printf '%s\n' "$archive"
