#!/bin/bash
# The ask UI tests (raveninkUITests/AskUITests) on a simulator against scripts/fake-orca.ts, which listens on 127.0.0.1 only.
#
#   mobile/ink/scripts/test-ask-ui.sh                      first iPad simulator
#   RAVEN_SIMULATOR="iPhone 17" mobile/ink/scripts/test-ask-ui.sh
#   ASK_SHOTS_DIR=/tmp/shots mobile/ink/scripts/test-ask-ui.sh      also saves a screenshot of every state
#
# The app is pointed at the fake with -RAVENINK_FAKE_ORCA (the tests pass it); a test run reaches no other host.
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
port="${ASK_FAKE_PORT:-8917}"
device="${RAVEN_SIMULATOR:-iPad Pro 11-inch (M5)}"
bun "$here/scripts/fake-orca.ts" --port "$port" --lifetime-ms 3600000 > /dev/null &
fake=$!
trap 'kill $fake 2>/dev/null' EXIT
sleep 1
only="-only-testing:raveninkUITests/AskUITests"
for argument in "$@"; do case "$argument" in -only-testing*) only="" ;; esac; done
TEST_RUNNER_RAVEN_ASK_FAKE_URL="http://127.0.0.1:$port" TEST_RUNNER_ASK_SHOTS_DIR="${ASK_SHOTS_DIR:-}" \
  xcodebuild test -project "$here/ravenink.xcodeproj" -scheme ravenink -derivedDataPath "$here/DerivedData" \
  -destination "platform=iOS Simulator,name=$device" $only "$@" 2>&1 | tee "${ASK_LOG:-/dev/null}" | grep -E "Test Case .* (passed|failed)|error:|Executed [0-9]+ tests|TEST|ASK-FRAMES|BUSY|busy|Testing failed"
