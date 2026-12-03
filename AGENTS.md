# AGENTS.md

Guidance for coding agents working on Clamaster. `CLAUDE.md` is a symlink to
this file. For the user-facing overview, see `README.md`.

## What Clamaster does

Clamaster is a macOS menu bar app that stands in for clamshell mode on a
MacBook whose lid sensor has failed. It turns the built-in display off while a
real external display is connected and turns it back on when there isn't one.
A menu bar switch pauses it, which also turns the built-in display back on.

## Layout

```
Sources/main.swift       The whole app (see "Code map" below)
assets/AppIcon.svg       The colored scallop on a tile: app icon and README logo
assets/MenuBarIcon.svg   The same scallop in one color, for the menu bar
Tools/render.swift       Build tool that renders an SVG to a PNG at a given size
Info.plist               Bundle metadata; LSUIElement hides the Dock icon
Makefile                 Renders the icons, then builds, signs, and installs the .app bundle
README.md                User-facing docs
build/                   Build output (git-ignored)
```

There is no SwiftPM package or Xcode project. The app is a single file
compiled with one `swiftc` call, and nothing outside macOS and the Xcode
Command Line Tools is needed to build it. Keep it that way unless a change
truly needs more.

### Code map (`Sources/main.swift`, top to bottom)

- `CGSConfigureDisplayEnabled`: a private CoreGraphics function, looked up
  with `dlsym` at launch and cast to a `@convention(c)` function type. It's
  nil if the symbol is missing.
- `Clamaster` (`@MainActor`): all display logic, plus the menu and its
  `NSMenuDelegate`.
  - `start()` builds the status item and its menu, sets up the display
    reconfiguration callback, the wake observer, and the signal handlers,
    then calls `update()`.
  - `scheduleUpdate()` debounces the burst of callbacks that a single plug or
    unplug produces (1 second, in a main-actor `Task`).
  - `update()` applies the rule, then dims the icon if paused.
  - `externalConnected()` and `isPlaceholder()` decide whether a real
    external display is connected.
  - `setBuiltin(_:)` is the only place that turns the built-in display on or
    off.
  - `menuNeedsUpdate(_:)` sets the menu's checkmarks and status line each
    time the menu opens, so they never go stale.
  - `toggleLogin()` registers or unregisters the login item, or opens Login
    Items in System Settings when macOS wants it approved.
- `clamIcon()` loads `MenuBarIcon.png` from the bundle as a template image,
  which macOS tints to match the menu bar.
- `AppDelegate` (`@MainActor`) and the top-level entry point.

## How it works

**The rule.** The built-in display is off only while Clamaster is active and
a real external display is connected. `update()` is the single place this
rule is applied. It runs on launch, after display changes (debounced), on
wake, and when the switch is toggled.

**Turning the display off.** `setBuiltin` wraps `CGSConfigureDisplayEnabled`
in `CGBeginDisplayConfiguration` and
`CGCompleteDisplayConfiguration(.forSession)`. The `.forSession` scope means
macOS restores the built-in display at logout or restart, whatever state
Clamaster leaves behind. If `CGSConfigureDisplayEnabled` fails, `setBuiltin`
cancels the transaction with `CGCancelDisplayConfiguration`. Every failed
call, and a missing `CGSConfigureDisplayEnabled`, is logged with `NSLog`.

**Remembering the built-in display.** Once disabled, the built-in display
leaves both the active and the online display lists. So its ID is saved in
`UserDefaults` (`builtinID`) while it's visible, and that saved ID is used to
turn it back on.

**The placeholder display.** When the last real display goes away, macOS adds
a virtual 1920x1080 display with vendor `0x756E6B6E` ("unkn") and model
`0x76697274` ("virt"). It must never count as an external display. Before
`isPlaceholder` existed, it kept the built-in display dark after the external
display was unplugged.

**State.** `UserDefaults` in the `dev.njhale.clamaster` domain holds `active`
(registered to default to true) and `builtinID`. Open at Login uses
`SMAppService.mainApp`, which only works when Clamaster runs from its app
bundle.

**Concurrency.** `Clamaster` and `AppDelegate` are `@MainActor`. The display
reconfiguration callback, the wake observer, and the signal handlers aren't
main-actor isolated, so each hops to the main queue and calls in through
`MainActor.assumeIsolated`. `make app` builds in the Swift 5 language mode,
where top-level code isn't main-actor isolated, so the entry point creates
`AppDelegate` the same way. Keep the code clean under Swift 6:
`swiftc -swift-version 6 -typecheck -target arm64-apple-macos13 Sources/main.swift`
should print nothing.

## Safety invariants

A bug here can leave the user with no visible screen. Any change must keep
all of these true:

- Never disable the built-in display unless a real (non-placeholder) external
  display is active. `setBuiltin` enforces this; don't bypass it.
