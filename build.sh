#!/bin/bash

set -euo pipefail

IMAGE=go60-zmk-config-docker
REVISION="${1:-a62d51892d7216581249b64719656824b1bca086}"

docker build -t "$IMAGE" .
docker run --rm \
  -v "$PWD:/config" \
  -v go60-zmk-src:/zmk \
  -v go60-build-cache:/build \
  -e UID="$(id -u)" -e GID="$(id -g)" -e REVISION="$REVISION" \
  "$IMAGE"
