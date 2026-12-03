<p align="center"><img src="assets/AppIcon.svg" width="128" alt="Clamaster"></p>

# Clamaster

Clamshell mode for MacBooks with a failed lid sensor.

macOS turns off the built-in display when the lid is closed and an external
display is connected. If the lid sensor fails, macOS never sees the lid close,
so the built-in display stays on behind the closed lid. Clamaster is a menu bar
app that does the sensor's job: it turns off the built-in display while an
external display is connected and turns it back on when there isn't one.

A software fix for a hardware problem.

## Requirements

- macOS 13 or later
- Xcode or the Xcode Command Line Tools. Building may need macOS 14 or later:
  the icons are rendered with `NSImage`'s SVG support, which is reported to
  work from macOS 14.

## Install

```bash
make install
```

This builds `Clamaster.app`, copies it to `~/Applications`, and opens it. To
start it automatically, choose **Open at Login** from the menu bar icon.

## Usage

Clamaster runs from its menu bar icon:

- **Disable built-in display with external** pauses or resumes Clamaster.
  Pausing turns the built-in display back on.
- **Built-in display: on** or **Built-in display: off** shows whether the
  built-in display is on. It's a status line, not a button.
- **Open at Login** starts Clamaster at login. If macOS wants the login item
  approved first, it opens Login Items in System Settings.
- **Quit (turns built-in display on)** turns the built-in display back on,
  then exits.

The icon dims while Clamaster is paused.

## Safety

Clamaster never turns off the last active display. The built-in display comes
back on when:

- the last external display is disconnected
- Clamaster is paused, quits, or receives SIGTERM, SIGINT, or SIGHUP
- the user logs out or restarts

Clamaster counts every active display other than the built-in one as
external, except the placeholder macOS adds when the last display goes away.
That includes virtual and dummy displays, DisplayLink displays, and a monitor
that's switched off but still reports itself connected. While one of those is
connected, the built-in display stays off.

## How it works

Clamaster listens for display changes with `CGDisplayRegisterReconfigurationCallback`
and turns the built-in display off or on with `CGSConfigureDisplayEnabled`, a
private CoreGraphics function. Because that function is private, a future
macOS update could break Clamaster. Clamaster looks the function up when it
starts, and if it's gone, Clamaster leaves the displays alone.
