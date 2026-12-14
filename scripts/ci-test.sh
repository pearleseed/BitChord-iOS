#!/bin/bash
# Each Actions step runs one stage. Record failures as well as successes.
set -euo pipefail
: "${RUNNER_TEMP:?}"
stage=$1
start=$(date +%s)
record() {
  printf '%s %s %s %s\n' "$stage" "$start" "$(date +%s)" "$1" >> "$RUNNER_TEMP/stages.txt"
}
trap 'record "$?"' EXIT

has_output() {
  system_profiler SPAudioDataType | grep "Default Output Device: Yes" >/dev/null
}

case "$stage" in
  build)
    # shellcheck disable=SC2086 # XCB_FLAGS is a fixed list of workflow flags.
    xcodebuild build-for-testing $XCB_FLAGS \
      -destination "generic/platform=iOS Simulator" \
      -derivedDataPath .derived-ci -clonedSourcePackagesDirPath .spm \
      -jobs "$(sysctl -n hw.ncpu)" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
      | xcbeautify --quiet --is-ci
    ;;
  boot)
    version=$(xcrun --sdk iphonesimulator --show-sdk-version)
    runtime="com.apple.CoreSimulator.SimRuntime.iOS-${version//./-}"
    udid=$(xcrun simctl create "$SIM_NAME" com.apple.CoreSimulator.SimDeviceType.iPhone-16 "$runtime")
    echo "SIM_UDID=$udid" >> "$GITHUB_ENV"
    xcrun simctl boot "$udid"
    ;;
  audio)
    if has_output; then
      echo "output device present"
    else
      record 0
      stage=fallback
      start=$(date +%s)
      brew install --quiet blackhole-2ch switchaudio-osx
      sudo killall coreaudiod
      sleep 3
      SwitchAudioSource -t output -s "BlackHole 2ch" || true
      if ! has_output; then
        echo "No default audio output after BlackHole setup" >&2
        exit 1
      fi
    fi
    ;;
  ready)
    xcrun simctl bootstatus "$SIM_UDID" -b >/dev/null
    ;;
  test)
    shopt -s nullglob
    plans=(.derived-ci/Build/Products/BitChord_BitChord_*.xctestrun)
    if [[ ${#plans[@]} -ne 1 ]]; then
      echo "Expected exactly one BitChord test plan, found ${#plans[@]}" >&2
      exit 1
    fi
    xcodebuild test-without-building -xctestrun "${plans[0]}" \
      -destination "id=$SIM_UDID" \
      -resultBundlePath "$RUNNER_TEMP/BitChord.xcresult" \
      -test-timeouts-enabled YES -default-test-execution-time-allowance 60 \
      -maximum-test-execution-time-allowance 180 \
      -retry-tests-on-failure -test-iterations 2 \
      -collect-test-diagnostics never \
      | tee "$RUNNER_TEMP/xctest.log" | xcbeautify --is-ci --renderer github-actions
    ;;
  *) echo "Unknown stage: $stage" >&2; exit 2 ;;
esac
