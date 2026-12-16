#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="${BUILD_DIR:-.build}"
mkdir -p "$out"
xcrun swiftc -swift-version 6 -O Sources/StreamStart.swift Sources/Coverage.swift Sources/BlankHold.swift Sources/BrightnessSlider.swift Tests/CoverageTests.swift -o "$out/CoverageTests"
codesign --force --sign 'Developer ID Application: SHINAPS, LIMITED LIABILITY COMPANY (33RSY8F4CU)' --timestamp=none --options runtime "$out/CoverageTests"
"$out/CoverageTests"
