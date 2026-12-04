#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR"

echo "==> 正在编译 Keep Capture (目标系统: macOS 14.0+ arm64)..."
rm -rf build/KeepCapture.app
mkdir -p build/KeepCapture.app/Contents/MacOS
mkdir -p build/KeepCapture.app/Contents/Resources

CLANG_MODULE_CACHE_PATH=/tmp/module-cache swiftc -O \
    -target arm64-apple-macosx14.0 \
    Sources/KeepCapture/KeepService.swift \
    Sources/KeepCapture/AppleScriptKeepService.swift \
    Sources/KeepCapture/WebKitKeepService.swift \
    Sources/KeepCapture/LoginWindowController.swift \
    Sources/KeepCapture/SettingsManager.swift \
    Sources/KeepCapture/SettingsWindowController.swift \
    Sources/KeepCapture/DoubleTapMonitor.swift \
    Sources/KeepCapture/HotKeyManager.swift \
    Sources/KeepCapture/CapturePanel.swift \
    Sources/KeepCapture/CaptureViewController.swift \
    Sources/KeepCapture/PanelWindowController.swift \
    Sources/KeepCapture/AppDelegate.swift \
    Sources/KeepCapture/main.swift \
    -o build/KeepCapture.app/Contents/MacOS/KeepCapture

cp Resources/Info.plist build/KeepCapture.app/Contents/
cp Resources/keep_bulb.png build/KeepCapture.app/Contents/Resources/
cp Resources/AppIcon.icns build/KeepCapture.app/Contents/Resources/

SIGN_IDENTITY="${SIGN_IDENTITY:-KeepCapture Local Dev}"
if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$SIGN_IDENTITY\""; then
    echo "==> 正在使用本机固定证书签名: $SIGN_IDENTITY ..."
    codesign --force --deep --sign "$SIGN_IDENTITY" build/KeepCapture.app
else
    echo "==> 未检测到本机证书「${SIGN_IDENTITY}」，回退为临时 Ad-hoc 签名（每次重编需重新授权输入监控）..."
    codesign --force --deep --sign - build/KeepCapture.app
fi

echo "==> 正在刷新 LaunchServices 缓存..."
# 注册该 app 到 LaunchServices，防止 Finder 缓存旧的 minos 信息
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f build/KeepCapture.app 2>/dev/null || true

echo "==> 编译完成！产物路径: $DIR/build/KeepCapture.app"
