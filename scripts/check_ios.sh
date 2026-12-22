#!/usr/bin/env bash
# The iOS checks: the example app's iOS build (it uses both packages, so both SwiftPM targets) and
# the XCTests of both wrapper-test packages on a simulator. macOS with Xcode only.
#
#   scripts/check_ios.sh [--no-xctest]
#
# Uses the `flutter` on PATH: the floor, `PATH=~/fvm/versions/3.50.0/bin:$PATH scripts/check_ios.sh`
# (on the floor the committed lock file must resolve as it is: --enforce-lockfile).
# SIMULATOR_UDID picks the simulator; default: the first available iPhone.
#
# CI's `ios` job runs this on pushes to main only. A PR skips it (hosted macOS runners are scarce),
# so it is run on a Mac BEFORE the PR is opened, and a failure is fixed first (.github/CI.md, "iOS").
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
xctest=1
case "${1:-}" in
  '') ;;
  --no-xctest) xctest=0 ;;
  *) echo "usage: $0 [--no-xctest]" >&2; exit 2 ;;
esac

if [ "$(uname -s)" != Darwin ]; then
  echo "::error::the iOS checks need macOS with Xcode" >&2
  exit 1
fi
cd "$root"

# Flutter 3.50's SwiftPM support copies the plugin root into build/ios/SourcePackages with rsync,
# excluding only /example/, so at the repo root build/ nests into itself (it reached 145 GB).
trap 'rm -rf "$root/build/ios"' EXIT

xcodebuild -version
flutter --version | head -1
floor="$(jq -r .flutter.min native-versions.json)"
version="$(flutter --version --machine | jq -r .frameworkVersion)"

# The plugin is SwiftPM-only (Bugsee publishes no pod).
flutter config --enable-swift-package-manager > /dev/null
if [ "$version" = "$floor" ]; then
  flutter pub get --enforce-lockfile
else
  flutter pub get
fi

# The example app uses BOTH packages, so this builds the feedback add-on (SwiftUI, from
# feedback-spm) into an iOS app next to the core.
(cd example && flutter build ios --debug --no-codesign)

if [ "$xctest" = 1 ]; then
  # XCTest of the Objective-C wrapper targets, in the test-only packages whose Sources are
  # symlinks to the shipped code; independent of Flutter.
  udid="${SIMULATOR_UDID:-$(xcrun simctl list devices available -j | jq -r '[.devices | to_entries[] | select(.key | test("SimRuntime\\.iOS")) | .value[] | select(.name | startswith("iPhone"))][0].udid // empty')}"
  if [ -z "$udid" ]; then
    echo "::error::no available iPhone simulator" >&2
    xcrun simctl list devices available
    exit 1
  fi
  echo "simulator: $udid"
  (cd ios/wrapper_tests &&
    xcodebuild test -scheme bugsee_flutter_wrapper_tests -destination "platform=iOS Simulator,id=$udid")
  (cd packages/bugsee_flutter_feedback/ios/feedback_wrapper_tests &&
    xcodebuild test -scheme bugsee_flutter_feedback_wrapper_tests -destination "platform=iOS Simulator,id=$udid")
fi

dirty=''
git diff --quiet HEAD || dirty=' (plus uncommitted changes)'
echo "iOS checks passed on $(git rev-parse --short HEAD)$dirty, Flutter $version$([ "$xctest" = 1 ] || echo ', XCTest skipped')"
