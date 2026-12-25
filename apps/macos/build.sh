#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [ -z "${SDKROOT:-}" ] || [ ! -d "${SDKROOT}" ]; then
  if [ -d "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" ]; then
    export SDKROOT="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
  fi
fi
default_version=$(tr -d '[:space:]' < ../../VERSION 2>/dev/null || echo 0.0.2)
version=${LIGHTSPEED_VERSION:-$default_version}
build_num=${LIGHTSPEED_BUILD:-2}
prefix=$(brew --prefix)
target=${MACOSX_DEPLOYMENT_TARGET:-$(sw_vers -productVersion | cut -d. -f1).0}
compiled="$PWD/.native-build"
if [ "${1:-}" != package ]; then
  mkdir -p "$compiled"
  bash core.sh "$compiled/libtransfer.a"
  swiftc "$compiled/libtransfer.a" -Osize -whole-module-optimization -Xlinker -dead_strip -target "$(uname -m)-apple-macos$target" -import-objc-header Sources/Bridge.h -I "$prefix/include" -L "$prefix/lib" -lmtp -lusb-1.0 Sources/*.swift -o "$compiled/Lightspeed"
  swiftc -Osize -Xlinker -dead_strip -target "$(uname -m)-apple-macos$target" -application-extension -parse-as-library ShareExtension/ShareViewController.swift -Xlinker -e -Xlinker _NSExtensionMain -framework Foundation -framework AppKit -framework UniformTypeIdentifiers -o "$compiled/LightspeedShare"
  strip -S -x "$compiled/Lightspeed" "$compiled/LightspeedShare"
  if [ "${1:-}" = compile ]; then exit 0; fi
fi
app="$PWD/dist/Lightspeed.app/Contents"
rm -rf "$PWD/dist/Lightspeed.app"
mkdir -p "$app"/{MacOS,Frameworks,Resources,PlugIns}
cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Lightspeed</string>
<key>CFBundleDisplayName</key><string>Lightspeed</string>
<key>CFBundleExecutable</key><string>Lightspeed</string>
<key>CFBundleIdentifier</key><string>local.lightspeed.app</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$build_num</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleIconFile</key><string>Lightspeed</string>
<key>LSMinimumSystemVersion</key><string>$target</string>
<key>NSBonjourServices</key><array><string>_lightspeed._tcp</string></array>
<!-- Only the in-process media server uses plain HTTP. Phone traffic stays on pinned TLS. -->
<key>NSAppTransportSecurity</key><dict>
<key>NSExceptionDomains</key><dict>
<key>127.0.0.1</key><dict><key>NSExceptionAllowsInsecureHTTPLoads</key><true/></dict>
</dict></dict>
<key>NSLocalNetworkUsageDescription</key><string>Discover nearby devices and transfer files over your local network.</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key>
<array><dict>
<key>CFBundleTypeName</key><string>Files and Folders</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSItemContentTypes</key><array><string>public.item</string></array>
</dict></array>
<key>NSServices</key>
<array><dict>
<key>NSMenuItem</key><dict><key>default</key><string>Send with Lightspeed</string></dict>
<key>NSMessage</key><string>sendWithLightspeed</string>
<key>NSPortName</key><string>Lightspeed</string>
<key>NSSendFileTypes</key><array><string>public.item</string></array>
<key>NSSendTypes</key><array><string>NSFilenamesPboardType</string><string>public.file-url</string></array>
</dict></array>
</dict></plist>
PLIST
cp "$compiled/Lightspeed" "$app/MacOS/"
for lib in libmtp.9 libusb-1.0.0; do
    file="$app/Frameworks/$lib.dylib"
    cp -f "$prefix/lib/$lib.dylib" "$file"
    chmod u+w "$file"
    strip -S -x "$file"
    install_name_tool -id "@executable_path/../Frameworks/$lib.dylib" "$file"
    formula=${lib%%[.-]*}
    cp "$prefix/opt/$formula/COPYING" "$app/Resources/$formula-LICENSE"
    install_name_tool -change "$prefix/opt/$formula/lib/$lib.dylib" "@executable_path/../Frameworks/$lib.dylib" "$app/MacOS/Lightspeed"
done
install_name_tool -change "$prefix/opt/libusb/lib/libusb-1.0.0.dylib" '@loader_path/libusb-1.0.0.dylib' "$app/Frameworks/libmtp.9.dylib"

# Build and sign the native macOS Share Menu extension (Right-click -> Share -> Lightspeed).
ext="$app/PlugIns/LightspeedShare.appex/Contents"
mkdir -p "$ext/MacOS"
cat > "$ext/Info.plist" <<EXTPLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Lightspeed</string>
<key>CFBundleDisplayName</key><string>Lightspeed</string>
<key>CFBundleExecutable</key><string>LightspeedShare</string>
<key>CFBundleIdentifier</key><string>local.lightspeed.app.share</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleVersion</key><string>$build_num</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>$target</string>
<key>NSExtension</key><dict>
  <key>NSExtensionAttributes</key><dict>
    <key>NSExtensionActivationRule</key><dict>
      <key>NSExtensionActivationSupportsFileWithMaxCount</key><integer>100</integer>
      <key>NSExtensionActivationSupportsImageWithMaxCount</key><integer>100</integer>
      <key>NSExtensionActivationSupportsMovieWithMaxCount</key><integer>100</integer>
    </dict>
  </dict>
  <key>NSExtensionPointIdentifier</key><string>com.apple.share-services</string>
  <key>NSExtensionPrincipalClass</key><string>ShareViewController</string>
</dict>
</dict></plist>
EXTPLIST
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/ext.entitlements" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.files.user-selected.read-only</key><true/>
</dict></plist>
ENT
sign_identity="${MACOS_CODESIGN_IDENTITY:--}"
sign_args=(--force --sign "$sign_identity")
if [ "$sign_identity" != "-" ]; then
  sign_args+=(--options runtime --timestamp)
fi

cp "$compiled/LightspeedShare" "$ext/MacOS/"
codesign "${sign_args[@]}" --entitlements "$tmp/ext.entitlements" "$app/PlugIns/LightspeedShare.appex"

mkdir "$tmp/Lightspeed.iconset"
swift tools/icon.swift "$tmp/Lightspeed.iconset"
iconutil -c icns "$tmp/Lightspeed.iconset" -o "$app/Resources/Lightspeed.icns"
codesign "${sign_args[@]}" "$app/Frameworks/libusb-1.0.0.dylib"
codesign "${sign_args[@]}" "$app/Frameworks/libmtp.9.dylib"
codesign "${sign_args[@]}" "$PWD/dist/Lightspeed.app"
