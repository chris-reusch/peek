<p align="center"><img src="docs/images/icon.png" width="128" height="128" alt="Peek's icon"></p>

# Peek

Window previews for the macOS Dock. Hover an app's Dock icon and its
windows appear above it as snapshots; click one to bring that window
forward. A small alternative to DockDoor, written in Swift and AppKit with
no dependencies.

![Peek showing three TextEdit windows above the Dock](docs/images/dock-preview.png)

## Install

Peek needs macOS 14 or later on a Mac with Apple Silicon.

### With Homebrew (easiest)

```sh
brew install --cask chris-reusch/tap/peek
```

Then open Peek from Applications; it lives in the menu bar. Homebrew
downloads the latest release from this repository and clears macOS's
"downloaded from the internet" flag, so you can skip the next section.

### Or download it yourself

1. Download `Peek-<version>.zip` from the
   [latest release](https://github.com/chris-reusch/peek/releases/latest)
   and double-click it to unzip.
2. Drag `Peek.app` into your Applications folder.
3. Open it. The first time, macOS stops it with a warning (see why below):
   - **macOS 15 or later:** click **Done** in the warning. Open **System
     Settings › Privacy & Security**, scroll down to the message about
     Peek, click **Open Anyway**, and confirm with your password or Touch
     ID.
   - **macOS 14:** right-click (or Control-click) Peek in Applications,
     choose **Open**, then click **Open** again.
   - Or in Terminal, before opening it:
     `xattr -dr com.apple.quarantine /Applications/Peek.app`

You only do this once.

### Why macOS asks

macOS opens a downloaded app without asking only if Apple has *notarized*
it: an automated malware scan that Apple runs only for members of its paid
Apple Developer Program ($99 a year). Peek is a free project that doesn't
pay for that, so its releases are signed but not notarized, and that's all
the warning means. Everything Peek runs is built from the source code in
this repository, which you can read, or build yourself (see *Build from
source*) instead of downloading.

### Permissions

Peek asks for two permissions, both in **System Settings › Privacy &
Security**:

- **Accessibility** (required): to see which Dock icon is under the mouse,
  and to bring forward, close and quit windows. Turn Peek on under
  *Accessibility*. On newer macOS, where that list shows only screen
  readers and similar tools, it's *System & App Protection Override*
  instead: click +, choose Peek, and let it control your entire Mac and
  all apps.
- **Screen Recording** (optional): for the window snapshots. Without it,
  the cards show the app's icon instead. Turn Peek on under *Screen &
  System Audio Recording* (*Screen Recording* on macOS 14), then quit and
  reopen Peek.

Every release is signed with the same certificate, so macOS keeps these
permissions when you update.

## Privacy

Peek doesn't collect or send anything. There's no telemetry, no analytics
and no crash reporting, and it never connects to the internet: it contains
no networking code at all. Window snapshots stay in memory (the last 64)
and are never written to disk, and Peek doesn't log what you do. The only
thing it stores is its settings (whether ⌘Tab shows every window, and
that Open at Login has been set up), in `~/Library/Preferences/app.peek.dock.plist`.

## What it does

- **Dock previews.** Hover a Dock icon to see the app's windows as
  snapshots, front to back, minimized ones and those on other Spaces
  included. A window with no title, like LibreOffice's Start Center, goes
  by the app's name. Click one
  to bring it forward: minimized windows are restored, and a window on
  another Space switches you there.
- **Close and quit from the preview.** Hover a card and press **W** (or
  **⌘W**) to close that window, or **Q** (or **⌘Q**) to quit the app. The
  card's ✕ closes the window too.
- **⌘Tab shows every window**, in place of the system's app switcher. Hold
  ⌘ and tap Tab to step through every app's windows as snapshots, front to
  back (⇧Tab or ← → go back and forth, ↑ ↓ a row). Let go of ⌘ or click a
  window to switch to it; Esc cancels. A quick ⌘Tab goes straight to the
  window you were in before, even before the panel has drawn. Apps that
  are open with no window (LibreOffice after you close its last document)
  come last, as a card with their icon: picking one does what clicking its
  Dock icon would. "⌘Tab Shows Every Window" in the menu-bar menu turns it
  off and gives ⌘Tab back to the system.
- The menu-bar menu also shows which permissions are on, and has Open at
  Login and Quit. The first launch from /Applications turns Open at Login
  on; after that, the menu item decides.

Run DockDoor or Peek, not both: they'd both show previews, and both want
⌘Tab.

## Why it's light

- **No polling.** The Dock already highlights the icon under the mouse;
  Peek asks Accessibility to tell it when that highlight moves
  (`AXSelectedChildrenChanged` on the Dock's list). Away from the Dock,
  Peek only snapshots the windows of the app you're in, a moment after you
  switch to it and then once a minute, because macOS can't capture a
  window on a Space you aren't on; those snapshots stay in memory. The
  event tap for ⌘Tab only looks at key events and decides on the spot, and
  the one for Q and W is switched on only while a Dock preview is up. Every app's windows are listed in
  parallel, and only when the switcher opens.
- **Stills, not streams.** Each window is captured once per preview with
  ScreenCaptureKit, at the size it's shown. The last 64 snapshots are kept
  (so minimized windows still have a picture); nothing else is.
- **Never blocks on other apps.** Accessibility calls to an app time out
  after 0.25 s and run off the main thread; results for a preview that's
  already gone are dropped.
- About 8 MB of memory at idle and a 300 KB binary (DockDoor 1.41: about
  100 MB, peaking at 250 MB).

## Build from source

```sh
scripts/bundle.sh          # builds build/Peek.app
open build/Peek.app
```

Needs Swift 5.10 or later (Xcode or the Command Line Tools). The script
signs the app with the first Apple Development identity in your keychain,
or ad hoc if there is none; `PEEK_SIGN_IDENTITY` picks another (see the
script). With a stable signature, macOS keeps Peek's permissions across
rebuilds. An ad-hoc signature changes with every build, so each build
asks again.

## How it works

| file | what |
|---|---|
| `DockWatcher.swift` | Attaches an AXObserver to the Dock's list; reports the hovered app icon (re-attaches when the Dock restarts) |
| `Windows.swift` | Lists an app's windows (Accessibility for this Space and minimized ones, CoreGraphics for z-order and other Spaces), plus the apps open with no window for ⌘Tab; focuses and closes them. Windows drawn by a helper inside an app (Steam's are) count as the app's |
| `Thumbnails.swift` | ScreenCaptureKit snapshots and the small cache |
| `PreviewPanel.swift` | The non-activating panel and its cards; placement for a bottom, left or right Dock |
| `Switcher.swift`, `SwitcherKeys.swift` | The ⌘Tab switcher and its event tap |
| `HoverKeys.swift` | Q and W over a Dock preview card (an event tap, on only while the preview shows) |
| `PeekController.swift` | When to show, switch and hide (80 ms hover delay, longer while a hidden Dock slides into view; 250 ms grace when leaving) |
| `AX.swift` | Accessibility helpers, and the private calls (window id of an AX element, Spaces of a window and of each display, focusing a given window) looked up at runtime |
| `DevHook.swift` | Development: commands over a named pipe |

Hidden windows count only when they're on a Space no display shows. Some
apps keep hidden windows on the Space you're in (Photos keeps every "Add
to album" sheet it has shown), and those aren't windows you can switch to.

### Testing without the Dock

Debug builds (and only those) have a test pipe:

```sh
PEEK_BUILD_CONFIG=debug scripts/bundle.sh
PEEK_DEV_FIFO=/tmp/peek.fifo build/Peek.app/Contents/MacOS/Peek &
echo "demo 5 behind" > /tmp/peek.fifo      # made-up windows, under all other windows
echo "show com.apple.finder" > /tmp/peek.fifo
echo "dump com.apple.finder" > /tmp/peek.fifo   # window list to stderr and /tmp/peek.fifo.dump
echo hide > /tmp/peek.fifo
```

`behind` puts the panel under every other window, so it can be
screenshotted with `screencapture -l <window id>` without showing up on
screen. A copy started from a terminal may get only limited answers from
Accessibility; to test the real thing, start the app from Finder with
`launchctl setenv PEEK_DEV_FIFO /tmp/peek.fifo` set (and unset it after).
While the screen is locked, Accessibility returns no real windows and the
panel doesn't appear.

`scripts/hover-test.sh` checks when the preview comes and goes, and that it
stays clear of its Dock icon. It plays Dock hovers through the pipe
(`hover`, `unhover`) with a stand-in mouse (`mouse panel|icon|away`),
made-up, slow window lists (`fakewindows`) and a hidden Dock that slides
into view (`slide`). It runs a debug copy with `PEEK_DEV_OFFLINE` set, so
it needs no permissions and leaves your Dock, mouse and ⌘Tab alone.

`scripts/switcher-test.sh` checks which card ⌘Tab starts on, with small apps
of its own: one that draws its window itself, and one built like Steam,
where a helper inside the app does. It takes no focus and presses no keys;
the terminal it runs in needs Accessibility.

## Not yet

- ⌥Tab window switcher.
- Settings (delay, size, excluded apps).
- Live-updating snapshots while the panel is open.

## License

MIT. See [LICENSE](LICENSE).
