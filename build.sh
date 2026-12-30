#!/bin/bash
# 编译出「桌面歌词条.app」，Apple 芯片和 Intel 芯片都能用；加 --zip 顺便打成压缩包
set -euo pipefail; export LC_ALL=en_US.UTF-8; cd "$(dirname "$0")"
V=1.4; out=build
# 两种构建分开存放，避免普通版误带上次打包的读取程序。
if [[ -n "${POD_PYTHON:-}" ]]; then out=build/homepod; fi
O="$out/桌面歌词条.app"; A="$O/Contents"
mkdir -p "$A/MacOS" "$A/Resources"
if [[ -n "${POD_PYTHON:-}" ]]; then
    ./homepod/package.sh
    ditto build/helpers/HomePodReader "$A/Resources/HomePodReader"
    swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" app/*.swift -o "$A/MacOS/LyricsBar"
else
    for a in arm64 x86_64; do swiftc -O -swift-version 5 -target "$a-apple-macos13.0" app/*.swift -o "build/LyricsBar-$a" & done; wait
    lipo -create build/LyricsBar-arm64 build/LyricsBar-x86_64 -output "$A/MacOS/LyricsBar"
fi
rm -rf "${A:?}/Resources/cn"; cp -R app/cn "$A/Resources/"; cp app/lyrics.html app/cn.js app/now.js app/paper.js app/demo.lrc app/guide.md app/watch.sh app/fonts/*.ttf app/AppIcon.icns "$A/Resources/"
cat > "$A/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>LyricsBar</string><key>CFBundleIdentifier</key><string>studio.antibes.lyrics-bar</string><key>CFBundleName</key><string>桌面歌词条</string><key>CFBundleDisplayName</key><string>桌面歌词条</string>
<key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>$V</string><key>CFBundleVersion</key><string>6</string><key>LSMinimumSystemVersion</key><string>13.0</string><key>LSUIElement</key><true/><key>NSHighResolutionCapable</key><true/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSHumanReadableCopyright</key><string>© 2026 Gabriel Xie · 小红书 @盖比Gabe</string>
<key>NSAppleEventsUsageDescription</key><string>用来读你正在放哪首歌、放到第几秒，好把歌词对上</string></dict></plist>
P
if [[ -n "${POD_PYTHON:-}" ]]; then
    plutil -insert NSLocalNetworkUsageDescription -string "在局域网查找 HomePod，读取正在播放的歌曲和进度以同步歌词。不会控制播放。" "$A/Info.plist"
    plutil -insert NSBonjourServices -json '["_airplay._tcp"]' "$A/Info.plist"
fi
codesign --force --deep -s - "$O"; codesign --verify --deep --strict "$O"; echo "好了：$O"
if [ "${1:-}" = "--zip" ]; then ditto -c -k --sequesterRsrc --keepParent "$O" "$out/LyricsBar-mac.zip"; echo "压缩包：$out/LyricsBar-mac.zip"; fi
