#!/bin/bash

set -euo pipefail

IMAGE=go60-zmk-config-docker
REVISION="${1:-2b1c9e9c4118a63b7389c8b0da74b6c4e906c739}"

docker build -t "$IMAGE" .
docker run --rm \
  -v "$PWD:/config" \
  -v go60-zmk-src:/zmk \
  -v go60-build-cache:/build \
  -e UID="$(id -u)" -e GID="$(id -g)" -e REVISION="$REVISION" \
  "$IMAGE"
