#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
timestamp=--timestamp=none
optimization=(-O -whole-module-optimization)
if [[ ${1:-} == --incremental ]]; then
    # Only the edit loop supplies an output map. Distribution and normal
    # builds always use whole-module optimization.
    # Swift assembles the layer graph once. These diagnostic builds
    # exercise that same compositor graph, never the release benchmark.
    optimization=(-Onone -incremental -j 4 -output-file-map "$2")
    shift 2
elif [[ ${1:-} == --distribution ]]; then
    # Developer ID distribution requires a trusted signing timestamp.
    timestamp=--timestamp
    umask 022
    shift
fi
if (( $# )); then echo "Usage: $0 [--distribution | --incremental output-map]" >&2; exit 2; fi
out="${BUILD_DIR:-.build}"
app="$out/Kage.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 644 Resources/Info.plist "$app/Contents/"
install -m 644 Resources/Kage.icns "$app/Contents/Resources/"
xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library "${optimization[@]}" Sources/*.swift -o "$app/Contents/MacOS/Kage"
codesign --force --sign 'Developer ID Application: SHINAPS, LIMITED LIABILITY COMPANY (33RSY8F4CU)' "$timestamp" --options runtime "$app"
codesign --verify --strict --verbose=2 "$app"
