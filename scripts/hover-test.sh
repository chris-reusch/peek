#!/bin/sh
# Checks when the Dock preview comes and goes: replays Dock hovers through the
# test pipe of a debug build, with a stand-in mouse and made-up windows.
# Needs no permissions and leaves the real Peek, mouse, ⌘Tab and Dock alone
# (PEEK_DEV_OFFLINE). Builds build/Peek.app as a debug copy first.
#   scripts/hover-test.sh
set -eu
cd "$(dirname "$0")/.."

PEEK_BUILD_CONFIG=debug PEEK_SIGN_IDENTITY=- scripts/bundle.sh >/dev/null 2>&1
DIR=$(mktemp -d)
FIFO="$DIR/peek.fifo"
PEEK_DEV_OFFLINE=1 PEEK_DEV_FIFO="$FIFO" build/Peek.app/Contents/MacOS/Peek 2>"$DIR/peek.err" &
PID=$!
trap 'kill $PID 2>/dev/null || true; rm -rf "$DIR"' EXIT
i=0
while [ ! -p "$FIFO" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done

send() { printf '%s\n' "$@" > "$FIFO"; }
FAILED=0
# expect true|false <what> [status line]: whether the panel should be up now
# (or what another line of the status should say).
expect() {
    line="${3:-panel visible}"
    rm -f "$FIFO.status"
    send status
    i=0
    while [ ! -s "$FIFO.status" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    got=$(sed -n "s/^$line //p" "$FIFO.status")
    if [ "$got" = "$1" ]; then
        echo "ok    $2"
    else
        echo "FAIL  $2 ($line: $got; $(grep '^hides' "$FIFO.status"))"
        FAILED=1
    fi
}

# A busy app answers after the grace period: its preview must not turn up
# once the mouse has gone.
send "fakewindows 3 0.6" "mouse away" "hover app.peek.dock behind" "after 0.15 unhover"
sleep 1.5; expect false "a busy app's preview that arrives after the mouse left stays away"

# The Dock doesn't always say the mouse left an icon.
send hide "fakewindows 3 0" "mouse away" "hover app.peek.dock behind"
sleep 1; expect false "the preview goes when the mouse leaves unannounced"

send hide unhover "mouse icon" "hover app.peek.dock behind"
sleep 1; expect true "it stays while the mouse rests on the icon"

send unhover "mouse panel"
sleep 1; expect true "it stays while the mouse is in the panel"

send "mouse away"
sleep 1; expect false "it goes once the mouse leaves the panel"

# A Dock that hides reports the mouse on an icon as it begins to slide into view.
send hide unhover "slide 0.6" "mouse icon" "hover app.peek.dock behind"
sleep 0.4; expect false "it waits while a hidden Dock slides into view"
sleep 1; expect true "it comes once the Dock is there"
expect true "... above its icon, not on top of it" "panel off the icon"

send "grow 40"
sleep 0.5; expect true "it makes room for an icon that grows" "panel off the icon"

send hide unhover "hover app.peek.dock behind" "after 0.3 unhover" "after 0.3 mouse away"
sleep 1.5; expect false "it stays away if the mouse leaves before the Dock is there"

send quit
i=0
while kill -0 "$PID" 2>/dev/null && [ $i -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
exit $FAILED
