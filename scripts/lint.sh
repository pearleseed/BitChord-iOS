#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Limit discovery to first-party sources, including new files and the package manifest.
sources=(App BitChordKit/Package.swift BitChordKit/Sources BitChordKit/Tests)
case "${1:-}" in
  --format) xcrun swift-format format --in-place --parallel --recursive "${sources[@]}" ;;
  --audit)
    defaults=$(mktemp -t bitchord-lint)
    trap 'rm -f "$defaults"' EXIT
    printf '{}\n' > "$defaults"
    swiftlint lint --config "$defaults" --no-cache --strict --quiet "${sources[@]}"
    exit
    ;;
  "") ;;
  *) echo "Usage: $0 [--format|--audit]" >&2; exit 2 ;;
esac

xcrun swift-format lint --strict --parallel --recursive "${sources[@]}"
swiftlint lint --strict --quiet --no-cache --baseline .swiftlint-baseline.json
