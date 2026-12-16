#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="AutoSky"
BUILD_DIR="$ROOT_DIR/.build/release"
DEST="$ROOT_DIR/dist/AutoSky.app"
# All builds of this bundle must keep the same signing requirement.
PIN="$ROOT_DIR/.autosky-signing-identity"
if [[ -f "$PIN" ]]; then
    SIGN_IDENTITY="$(cat "$PIN")"
elif [[ -d "$DEST" ]]; then
    SIGN_IDENTITY="$(codesign -dr- "$DEST" 2>&1 | sed -n 's/.*certificate leaf = H"\([[:xdigit:]]*\)".*/\1/p')"
else
    SIGN_IDENTITY="${AUTOSKY_CODESIGN_IDENTITY:-}"
fi
if [[ ! "$SIGN_IDENTITY" =~ ^[[:xdigit:]]{40}$ ]] || ! security find-identity -v -p codesigning | grep -Fi "$SIGN_IDENTITY" >/dev/null; then
    echo "缺少原签名证书，已保留现有应用。首次安装请用 AUTOSKY_CODESIGN_IDENTITY 指定证书 SHA-1。" >&2
    exit 1
fi
if [[ -n "${AUTOSKY_CODESIGN_IDENTITY:-}" && "$AUTOSKY_CODESIGN_IDENTITY" != "$SIGN_IDENTITY" ]]; then
    echo "拒绝切换签名身份，以保留 macOS 授权。" >&2
    exit 1
fi
mkdir -p "$ROOT_DIR/dist"
STAGE="$(mktemp -d "$ROOT_DIR/dist/.build.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP_BUNDLE="$STAGE/AutoSky.app"

echo "🚀 Building ${APP_NAME} (release)..."
cd "$ROOT_DIR"
swift build -c release

echo "📦 Packaging ${APP_BUNDLE}..."
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
# A fixed speech marker for gateways that force server VAD in text sessions.
say -o "$STAGE/marker.aiff" "Look at the picture."
afconvert -f WAVE -d LEI16@16000 -c 1 "$STAGE/marker.aiff" "$APP_BUNDLE/Contents/Resources/marker.wav"

cp "$BUILD_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>AutoSky</string>
    <key>CFBundleIdentifier</key>
    <string>com.autosky.macos</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AutoSky</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>AutoSky 需要使用麦克风来接收你的自然语言语音指令。</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>AutoSky 需要语音识别权限将你的语音指令实时转为文字操作命令。</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>AutoSky 需要系统事件权限以辅助控制桌面应用程序。</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

codesign --force --identifier com.autosky.macos --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
REQ="identifier \"com.autosky.macos\" and certificate leaf = H\"$SIGN_IDENTITY\""
codesign --verify --strict --deep -R="$REQ" "$APP_BUNDLE"
if [[ -d "$DEST" ]]; then
    codesign --verify --strict -R="$REQ" "$DEST"
fi
if pgrep -x AutoSky >/dev/null; then
    echo "请先退出正在运行的 AutoSky。现有版本未更改。" >&2
    exit 1
fi
printf '%s\n' "$SIGN_IDENTITY" > "$PIN"
if [[ -d "$DEST" ]]; then mv "$DEST" "$STAGE/previous.app"; fi
if ! mv "$APP_BUNDLE" "$DEST"; then
    if [[ -d "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$DEST"; fi
    exit 1
fi
echo "✅ $DEST"
