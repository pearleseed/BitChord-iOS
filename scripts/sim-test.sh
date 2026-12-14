#!/bin/zsh
# Run tests on the "iPhone 16" simulator (BITCHORD_SIM_NAME picks another one, e.g. a second
# simulator kept for tests so the app on your everyday one isn't replaced). Extra arguments go to xcodebuild, e.g.
#   scripts/sim-test.sh -only-testing:BitChordTests
#   scripts/sim-test.sh -only-testing:LyricsTests/LrcParserTests
# Building happens in parallel with other checkouts; the simulator run itself is
# serialised through a lock file so concurrent checkouts don't fight over the device.
set -euo pipefail
# Parallel compile jobs are capped at 3 so the machine stays usable during a build (JOBS=n overrides).
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
cd "$(dirname "$0")/.."
DEST="platform=iOS Simulator,name=${BITCHORD_SIM_NAME:-iPhone 16}"
runner=()
# Opt in for repeated local runs. An explicit UDID pins the build, boot and test
# to one simulator, including when several runtimes have the same device name.
if [[ -n "${BITCHORD_WARM_SIM_UDID:-}" ]]; then
  DEST="platform=iOS Simulator,id=$BITCHORD_WARM_SIM_UDID"
  # Let lockf cover boot as well as testing. A failed boot must stop the run.
  runner=(/bin/zsh -fc 'xcrun simctl bootstatus "$BITCHORD_WARM_SIM_UDID" -b && exec "$@"' warm-sim)
fi
LOCK="${BITCHORD_SIM_LOCK:-${TMPDIR:-/tmp}/bitchord-sim.lock}"
xcodebuild build-for-testing -workspace BitChord.xcworkspace -scheme BitChord \
  -destination "$DEST" -derivedDataPath .derived -jobs "${JOBS:-3}" -quiet
lockf -t 3600 "$LOCK" "${runner[@]}" xcodebuild test-without-building -workspace BitChord.xcworkspace \
  -scheme BitChord -destination "$DEST" -derivedDataPath .derived -jobs "${JOBS:-3}" "$@"
