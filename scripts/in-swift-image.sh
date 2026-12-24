#!/usr/bin/env bash
# Runs a command in the Swift image that CI uses on Linux, with this repository as its
# working folder. Needs Docker, on Linux or a Mac.
#
#   scripts/in-swift-image.sh swift test
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "$#" = 0 ]; then
  echo "usage: scripts/in-swift-image.sh <command> [argument...]" >&2
  exit 2
fi
pinned='^FROM (swift:[a-z0-9.-]+@sha256:[0-9a-f]{64})$'
from=$(grep -i '^[[:space:]]*from[[:space:]]' .github/swift/Dockerfile || true)
# One line, with a digest: a tag alone could change what CI runs without a pull request.
if ! [[ "$from" =~ $pinned ]]; then
  echo "::error::.github/swift/Dockerfile must have one FROM line, with a swift tag and its digest." >&2
  exit 1
fi
image=${BASH_REMATCH[1]}
# The registry fails now and then, and CI can't pass without this image.
for wait in 5 20 0; do
  if docker image inspect "$image" > /dev/null 2>&1 || docker pull --quiet "$image" >&2; then break; fi
  if [ "$wait" = 0 ]; then exit 1; fi
  echo "Trying again in $wait seconds." >&2
  sleep "$wait"
done
# As the user who runs this, so that .build stays theirs. At the same path as outside: .build
# holds full paths, and Swift outside the image could not use it otherwise.
exec docker run --rm --user "$(id -u):$(id -g)" --env HOME=/tmp --volume "$PWD:$PWD" --workdir "$PWD" \
  "$image" "$@"
