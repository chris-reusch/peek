#!/bin/sh
# Checks which card ⌘Tab starts on: the window after the one you're in, also
# in an app like Steam, whose windows a helper app inside it draws (macOS says
# the helper is in front then, not the app). Runs small apps of both kinds and
# asks a debug copy of Peek, through its test pipe, as if they were in front.
# Presses no keys and takes no focus, and leaves the real Peek and ⌘Tab alone
# (PEEK_DEV_OFFLINE). The terminal it runs in needs Accessibility, and the
# screen must be unlocked.
#   scripts/switcher-test.sh
set -eu
cd "$(dirname "$0")/.."

swift build -c debug --arch arm64 >/dev/null
PEEK="$(swift build -c debug --arch arm64 --show-bin-path)/Peek"
DIR=$(mktemp -d)
FIFO="$DIR/peek.fifo"
PIDS=""
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
clean() {
    kill $PIDS 2>/dev/null || true
    wait 2>/dev/null || true
    "$LSREGISTER" -u "$DIR/Outer.app" "$DIR/Outer.app/Contents/Frameworks/Helper.app" "$DIR/Plain.app" >/dev/null 2>&1 || true
    rm -rf "$DIR"
}
trap clean EXIT

cat > "$DIR/main.swift" <<'SWIFT'
import AppKit
// Shows a small window and keeps it over all others, without coming to the
// front. With an argument: "none" shows no window, "minimized" one that's in
// the Dock.
let app = NSApplication.shared
let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 240, height: 120),
                      styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
window.title = "Peek test"
switch CommandLine.arguments.dropFirst().first {
case "none": break
case "minimized":
    window.orderFrontRegardless()
    window.miniaturize(nil)
default:
    window.orderFrontRegardless()
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in window.orderFrontRegardless() }
}
app.run()
SWIFT
swiftc -o "$DIR/program" "$DIR/main.swift"

# bundle <path> <name> [plist lines]: an app that runs that program.
bundle() {
    mkdir -p "$1/Contents/MacOS"
    cp "$DIR/program" "$1/Contents/MacOS/$2"
    cat > "$1/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$2</string>
<key>CFBundleName</key><string>$2</string>
<key>CFBundleIdentifier</key><string>app.peek.test.$2</string>
<key>CFBundlePackageType</key><string>APPL</string>
${3:-}
</dict></plist>
PLIST
}
bundle "$DIR/Outer.app" outer
bundle "$DIR/Outer.app/Contents/Frameworks/Helper.app" helper "<key>LSUIElement</key><true/>"
bundle "$DIR/Plain.app" plain

# start <program> [argument]: its pid is $! then. stop <pid>
start() { "$@" >/dev/null 2>&1 & PIDS="$PIDS $!"; }
stop() { kill "$1"; wait "$1" 2>/dev/null || true; }

PEEK_DEV_OFFLINE=1 PEEK_DEV_FIFO="$FIFO" "$PEEK" >/dev/null 2>&1 &
PIDS=$!
i=0
while [ ! -p "$FIFO" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done

FAILED=0
# expect <pid in front> <pid of the first card's app, or "other"> <card it starts on> <what>
expect() {
    rm -f "$FIFO.dump"
    echo "dump all $1" > "$FIFO"
    i=0
    while [ ! -s "$FIFO.dump" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    on=$(sed -n 's/^all .*starts on //p' "$FIFO.dump")
    first=$(sed -n 2p "$FIFO.dump" | cut -f2)
    [ "$2" != other ] || [ "$first" = "$1" ] || first=other
    if [ "$on" = "$3" ] && [ "$first" = "$2" ]; then
        echo "ok    $4"
    else
        echo "FAIL  $4 (it starts on card $on, not $3; the first card's app is $first, not $2)"
        cat "$FIFO.dump"
        FAILED=1
    fi
}

start "$DIR/Outer.app/Contents/MacOS/outer" none
OUTER=$!
start "$DIR/Outer.app/Contents/Frameworks/Helper.app/Contents/MacOS/helper"
HELPER=$!
sleep 1.5
expect $HELPER $OUTER 1 "in a window that a helper draws, ⌘Tab starts on the next one"
expect $OUTER $OUTER 1 "... also while its app is what's in front"
stop $HELPER
sleep 0.5
expect $OUTER $OUTER 1 "in an app with no window, on the window on top"

start "$DIR/Plain.app/Contents/MacOS/plain"
PLAIN=$!
sleep 1.5
expect $PLAIN $PLAIN 1 "in an app's own window, on the next one"
stop $PLAIN
start "$DIR/Plain.app/Contents/MacOS/plain" minimized
PLAIN=$!
sleep 2
expect $PLAIN other 0 "in an app whose window is minimized, on the window on top"

exit $FAILED
