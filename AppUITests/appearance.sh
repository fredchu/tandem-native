#!/bin/bash
# 在 build 後執行。只啟動一次，從畫面像素檢查卡片是否跟著系統換色。
set -euo pipefail
device=${1:-iPhone 17e}
case "$device" in "iPhone 17e"|"iPhone 17 Pro Max") ;; *) exit 2 ;; esac
sim() { xcrun simctl "$1" "$device" "${@:2}"; }
sim bootstatus -b >/dev/null
old=$(sim ui appearance)
trap 'sim ui appearance "$old"' EXIT
app=build/dd/Build/Products/Debug-iphonesimulator/TandemNative.app
sim install "$app"
sim ui appearance light
id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")
pid=$(xcrun simctl launch --terminate-running-process "$device" "$id" -demo -fresh | awk '{print $NF}')
for style in light dark; do
    sim ui appearance "$style"
    sleep 2
    file="build/appearance-$style.png"
    sim io screenshot "$file"
    kill -0 "$pid"
    python3 - "$file" "$style" <<'PY'
import sys
from PIL import Image
image = Image.open(sys.argv[1]).convert("RGB")
card = (255, 255, 255) if sys.argv[2] == 'light' else (29, 22, 18)
pixels = sum(count for count, color in image.getcolors(image.width * image.height)
             if max(abs(a-b) for a,b in zip(color,card)) <= 2)
print(sys.argv[2], pixels)
assert pixels > image.width * image.height * .06, '內文卡未跟著系統換色'
PY
done
