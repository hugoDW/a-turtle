#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/AppIcon.iconset .build/modules
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
target="$(uname -m)-apple-macosx14.0"
name="$(plutil -extract CFBundleExecutable raw Info.plist)"
swiftc -target "$target" Sources/Pixel.swift Tools/Icon.swift -o .build/icon
.build/icon
iconutil --convert icns .build/AppIcon.iconset -o ".build/$name.icns"
swiftc -O -whole-module-optimization -target "$target" Sources/*.swift -o ".build/$name"
# Sign before copying the app into a directory managed by Finder or a file provider.
stage="$(mktemp -d "${TMPDIR:-/tmp}/turtle.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
bundle="$stage/$name.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
cp -X Info.plist "$bundle/"
cp -X ".build/$name.icns" "$bundle/Resources/"
install -m 755 ".build/$name" "$bundle/MacOS/$name"
codesign --force --sign - --options runtime --timestamp=none "$stage/$name.app"
codesign --verify --strict "$stage/$name.app"
ditto "$stage/$name.app" "$name.app"
codesign --verify "$name.app"
echo "Built $PWD/$name.app"
