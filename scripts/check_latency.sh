#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
src=Sources/AutoSky
swiftc -O "$src"/Core/{KeyName,InputController,AccessibilityTreeService,CommandRouter,LiveFramePump,ScreenCaptureService,LiveScreenStreamService,TrackingCapture,LocalTracker}.swift "$src"/Agent/{TaskRules,DeepSeekVision,TilePolicy}.swift "$src"/Models/AgentAction.swift Tests/ControlBench.swift -o "$tmp/check"
if [ "$#" = 0 ]; then set -- replay; fi
for mode in "$@"; do
  case "$mode" in
    replay|web|local|baseline|compact) echo "Testing $mode"; "$tmp/check" "$mode" ;;
    *) echo "Unknown benchmark mode" >&2; exit 2 ;;
  esac
done
