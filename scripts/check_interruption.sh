#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc Sources/AutoSky/Core/{KeyName,InputController,LiveActionQueue,RealtimeEndpoint}.swift Tests/InterruptionChecks.swift -o "$tmp/check"
"$tmp/check"
