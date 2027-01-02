# Sticky42 for Mac

Simple sticky notes for macOS. Radically simple, plain text only,
and everything stays on your Mac: no account, no cloud, no tracking.

Sticky42 is also available for Windows:
[Sticky42 in the Microsoft Store](https://apps.microsoft.com/detail/9n81dgmqbzqt)

<!-- Screenshots coming soon. -->

## Features

- Click the menu-bar icon for a new sticky, right-click it for
  the menu. Or create a sticky from anywhere with
  **Control-Option-N** (customizable), or from your clipboard
  with **Control-Option-V**.
- Select text in any app, right-click, and choose
  **Services → Create Sticky42 Note** to turn the selection into a
  sticky. Tip: give that service its own shortcut in System
  Settings → Keyboard → Keyboard Shortcuts → Services → Text →
  **Create Sticky42 Note** — double-click “none”, then press a
  shortcut, for example **Control-Option-S**. After that, select
  text anywhere and press your shortcut: the sticky appears with
  no menu and no copying.
- Seven muted colors, plain text with clickable links
  (Command-click opens a link).
- Pin a sticky to keep it always on top, even over full-screen apps.
- The X only hides a sticky; manual deletion asks first, while
  a self-delete timer deletes without asking when its time is up
  (editing a sticky shortly before expiry postpones it until
  two minutes after the last edit).
- The clock in a sticky's header sets a self-delete timer
  (10 minutes to 1 week): when the time is up, the sticky is
  deleted permanently, even if Sticky42 was not running in
  between. The remaining time shows in the header and the
  overview, and the timer can be changed or switched off any time.
- Hide all / show all, an overview with search, and stickies that
  remember their position, size, color and pin state across restarts.
- Lives in the menu bar (left click: new sticky, right click:
  menu), optionally launches at login.
- Local storage only. Nothing leaves your Mac.

Deliberately not included: sync, Markdown, images, reminders, AI.
Sticky42 does one thing and stays out of the way.

## Requirements

- macOS 14 Sonoma or later
- Apple Silicon or Intel (Universal Binary)

## Building

Open `Sticky42.xcodeproj` in Xcode and press Play. To sign with your
own team, copy `Config/LocalSigning.xcconfig.example` to
`Config/LocalSigning.xcconfig` and put your Team ID in it once; the
file is git-ignored and survives every pull. Please do not pick the
team in Signing & Capabilities afterwards, Xcode would write it into
the project file.

The app icon is generated from `Scripts/generate_app_icon.py` during
the build; the generated PNGs are not committed.

## Privacy

See [PRIVACY.md](PRIVACY.md). Short version: Sticky42 stores your
stickies in a local file on your Mac and makes no network requests.

## Support

Questions and bug reports: [GitHub Issues](https://github.com/agentfortytwo/sticky42-mac/issues)

## License

© 2026 AgentFortyTwo. All rights reserved.
