#!/bin/bash
# QuickShot 打包脚本：构建 release 二进制 → 组装 QuickShot.app（图标/Info.plist）→ 签名
# 用法: ./Scripts/build-app.sh [debug|release] [--open|--install]
#
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
OPEN_APP="${2:-}"

# 仅在发布内容变化时递增次版本号。手动指定新版本时直接使用。
SHORT_VERSION=$(cat VERSION)
[[ "$SHORT_VERSION" =~ ^[0-9]+\.[0-9]+$ ]] || { echo "VERSION 应为主版本.次版本" >&2; exit 1; }
if [ "$CONFIG" = release ]; then
    SOURCE_HASH=$(
        {
            shasum -a 256 Package.swift Scripts/build-app.sh Scripts/gen_icon.swift
            find Sources -type f ! -name .DS_Store -exec shasum -a 256 {} + | LC_ALL=C sort
        } | shasum -a 256 | cut -d ' ' -f1
    )
    if [ -f VERSION.sha256 ]; then
        read -r LAST_VERSION LAST_HASH < VERSION.sha256
        if [ "$SHORT_VERSION" = "$LAST_VERSION" ] && [ "$SOURCE_HASH" != "$LAST_HASH" ]; then
            SHORT_VERSION="${SHORT_VERSION%.*}.$((10#${SHORT_VERSION#*.} + 1))"
        fi
    fi
fi

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"
BIN=".build/$CONFIG/QuickShot"

APP_DIR="build"
APP="$APP_DIR/QuickShot.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> 版本 $SHORT_VERSION"
echo "==> 拷贝二进制"
cp "$BIN" "$APP/Contents/MacOS/QuickShot"

echo "==> 生成 Info.plist"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>QuickShot</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.azure.quickshot</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>QuickShot</string>
    <key>CFBundleDisplayName</key>
    <string>QuickShot</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$SHORT_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$SHORT_VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>QuickShot 录屏开启麦克风时需要访问麦克风，用于把您的声音录进视频。</string>
    <key>NSHumanReadableCopyright</key>
    <string>QuickShot $SHORT_VERSION</string>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> 生成图标"
ICONSET_DIR="$APP_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"
if [ ! -f "$APP_DIR/icon_1024.png" ]; then
    swift Scripts/gen_icon.swift "$APP_DIR/icon_1024.png"
fi
for size in 16 32 64 128 256 512; do
    sips -z $size $size "$APP_DIR/icon_1024.png" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z $double $double "$APP_DIR/icon_1024.png" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
done
cp "$APP_DIR/icon_1024.png" "$ICONSET_DIR/icon_512x512@2x.png"
iconutil -c icns "$ICONSET_DIR" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET_DIR"

echo "==> 签名"
# 优先使用稳定的开发者证书（重编译后身份不变，屏幕录制权限不会失效）；
# 没有证书时回退 ad-hoc（每次重编译都需重新授权屏幕录制）。
IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -m1 -E '"Apple (Development|Application)' \
    | sed 's/^ *[0-9]*) [A-F0-9]* "//; s/"$//')
if [ -n "$IDENTITY" ]; then
    echo "    使用证书: $IDENTITY"
    codesign --force --sign "$IDENTITY" "$APP"
else
    echo "    ⚠️  未找到开发者证书，使用 ad-hoc 签名（重编译后屏幕录制权限会失效）"
    codesign --force --sign - "$APP"
fi

if [ "$CONFIG" = release ]; then
    echo "$SHORT_VERSION" > VERSION
    echo "$SHORT_VERSION $SOURCE_HASH" > VERSION.sha256
fi
echo "==> 完成: $APP 版本 $SHORT_VERSION"

if [ "$OPEN_APP" = "--install" ]; then
    # 安装到 /Applications（权威副本；聚焦/启动台从这里解析），并从那里启动
    DEST="/Applications/QuickShot.app"
    if [ -e "$DEST" ] && [ ! -f "$DEST/Contents/Info.plist" ]; then
        echo "错误: $DEST 已存在且不是 QuickShot，中止安装" >&2
        exit 1
    fi
    echo "==> 安装到 $DEST"
    rm -rf "$DEST"
    ditto "$APP" "$DEST"
    LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    "$LSREG" -f "$DEST" >/dev/null 2>&1 || true
    pkill -x QuickShot 2>/dev/null || true
    sleep 1
    open "$DEST"
    echo "==> 已从 /Applications 启动"
elif [ "$OPEN_APP" = "--open" ]; then
    open "$APP"
fi
