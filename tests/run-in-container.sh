#!/bin/sh
# Lint, Paketbau und Installationstest (tests/ci.sh) in einem frischen
# Container debian:$SUITE (Standard trixie; die CI setzt SUITE je
# unterstützter Debian-Version).
# Funktionstest mit mehreren Containern: tests/functional.sh
set -eu
SUITE=${SUITE:-trixie}
cd "$(dirname "$0")/.."
exec podman run --rm --cap-add NET_ADMIN -v "$PWD:/src:ro,z" "docker.io/library/debian:$SUITE" sh /src/tests/ci.sh /src
