#!/bin/bash
# Build FourDVPlayer.app from the Swift package.
#   scripts/make_app.sh            -> player/build/FourDVPlayer.app
#   scripts/make_app.sh --install  -> also copy to ~/Applications and register the .4dv file type
set -euo pipefail

cd "$(dirname "$0")/.."
# Use Xcode's toolchain even if xcode-select points at the command-line tools
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

APP=build/FourDVPlayer.app
VERSION=0.1.0

swift build -c release
BIN="$(swift build -c release --show-bin-path)/FourDVPlayer"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/FourDVPlayer"

# Info.plist: declares the 4DV file type and makes this app its default viewer
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>4DV Player</string>
    <key>CFBundleDisplayName</key><string>4DV Player</string>
    <key>CFBundleIdentifier</key><string>org.open4dv.player</string>
    <key>CFBundleExecutable</key><string>FourDVPlayer</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>4DV Video</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Owner</string>
            <key>LSItemContentTypes</key><array><string>org.open4dv.4dv</string></array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>org.open4dv.4dv</string>
            <key>UTTypeDescription</key><string>4DV parametric video</string>
            <key>UTTypeConformsTo</key><array><string>public.data</string><string>public.content</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key><array><string>4dv</string></array>
                <key>public.mime-type</key><array><string>application/x-4dv</string></array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "built $APP"

if [ "${1:-}" = "--install" ]; then
    DEST="$HOME/Applications/FourDVPlayer.app"
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
    echo "installed $DEST and registered .4dv"
fi
