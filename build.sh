#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
mode=${1:-build}
case "$mode" in
  test)
    scratch=${IPOD_TEST_TMP:-"$HOME/.hermes/cache/scratch"}
    mkdir -p "$scratch"
    tmp=$(mktemp -d "$scratch/ipod-audio-build.XXXXXX")
    trap 'rm -r "$tmp"' EXIT
    xcrun swiftc -swift-version 6 Sources/AudioCore.swift Tests/main.swift -o "$tmp/CoreTests"
    IPOD_TEST_TMP="$scratch" "$tmp/CoreTests"
    ;;
  build)
    mkdir -p dist
    tmp=$(mktemp -d "$PWD/dist/.build.XXXXXX")
    trap 'rm -r "$tmp"' EXIT
    product="$tmp/iPod Audio.app"
    resources="$product/Contents/Resources"
    mkdir -p "$product/Contents/MacOS" "$resources"
    plutil -lint Info.plist
    cp Info.plist "$product/Contents/Info.plist"
    xcrun swift Resources/RenderIcon.swift "$tmp/iPodAudio.iconset" "$tmp/iPod Audio - Icon.png" "$resources/MenuIcon.png"
    iconutil -c icns "$tmp/iPodAudio.iconset" -o "$resources/iPodAudio.icns"
    bash Tests/check_icon.sh "$product" "$tmp/iPod Audio - Icon.png"
    archs=${MACOS_ARCHS:-$(uname -m)}
    binaries=()
    for arch in $archs; do
      case "$arch" in arm64|x86_64) ;; *) printf 'Unsupported architecture: %s\n' "$arch" >&2; exit 2;; esac
      binary="$tmp/iPodAudio-$arch"
      xcrun swiftc -swift-version 6 -O -target "$arch-apple-macosx13.0" -framework AppKit Sources/AudioCore.swift Sources/App.swift -o "$binary"
      binaries+=("$binary")
    done
    xcrun lipo -create "${binaries[@]}" -output "$product/Contents/MacOS/iPodAudio"
    codesign -s - "$product"
    codesign --verify --strict "$product"
    ditto -c -k --keepParent "$product" "$tmp/iPod Audio.zip"
    # ditto overwrites project-owned build products only.
    ditto "$product" "dist/iPod Audio.app"
    mv -f -- "$tmp/iPod Audio.zip" "dist/iPod Audio.zip"
    mv -f -- "$tmp/iPod Audio - Icon.png" "dist/iPod Audio - Icon.png"
    codesign --verify --strict "dist/iPod Audio.app"
    printf 'Built %s/dist/iPod Audio.app\n' "$PWD"
    ;;
  *) printf 'Usage: bash build.sh [build|test]\n' >&2; exit 2 ;;
esac
