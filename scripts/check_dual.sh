#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
src=Sources/AutoSky
swiftc -O "$src"/Core/{KeyName,InputController,AccessibilityTreeService,CommandRouter,LiveFramePump,ScreenCaptureService,LiveScreenStreamService,TrackingCapture,LocalTracker}.swift "$src"/Agent/{TaskRules,DeepSeekVision,TilePolicy}.swift "$src"/Models/AgentAction.swift Tests/DualChecks.swift -o "$tmp/check"
"$tmp/check" "$@"
