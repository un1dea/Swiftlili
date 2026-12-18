#!/bin/bash

set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "用法: $0 /path/to/Swiftlili.app [/path/to/Swiftlili.dmg]" >&2
    exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_PATH="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
OUTPUT_PATH="${2:-$PROJECT_DIR/dist/Swiftlili.dmg}"
VOLUME_NAME="Swiftlili"
BACKGROUND_SVG="$PROJECT_DIR/Design/DMG/background.svg"

if [[ ! -d "$APP_PATH" || "${APP_PATH##*.}" != "app" ]]; then
    echo "错误：找不到 App：$APP_PATH" >&2
    exit 1
fi

if [[ ! -f "$BACKGROUND_SVG" ]]; then
    echo "错误：找不到 DMG 背景：$BACKGROUND_SVG" >&2
    exit 1
fi

OUTPUT_DIR="$(dirname "$OUTPUT_PATH")"
mkdir -p "$OUTPUT_DIR"
OUTPUT_PATH="$(cd "$OUTPUT_DIR" && pwd)/$(basename "$OUTPUT_PATH")"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/swiftlili-dmg.XXXXXX")"
STAGING_DIR="$WORK_DIR/staging"
MOUNT_DIR=""
RW_DMG="$WORK_DIR/Swiftlili-rw.dmg"
DEVICE=""

cleanup() {
    if [[ -n "$DEVICE" ]]; then
        hdiutil detach "$DEVICE" -quiet >/dev/null 2>&1 || true
    fi
    if [[ -d "$WORK_DIR" && "$WORK_DIR" == *swiftlili-dmg.* ]]; then
        rm -rf -- "$WORK_DIR"
    fi
}
trap cleanup EXIT

mkdir -p "$STAGING_DIR/.background"
ditto "$APP_PATH" "$STAGING_DIR/Swiftlili.app"
ln -s /Applications "$STAGING_DIR/应用程序"
# 背景图必须同时带 1x 和 2x 两份，合成一个 HiDPI 的 TIFF（Finder 会按屏幕自动选）。
# 只有 1x（660x420 像素）时，Retina 屏上 Finder 会把它放大一倍，整张图就是糊的。
# SVG 是矢量，所以 2x 是直接按 1320x840 重新渲染的，不是把 1x 拉大。
BG_WIDTH=660
BG_HEIGHT=420
sips -s format png -z "$BG_HEIGHT" "$BG_WIDTH" "$BACKGROUND_SVG" \
    --out "$WORK_DIR/background-1x.png" >/dev/null
sips -s format png -z "$((BG_HEIGHT * 2))" "$((BG_WIDTH * 2))" "$BACKGROUND_SVG" \
    --out "$WORK_DIR/background-2x.png" >/dev/null
# 2x 那份要标成 144 dpi，tiffutil 才会把它识别成"2 倍图"。
sips -s dpiWidth 72 -s dpiHeight 72 "$WORK_DIR/background-1x.png" >/dev/null
sips -s dpiWidth 144 -s dpiHeight 144 "$WORK_DIR/background-2x.png" >/dev/null
tiffutil -cathidpicheck "$WORK_DIR/background-1x.png" "$WORK_DIR/background-2x.png" \
    -out "$STAGING_DIR/.background/background.tiff" >/dev/null
touch "$STAGING_DIR/.metadata_never_index"

# 卷图标单独设计（硬盘 + 电视小人），不复用 App 图标。
VOLUME_ICON="$PROJECT_DIR/Design/DMG/VolumeIcon.icns"

echo "正在创建可写磁盘映像…"
hdiutil create \
    -quiet \
    -volname "$VOLUME_NAME" \
    -srcfolder "$STAGING_DIR" \
    -fs HFS+ \
    -format UDRW \
    -ov \
    "$RW_DMG"

ATTACH_OUTPUT="$(hdiutil attach \
    -readwrite \
    -noverify \
    -noautoopen \
    "$RW_DMG")"
DEVICE="$(printf '%s\n' "$ATTACH_OUTPUT" | awk '/^\/dev\/disk/ { print $1; exit }')"
MOUNT_DIR="$(printf '%s\n' "$ATTACH_OUTPUT" | awk -F'\t' '/Apple_HFS/ { print $NF; exit }')"

if [[ -z "$DEVICE" || -z "$MOUNT_DIR" || ! -d "$MOUNT_DIR" ]]; then
    echo "错误：无法确定 DMG 设备节点或挂载目录" >&2
    exit 1
fi

echo "正在设置 Finder 窗口样式…"
osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$(basename "$MOUNT_DIR")"
        open
        delay 1
        set dmgWindow to container window
        set current view of dmgWindow to icon view
        set toolbar visible of dmgWindow to false
        set statusbar visible of dmgWindow to false
        set pathbar visible of dmgWindow to false
        -- bounds 含标题栏（约 32pt），高度要比 420 的背景图多出这一截，否则底部会被裁掉。
        set bounds of dmgWindow to {120, 120, 780, 572}

        set viewOptions to icon view options of dmgWindow
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:background.tiff"

        set position of item "Swiftlili.app" to {170, 230}
        set position of item "应用程序" to {490, 230}
        update without registering applications
        delay 2
        close dmgWindow
    end tell
end tell
APPLESCRIPT

# 卷图标要在 Finder 设置完窗口之后再放：放在前面会被清掉，成品只剩默认的灰色磁盘图标。
SETFILE="$(xcrun --find SetFile 2>/dev/null || true)"
if [[ -f "$VOLUME_ICON" ]]; then
    ditto "$VOLUME_ICON" "$MOUNT_DIR/.VolumeIcon.icns"
    if [[ -n "$SETFILE" ]]; then
        "$SETFILE" -a C "$MOUNT_DIR"
    fi
fi

rm -rf -- "$MOUNT_DIR/.fseventsd" "$MOUNT_DIR/.Trashes"
sync
hdiutil detach "$DEVICE" -quiet
DEVICE=""

echo "正在压缩 DMG…"
hdiutil convert \
    "$RW_DMG" \
    -quiet \
    -format UDZO \
    -imagekey zlib-level=9 \
    -ov \
    -o "$OUTPUT_PATH"

hdiutil verify "$OUTPUT_PATH" >/dev/null

echo
echo "DMG 已生成：$OUTPUT_PATH"
echo "SHA-256："
shasum -a 256 "$OUTPUT_PATH"
