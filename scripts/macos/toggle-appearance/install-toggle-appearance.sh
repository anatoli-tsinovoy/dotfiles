#!/usr/bin/env bash
set -euo pipefail

APP_DIR="$HOME/Applications"
APP_NAME="TDM - Toggle Appearance.app"
APP_PATH="$APP_DIR/$APP_NAME"
BUNDLE_ID="com.local.dotfiles.toggle-appearance"

mkdir -p "$APP_DIR"
staging_dir="$(mktemp -d "$APP_DIR/.toggle-appearance.XXXXXX")"
trap 'rm -rf "$staging_dir"' EXIT
staged_app="$staging_dir/$APP_NAME"
plist="$staged_app/Contents/Info.plist"

echo "ℹ️  Building $APP_PATH..."
mkdir -p "$staged_app/Contents/MacOS"
xcrun swiftc -O "$(dirname "$0")/main.swift" -o "$staged_app/Contents/MacOS/toggle-appearance"
cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>toggle-appearance</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>${APP_NAME%.app}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
PLIST
plutil -lint "$plist"
codesign --force --sign - "$staged_app"

if [[ -e "$APP_PATH" || -L "$APP_PATH" ]]; then
    if [[ -L "$APP_PATH" ]] ||
        [[ "$(plutil -extract CFBundleIdentifier raw -o - "$APP_PATH/Contents/Info.plist" 2>/dev/null)" != "$BUNDLE_ID" ]]; then
        echo "❌ Refusing to replace an unrelated app at $APP_PATH" >&2
        exit 1
    fi
    # Quit only running instances of this bundle at the replacement path.
    osascript -l JavaScript - "$BUNDLE_ID" "$APP_PATH" <<'JXA'
ObjC.import('AppKit')

function run(argv) {
    var path = ObjC.unwrap($.NSURL.fileURLWithPath(argv[1]).URLByResolvingSymlinksInPath.path)
    var running = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(argv[0])
    var matching = []
    for (var i = 0; i < running.count; i++) {
        var app = running.objectAtIndex(i)
        var url = app.bundleURL
        if (!url.isNil() && ObjC.unwrap(url.URLByResolvingSymlinksInPath.path) === path) {
            matching.push(app)
            app.terminate
        }
    }

    var deadline = Date.now() + 5000
    while (matching.some(function (app) { return !app.isTerminated })) {
        if (Date.now() >= deadline) {
            throw new Error('Quit the running app before replacing it: ' + path)
        }
        $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.1))
    }
}
JXA
    rm -rf "$APP_PATH"
fi
mv "$staged_app" "$APP_DIR/"
/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister -f "$APP_PATH"
mdimport "$APP_PATH"
echo "✅ Installed $APP_PATH"
