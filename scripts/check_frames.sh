#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
src=Sources/AutoSky
swiftc "$src"/Core/{AccessibilityTreeService,RealtimeEndpoint,CommandRouter,LiveFramePump,LiveScreenStreamService,ScreenCaptureService}.swift "$src"/Agent/OmniRealtimeStreamClient.swift "$src"/Models/AgentAction.swift Tests/LiveFrameChecks.swift -o "$tmp/check"
python3 Tests/frame_loopback.py "$tmp/check"
