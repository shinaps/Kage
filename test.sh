#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="${BUILD_DIR:-.build}"
mkdir -p "$out"
xcrun swiftc -swift-version 6 -O -target arm64-apple-macos27.0 Sources/AreaThreshold.swift Sources/DisplaySpace.swift Sources/EdgeRetreat.swift Sources/RectFocus.swift Sources/Shade.swift Sources/Session.swift Sources/BrightnessSlider.swift Tests/CoverageTests.swift -o "$out/CoverageTests"
codesign --force --sign 'Developer ID Application: SHINAPS, LIMITED LIABILITY COMPANY (33RSY8F4CU)' --timestamp=none --options runtime "$out/CoverageTests"
"$out/CoverageTests"
