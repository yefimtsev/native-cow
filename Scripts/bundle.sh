#!/bin/sh
# Wraps the SwiftPM binary in NativeCow.app. SwiftPM only builds the executable, and
# Launch at Login, notifications and LSUIElement all need a real bundle.
# Usage: Scripts/bundle.sh [debug|release]   (prints the path of the app)
# SIGN_IDENTITY="Developer ID Application" signs it for notarization; without it the signature is ad hoc.
set -eu
cd "$(dirname "$0")/.."
config="${1:-debug}"

setting() {
    value="$(sed -n "s/^$1 *= *//p" NativeCow.xcconfig)"
    [ -n "$value" ] || { echo "NativeCow.xcconfig: $1 is missing" >&2; exit 1; }
    echo "$value"
}
bundle_id="$(setting PRODUCT_BUNDLE_IDENTIFIER)"
version="$(setting MARKETING_VERSION)"
build="$(setting CURRENT_PROJECT_VERSION)"

swift build -c "$config" --product NativeCow >&2
binary="$(swift build -c "$config" --show-bin-path)/NativeCow"
# The deployment target is set once, in Package.swift; read it back from the binary.
min_os="$(xcrun vtool -show-build "$binary" | awk '$1 == "minos" { print $2; exit }')"
[ -n "$min_os" ] || { echo "$binary: no minimum macOS version in its build command" >&2; exit 1; }

app=".build/NativeCow.app"
rm -rf .build/NativeCow.app
mkdir -p "$app/Contents/MacOS"
# SwiftPM's default build engine stamps the binary with the deployment target as its SDK version,
# not with the SDK it was built against. AppKit picks its behaviour by that number, so the binary
# gets the real one.
xcrun vtool -set-build-version macos "$min_os" "$(xcrun --sdk macosx --show-sdk-version)" -replace \
    -output "$app/Contents/MacOS/NativeCow" "$binary" >&2
cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>$bundle_id</string>
	<key>CFBundleName</key><string>NativeCow</string>
	<key>CFBundleExecutable</key><string>NativeCow</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$version</string>
	<key>CFBundleVersion</key><string>$build</string>
	<key>LSMinimumSystemVersion</key><string>$min_os</string>
	<key>LSUIElement</key><true/>
</dict>
</plist>
EOF
plutil -lint "$app/Contents/Info.plist" >&2
if [ -n "${SIGN_IDENTITY:-}" ]; then
    # Notarization requires the hardened runtime and a secure timestamp.
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$app" >&2
else
    # Enough to run on this Mac; Launch at Login works with it too.
    codesign --force --sign - "$app" >&2
fi
echo "$PWD/$app"
