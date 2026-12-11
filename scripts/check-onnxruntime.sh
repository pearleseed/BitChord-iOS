#!/bin/bash
# Is the ONNX Runtime Swift package reachable again, and is it still the revision this project was
# built against? (docs/ONNX-RUNTIME.md)
#
#   scripts/check-onnxruntime.sh [git URL]
set -u
URL="${1:-https://github.com/microsoft/onnxruntime-swift-package-manager}"
TAG="1.24.2"
EXPECTED="b7fb7f7dea8a2469e6335d95a61b8f36d0dc83b2"

# No prompts: a repository that wants a login is reported, not waited on.
OUT=$(GIT_TERMINAL_PROMPT=0 git ls-remote --tags "$URL" "refs/tags/$TAG" "refs/tags/$TAG^{}" 2>&1)
STATUS=$?
if [ $STATUS -ne 0 ]; then
  echo "NOT REACHABLE: $URL"
  echo "$OUT" | sed 's/^/  /'
  exit 1
fi
if [ -z "$OUT" ]; then
  echo "REACHABLE, but tag $TAG is not there: $URL"
  exit 2
fi
# An annotated tag lists the commit on the peeled (^{}) line; a lightweight one on the plain line.
SHA=$(echo "$OUT" | awk '/\^\{\}$/ {print $1; found=1} END {if (!found) exit 1}' 2>/dev/null) \
  || SHA=$(echo "$OUT" | awk 'NR==1 {print $1}')
if [ "$SHA" = "$EXPECTED" ]; then
  echo "OK: $URL has $TAG at $SHA, the revision this project was built against."
  echo "Next: docs/ONNX-RUNTIME.md ('What to check before trusting a copy') for the binaries."
else
  echo "DIFFERENT: $URL has $TAG at $SHA, not $EXPECTED."
  echo "Do not link it until you have read the difference (docs/ONNX-RUNTIME.md)."
  exit 3
fi
