#!/bin/bash
# Stream BitChord's unified log from the booted Simulator: only subsystem com.music.bitchord.
#   scripts/logs.sh                   everything, info and up
#   scripts/logs.sh Playback          one category (a module name, see BitChordLogging)
#   scripts/logs.sh -l debug Automix  include debug lines
#   scripts/logs.sh -e                warnings and errors only
#   scripts/logs.sh -s 10m            show the last 10 minutes instead of streaming
set -euo pipefail

level=info mode=stream since=""
while getopts "l:es:" opt; do
  case $opt in
    l) level=$OPTARG ;;
    e) level=error ;;
    s) mode=show since=$OPTARG ;;
    *) echo "Usage: $0 [-l debug|info] [-e] [-s <duration>] [category]" >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))

predicate='subsystem == "com.music.bitchord"'
if [[ -n ${1:-} ]]; then
  if [[ ! $1 =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "Invalid category: $1" >&2
    exit 2
  fi
  predicate+=" AND category == \"$1\""
fi
[[ $level == error ]] && predicate+=' AND messageType >= 16' # 16 = error, 17 = fault

args=(--style compact --predicate "$predicate")
[[ $level == debug ]] && args+=(--debug)
[[ $level != error ]] && args+=(--info)

if [[ $mode == show ]]; then
  exec xcrun simctl spawn booted log show --last "$since" "${args[@]}"
fi
exec xcrun simctl spawn booted log stream "${args[@]}"
