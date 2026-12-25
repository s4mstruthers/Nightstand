#!/bin/bash
# Prints the id of the newest available simulator whose name matches a pattern.
#   scripts/ios-simulator.sh 'iPhone 1[67] Pro \('
set -euo pipefail
xcrun simctl list devices available | grep -E "^ +$1" | tail -1 | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}'
