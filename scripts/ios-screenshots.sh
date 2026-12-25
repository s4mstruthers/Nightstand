#!/bin/bash
# Takes a screenshot of each page of the iPhone and iPad app, with a library of invented books.
#   scripts/ios-screenshots.sh <Nightstand.app built for the simulator> <output folder> <simulator id>...
set -euo pipefail
cd "$(dirname "$0")/.."
APP="$1"; OUT="$2"; shift 2
ID=io.github.s4mstruthers.Nightstand
mkdir -p "$OUT"

for device in "$@"; do
  xcrun simctl bootstatus "$device" -b > /dev/null
  name="$(xcrun simctl list devices | grep "$device" | sed -E 's/^ +//; s/ \(.*//; s/ /-/g')"
  library="$(mktemp -d)"
  python3 scripts/make-sample-library.py "$library"
  xcrun simctl install "$device" "$APP"
  # Settings given as launch arguments override the saved ones for that launch.
  shoot() {
    local file="$1"; shift
    SIMCTL_CHILD_NIGHTSTAND_LIBRARY="$library" xcrun simctl launch --terminate-running-process "$device" "$ID" "$@" > /dev/null
    sleep "${WAIT:-5}"
    xcrun simctl io "$device" screenshot "$OUT/$name-$file.png" 2> /dev/null
  }
  for page in home library discover settings; do shoot "$page" -page "$page"; done
  # "The Drowned Bell", whose id the sample library always gives it.
  book="$(python3 -c 'import uuid; print(str(uuid.uuid5(uuid.NAMESPACE_URL, "The Drowned Bell")).upper())')"
  WAIT=12 shoot book -page library -openBook "$book"
  # The simulator's first web page is slow to appear.
  WAIT=25 shoot reader -page library -openBook "$book" -openReader YES
  WAIT=10 shoot reader-appearance -page library -openBook "$book" -openReader YES -readerSheet appearance
  WAIT=10 shoot reader-contents -page library -openBook "$book" -openReader YES -readerSheet navigator
  xcrun simctl ui "$device" appearance dark
  shoot home-dark -page home
  xcrun simctl shutdown "$device"
done
ls -l "$OUT"
