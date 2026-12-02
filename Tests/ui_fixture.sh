#!/bin/bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
app="$root/dist/iPod Audio.app"
qa=${IPOD_TEST_TMP:-"$HOME/.hermes/cache/scratch"}/ipod-audio-ui
case ${1:-} in
  launch)
    [[ -x "$app/Contents/MacOS/iPodAudio" ]] || { printf 'FAIL: executable app missing\n' >&2; exit 1; }
    mkdir -p "$qa"
    fixture=$(mktemp -d "$qa/run.XXXXXX")
    ffmpeg -v error -f lavfi -i 'sine=r=44100:d=1' -ac 2 -c:a flac -metadata 'title=Проверка приложения' "$fixture/Проверка.flac"
    ffmpeg -v error -f lavfi -i 'sine=r=48000:d=1' -ac 1 -c:a pcm_s16le "$fixture/Другой трек.wav"
    printf '%s\n' "$fixture"
    open -g -a "$app" "$fixture/Проверка.flac" "$fixture/Другой трек.wav"
    ;;
  verify)
    fixture=${2:?pass the fixture path from launch}
    for name in 'Проверка' 'Другой трек'; do
      file="$fixture/iPod Audio/$name.m4a"
      [[ -f "$file" ]] || { printf 'FAIL: missing output: %s\n' "$file" >&2; exit 1; }
      actual=$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name,sample_rate,channels,bits_per_raw_sample -of csv=p=0 "$file")
      [[ $actual == 'alac,44100,2,16' ]] || { printf 'FAIL: wrong output: %s\n' "$actual" >&2; exit 1; }
      printf 'PASS UI output: %s → %s\n' "$name" "$actual"
    done
    ;;
  *) printf 'Usage: bash Tests/ui_fixture.sh launch | verify PATH\n' >&2; exit 2 ;;
esac
