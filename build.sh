#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [ -z "${SDKROOT:-}" ] || [ ! -d "${SDKROOT}" ]; then
  if [ -d "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" ]; then
    export SDKROOT="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
  fi
fi
version=${GALILEO_VERSION:-2.0.0}
build_num=${GALILEO_BUILD:-11}
prefix=$(brew --prefix)
target=${MACOSX_DEPLOYMENT_TARGET:-$(sw_vers -productVersion | cut -d. -f1).0}
app="$PWD/Galileo.app/Contents"
rm -rf "$PWD/Galileo.app"
mkdir -p "$app"/{MacOS,Frameworks,Resources}
cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Galileo</string>
<key>CFBundleDisplayName</key><string>Galileo</string>
<key>CFBundleExecutable</key><string>Galileo</string>
<key>CFBundleIdentifier</key><string>local.twinport.app</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$build_num</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleIconFile</key><string>Galileo</string>
<key>LSMinimumSystemVersion</key><string>$target</string>
<key>NSLocalNetworkUsageDescription</key><string>Connect to your paired Android phone for Wi-Fi file transfers.</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key>
<array><dict>
<key>CFBundleTypeName</key><string>Files and Folders</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSItemContentTypes</key><array><string>public.item</string></array>
</dict></array>
<key>NSServices</key>
<array><dict>
<key>NSMenuItem</key><dict><key>default</key><string>Send with Galileo</string></dict>
<key>NSMessage</key><string>sendWithGalileo</string>
<key>NSPortName</key><string>Galileo</string>
<key>NSSendFileTypes</key><array><string>public.item</string></array>
<key>NSSendTypes</key><array><string>NSFilenamesPboardType</string><string>public.file-url</string></array>
</dict></array>
</dict></plist>
PLIST
swiftc -O -target "$(uname -m)-apple-macos$target" -import-objc-header Bridge.h -I "$prefix/include" -L "$prefix/lib" -lmtp -lusb-1.0 *.swift -o "$app/MacOS/Galileo"
for lib in libmtp.9 libusb-1.0.0; do
    file="$app/Frameworks/$lib.dylib"
    cp -f "$prefix/lib/$lib.dylib" "$file"
    chmod u+w "$file"
    install_name_tool -id "@executable_path/../Frameworks/$lib.dylib" "$file"
    formula=${lib%%[.-]*}
    cp "$prefix/opt/$formula/COPYING" "$app/Resources/$formula-LICENSE"
    install_name_tool -change "$prefix/opt/$formula/lib/$lib.dylib" "@executable_path/../Frameworks/$lib.dylib" "$app/MacOS/Galileo"
done
install_name_tool -change "$prefix/opt/libusb/lib/libusb-1.0.0.dylib" '@loader_path/libusb-1.0.0.dylib' "$app/Frameworks/libmtp.9.dylib"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/Galileo.iconset"
swift tools/icon.swift "$tmp/Galileo.iconset"
iconutil -c icns "$tmp/Galileo.iconset" -o "$app/Resources/Galileo.icns"
apk="android/Galileo.apk"
[ -f "$apk" ] || apk="android/Twinport.apk"
cp "$apk" "$app/Resources/Galileo.apk"
codesign --force --deep --sign - "$PWD/Galileo.app"