- Every way Clamaster stops turns the built-in display back on:
  pausing, Quit (`applicationWillTerminate` → `stop()`), and SIGTERM, SIGINT,
  or SIGHUP (routed to `NSApp.terminate`).
- SIGKILL can't be caught. Never `kill -9` Clamaster while the built-in
  display is off. If that happens, `.forSession` restores it at logout, and
  relaunching Clamaster also fixes it.
- Keep `.forSession`. Never use `.permanently`.

## Build and run

```bash
make app      # build build/Clamaster.app (ad-hoc signed)
make install  # build, copy to ~/Applications, and relaunch
make clean
```

Requirements: macOS 13 or later and the Xcode Command Line Tools.

`swiftc` targets the host's macOS version by default, which would make the
binary refuse to launch on anything older. So the `Makefile` compiles the app
with `-target $(uname -m)-apple-macos13`, matching `LSMinimumSystemVersion` in
`Info.plist`. Check it with
`otool -l build/Clamaster.app/Contents/MacOS/clamaster | grep -A4 LC_BUILD_VERSION`,
which should show `minos 13.0`. `Tools/render.swift` only runs on the build
machine, so it keeps the default target.

Icons are generated, never committed. `make icons` (run by `make app`)
compiles `Tools/render.swift`, uses it to render `assets/MenuBarIcon.svg` to
`MenuBarIcon.png` and `MenuBarIcon@2x.png`, and renders `assets/AppIcon.svg`
to an icon set that `iconutil` turns into `AppIcon.icns`.

The renderer uses `NSImage`'s built-in SVG support. That support is
undocumented and reported to work on macOS 14 and later, so building may need
macOS 14 even though the app runs on 13. It rasterizes masks at one pixel per
SVG unit. That's why `MenuBarIcon.svg` is drawn on a 1024-unit grid: on a
small grid, the ribs cut out of the shell come out blurry. Keep masked artwork
on a grid at least as large as the biggest size rendered from it. The hinge
sits outside the mask, so the ribs don't notch it.

Agent environment notes:

- In some shells `make` is a broken shell function. Use `/usr/bin/make`.
- Sandboxed shells can't run `open` (LaunchServices error -600 or -10822), and
  can't see or signal processes they didn't start, so `pkill` silently does
  nothing. Ask the user to run `make install`, or
  `pkill -x clamaster; open ~/Applications/Clamaster.app`, in their own
  terminal.

## Testing

There are no automated tests. The behavior depends on real display hardware.
After a change to the display logic, verify it by hand with an external
display:

1. Launch with the external display connected: the built-in display turns off.
2. Unplug it: the built-in display comes back within about a second.
3. Plug it back in: the built-in display turns off again.
4. Pause from the menu, then Quit: each turns the built-in display back on.

To see the displays, run this with `swift displays.swift`. It lists online
displays, so it still shows the built-in display while it's off. Clamaster
decides from the active list, which holds the lines with `active: true`.

```swift
import CoreGraphics

var ids = [CGDirectDisplayID](repeating: 0, count: 16)
var count: UInt32 = 0
CGGetOnlineDisplayList(16, &ids, &count)
for id in ids.prefix(Int(count)) {
    print(id, "builtin:", CGDisplayIsBuiltin(id) != 0, "active:", CGDisplayIsActive(id) != 0,
          "vendor:", String(CGDisplayVendorNumber(id), radix: 16), "model:", String(CGDisplayModelNumber(id), radix: 16),
          "\(CGDisplayPixelsWide(id))x\(CGDisplayPixelsHigh(id))")
}
```

`NSLog` output goes to the unified log:
`log stream --predicate 'process == "clamaster"'`.

## Conventions

- Comments explain why, not what. Doc comments start with the name of the
  thing they describe (`// update applies the rule: ...`).
- `assets/AppIcon.svg` and `assets/MenuBarIcon.svg` draw the same scallop,
  with `MenuBarIcon.svg` at 16 times the scale. The menu bar ribs are thicker
  on purpose, 54.4 units where the app icon's would scale to 28.8, so the
  cutouts still read at 18 px. When changing the shape in one, change the
  other. The menu bar uses only `MenuBarIcon.svg`'s alpha channel, so its fill
  color doesn't matter.
- `README.md` quotes menu item titles and lists the safety guarantees. Keep it
  in sync with the code, and write it in the third person.

## Commits

- Use semantic commit messages: `type: subject`, where type is one of `feat`,
  `fix`, `docs`, `refactor`, `perf`, `test`, `build`, or `chore`. Write the
  subject in the imperative mood, in lowercase, with no trailing period, and
  keep it under about 60 characters.
- Keep the body concise: a few lines of plain prose saying what changed and
  why, wrapped at 72 columns. Leave out the body when the subject says it all.
- Always sign off and sign: `git commit -s -S`. If signing fails, stop and ask
  rather than committing unsigned.
