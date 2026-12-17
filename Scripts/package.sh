#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -j 2 -c release --product IntentStudio
bin="$(swift build -c release --show-bin-path)/IntentStudio"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Scripts/Info.plist)"
stage="$(mktemp -d "$PWD/.build/assembly.XXXXXXXX")"
cleanup() {
  if [[ -e "$stage/previous.app" && ! -e "dist/Intent Studio.app" ]]; then
    mv "$stage/previous.app" "dist/Intent Studio.app"
  fi
  rm -rf -- "$stage"
}
trap cleanup EXIT
app="$stage/Intent Studio.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/Studio.iconset" dist
install -m 755 "$bin" "$app/Contents/MacOS/IntentStudio"
install -m 644 Scripts/Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources/ThirdParty/MarkdownEngine"
for notice in LICENSE NOTICE UPSTREAM.md; do
  install -m 644 "Vendor/MarkdownEngine/$notice" "$app/Contents/Resources/ThirdParty/MarkdownEngine/$notice"
done
plutil -lint "$app/Contents/Info.plist"
xcrun --sdk macosx swift Scripts/Icon.swift "$stage/Studio.iconset"
iconutil --convert icns --output "$app/Contents/Resources/Studio.icns" "$stage/Studio.iconset"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"
name="IntentStudio-$version-$(uname -m)"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/$name.zip"
# Publishing never merges two app bundles, even on a repeated build.
if [[ -e "dist/Intent Studio.app" ]]; then
  mv "dist/Intent Studio.app" "$stage/previous.app"
fi
mv "$app" "dist/Intent Studio.app"
mv "$stage/$name.zip" "dist/$name.zip"
(cd dist && shasum -a 256 "$name.zip" | tee "$name.sha256")
printf 'Ready: %s/dist/Intent Studio.app\n' "$PWD"
