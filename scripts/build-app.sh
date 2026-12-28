#!/bin/sh
# Bundle a release build of the executable into
# build/Markdown Editor.app.
# A raw binary (swift run) has no Info.plist, so the application menu
# is not shown. Run the bundled app instead.
set -eu

cd "$(dirname "$0")/.."

APP_NAME="Markdown Editor"
APP_DIR="build/$APP_NAME.app"
BIN_DIR="$APP_DIR/Contents/MacOS"
RES_DIR="$APP_DIR/Contents/Resources"

swift build -c release

rm -rf "$APP_DIR"
mkdir -p "$BIN_DIR" "$RES_DIR"

cp ".build/release/MarkdownEditor" "$BIN_DIR/MarkdownEditor"

# Localized UI strings (en, ja). AppKit also localizes its own menu
# items (Hide, Quit, Window, …) for the languages found here.
cp -R Sources/MarkdownEditor/Resources/*.lproj "$RES_DIR/"

# App icon: render Assets/AppIcon.svg at every .icns size.
if command -v rsvg-convert >/dev/null 2>&1 \
    && command -v iconutil >/dev/null 2>&1; then
    ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET_DIR"
    for spec in \
        "16 icon_16x16" "32 icon_16x16@2x" \
        "32 icon_32x32" "64 icon_32x32@2x" \
        "128 icon_128x128" "256 icon_128x128@2x" \
        "256 icon_256x256" "512 icon_256x256@2x" \
        "512 icon_512x512" "1024 icon_512x512@2x"; do
        set -- $spec
        rsvg-convert -w "$1" -h "$1" Assets/AppIcon.svg \
            -o "$ICONSET_DIR/$2.png"
    done
    iconutil -c icns "$ICONSET_DIR" -o "$RES_DIR/AppIcon.icns"
    rm -rf "$(dirname "$ICONSET_DIR")"
else
    echo "warning: rsvg-convert/iconutil not found; no app icon" >&2
fi

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
    "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>MarkdownEditor</string>
    <key>CFBundleIdentifier</key>
    <string>com.github.fujiishigeki.MarkdownEditor</string>
    <key>CFBundleName</key>
    <string>Markdown Editor</string>
    <key>CFBundleDisplayName</key>
    <string>Markdown Editor</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>27.0</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "Created $APP_DIR"
