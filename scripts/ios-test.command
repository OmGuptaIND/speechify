#!/bin/zsh
# Build the iPhone app for testing and run its XCTest bundle by injecting it into the app
# on a simulator. Xcode's test manager cannot attach to simulators on this machine
# (the host stays suspended at _dyld_start), so this uses libXCTestBundleInject instead.
set -euo pipefail
cd "$(dirname "$0")/.."
DERIVED="${IOS_DERIVED:-.data/ios-build-tests}"
DEVICE_NAME="${IOS_TEST_DEVICE:-Speechify test iPhone 16}"
RUNTIME="${IOS_TEST_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-18-0}"
UDID=$(xcrun simctl list devices | grep "$DEVICE_NAME (" | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/' | head -1)
if [ -z "$UDID" ]; then UDID=$(xcrun simctl create "$DEVICE_NAME" "iPhone 16" "$RUNTIME"); fi
xcodebuild -project ios/SpeechifyPhone.xcodeproj -scheme SpeechifyPhone -destination "id=$UDID" \
  -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO build-for-testing | grep -E "error:|BUILD" || true
APP="$PWD/$DERIVED/Build/Products/Debug-iphonesimulator/SpeechifyPhone.app"
[ -d "$APP/PlugIns/SpeechifyPhoneTests.xctest" ] || { echo "test bundle missing"; exit 1; }
PLAT="$(xcode-select -p)/Platforms/iPhoneSimulator.platform/Developer"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP"
OUT=$(mktemp)
SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$PLAT/usr/lib/libXCTestBundleInject.dylib" \
SIMCTL_CHILD_DYLD_FRAMEWORK_PATH="$PLAT/Library/Frameworks" \
SIMCTL_CHILD_DYLD_LIBRARY_PATH="$PLAT/usr/lib" \
SIMCTL_CHILD_XCInjectBundleInto="$APP/SpeechifyPhone" \
SIMCTL_CHILD_XCInjectBundle="$APP/PlugIns/SpeechifyPhoneTests.xctest" \
timeout 300 xcrun simctl launch --console-pty "$UDID" com.speechify.local.phone 2>&1 | tee "$OUT" | grep -E "Test Suite 'All tests'|Test Case .* (failed|passed)|error:|Executed" || true
grep -q "Test Suite 'All tests' passed" "$OUT"
