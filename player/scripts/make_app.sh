#!/bin/bash
# Build FourDVPlayer.app from the Swift package.
#   scripts/make_app.sh            -> player/build/FourDVPlayer.app
#   scripts/make_app.sh --install  -> also copy to ~/Applications and register the .4dv file type
#                                     and the Quick Look preview/thumbnail extensions
set -euo pipefail

cd "$(dirname "$0")/.."
# Use Xcode's toolchain even if xcode-select points at the command-line tools
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

APP=build/FourDVPlayer.app
VERSION="${VERSION:-0.1.0}"        # set by the release workflow from the tag

swift build -c release
BINDIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BINDIR/FourDVPlayer" "$APP/Contents/MacOS/FourDVPlayer"

# Quick Look extension bundle: make_appex NAME BUNDLE-ID EXTENSION-POINT PRINCIPAL-CLASS EXTRA-ATTRIBUTES
make_appex() {
    local dir="$APP/Contents/PlugIns/$1.appex/Contents"
    mkdir -p "$dir/MacOS"
    cp "$BINDIR/$1" "$dir/MacOS/$1"
    cat > "$dir/Info.plist" <<APPEX
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$1</string>
    <key>CFBundleDisplayName</key><string>4DV Player</string>
    <key>CFBundleIdentifier</key><string>$2</string>
    <key>CFBundleExecutable</key><string>$1</string>
    <key>CFBundlePackageType</key><string>XPC!</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionPointIdentifier</key><string>$3</string>
        <key>NSExtensionPrincipalClass</key><string>$4</string>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>QLSupportedContentTypes</key><array><string>org.open4dv.4dv</string></array>
            $5
        </dict>
    </dict>
</dict>
</plist>
APPEX
    # extensions must be sandboxed; sign them before the enclosing app
    codesign --force --sign - --entitlements Resources/QuickLookExtension.entitlements \
        "$APP/Contents/PlugIns/$1.appex"
}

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

make_appex FourDVPreview org.open4dv.player.preview com.apple.quicklook.preview \
    FourDVPreviewController "<key>QLSupportsSearchableItems</key><false/>"
make_appex FourDVThumbnail org.open4dv.player.thumbnail com.apple.quicklook.thumbnail \
    FourDVThumbnailProvider "<key>QLThumbnailMinimumDimension</key><integer>0</integer>"

codesign --force --sign - "$APP"
echo "built $APP"

if [ "${1:-}" = "--install" ]; then
    DEST="$HOME/Applications/FourDVPlayer.app"
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
    # register the Quick Look extensions and drop cached thumbnails/previews
    pluginkit -a "$DEST/Contents/PlugIns/FourDVPreview.appex"
    pluginkit -a "$DEST/Contents/PlugIns/FourDVThumbnail.appex"
    qlmanage -r >/dev/null 2>&1 || true
    qlmanage -r cache >/dev/null 2>&1 || true
    echo "installed $DEST and registered .4dv (app + Quick Look extensions)"
fi
