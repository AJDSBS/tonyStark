#!/bin/bash
# Downloads the photographs the macOS tests run the real hand tracker on, from Google's public MediaPipe
# asset bucket, and checks each against a pinned SHA-256. Nothing is committed to this repository.
# See Tests/FIXTURES.md for where they come from and under what terms.
set -euo pipefail
cd "$(dirname "$0")/.."
destination="${1:-vendor/fixtures}"
mkdir -p "$destination"
fetch() {
  local name="$1" hash="$2"
  if [ ! -f "$destination/$name" ]; then
    curl -fsSL --retry 3 "https://storage.googleapis.com/mediapipe-assets/$name" -o "$destination/$name"
  fi
  echo "$hash  $destination/$name" | shasum -a 256 -c -
}
fetch pointing_up.jpg ecf8ca2611d08fa25948a4fc10710af9120e88243a54da6356bacea17ff3e36e
fetch fist.jpg 43fa1cabf3f90d574accc9a56986e2ee48638ce59fc65af1846487f73bb2ef24
fetch right_hands.jpg 4b5134daa4cb60465535239535f9f74c2842aba3aa5fd30bf04ef5678f93d87f
fetch portrait.jpg a6f11efaa834706db23f275b6115058fa87fc7f14362681e6abe14e82749de3e
