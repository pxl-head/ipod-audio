#!/bin/bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
app=${1:-"$root/dist/iPod Audio.app"}
preview=${2:-"$root/dist/iPod Audio - Icon.png"}
icon=$(plutil -extract CFBundleIconFile raw -o - "$app/Contents/Info.plist" 2>/dev/null) || { printf 'FAIL: the Finder icon is not registered\n' >&2; exit 1; }
[[ $icon == iPodAudio.icns && -s "$app/Contents/Resources/$icon" ]] || { printf 'FAIL: missing bundled icon family\n' >&2; exit 1; }
for spec in "1024:$preview" "72:$app/Contents/Resources/MenuIcon.png"; do
  size=${spec%%:*}; png=${spec#*:}
  [[ -s $png ]] || { printf 'FAIL: missing %s\n' "$png" >&2; exit 1; }
  output=$(sips -g pixelWidth -g pixelHeight "$png")
  [[ $(printf '%s\n' "$output" | awk '$1 == "pixelWidth:" { print $2 }') == "$size" && $(printf '%s\n' "$output" | awk '$1 == "pixelHeight:" { print $2 }') == "$size" ]] || { printf 'FAIL: wrong icon dimensions: %s\n' "$output" >&2; exit 1; }
done
scratch=${IPOD_TEST_TMP:-"$HOME/.hermes/cache/scratch"}
mkdir -p "$scratch"
tmp=$(mktemp -d "$scratch/ipod-icon-test.XXXXXX")
trap 'rm -r "$tmp"' EXIT
iconutil -c iconset "$app/Contents/Resources/$icon" -o "$tmp/check.iconset"
[[ -s "$tmp/check.iconset/icon_16x16.png" && -s "$tmp/check.iconset/icon_512x512@2x.png" ]]
printf 'PASS: Finder icon registered, usable at 16 and 1024 px, preview and menu icon present\n'
