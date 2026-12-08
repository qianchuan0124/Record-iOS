#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DESTINATION="${SIMULATOR_DESTINATION:-platform=iOS Simulator,name=iPhone 18 Pro}"

cd "$ROOT_DIR"
# Record-iOS.xcscheme TestAction includes Record-iOSTests and Record-iOSUITests.
xcodebuild test \
  -project Record-iOS.xcodeproj \
  -scheme Record-iOS \
  -destination "$DESTINATION" \
  -derivedDataPath /tmp/Record-iOS-derived
