# Changelog

## Unreleased

- The network widget stays in the bar while Wi-Fi is off or not joined to a network, showing the no Wi-Fi icon, instead of disappearing
- A long next-event title under the clock is cut off with an ellipsis (keeping its start time) instead of pushing other widgets into the `+N` overflow
- Now Playing's pill fits a short title again instead of stretching to the longest a title may be, empty on the right
- Spaces dragged elsewhere in the bar show there instead of staying drawn beside the Apple logo, where they no longer shrank to fit and ran under the notch
- The battery widget shows the charger being plugged in or out, and every change of the charge, within a second or two; the system's icon was only captured again when some other menu bar item changed
- The menu bar's icons are no longer captured every 15 seconds or so with nothing changed, which kept macOS's screen recording indicator lit

## 0.6.2

- App menus: after switching between applications, the first menus (the application's own, then File, Edit) could no longer be opened, or flashed open and closed at once, until Barik was restarted; they now open every time

## 0.6.1

- Now Playing cuts a long title (and artist) off with an ellipsis instead of growing until the widget no longer fits and moves into the `+N` pill
- The Control Center widget's stand-in icon, shown until the system's icon is captured or without Screen Recording, is back to its full size
- The system menu bar is hidden again after the displays change (Screen Mirroring starting) or the space changes, where the window server could show it over the bar

## 0.6.0

- Clicks reach the bar on macOS 27 while the menu bar is auto-hidden; notification banners show over the bar, and pointing at one brings it above the bar so its close button works, all of it, from the moment the pointer reaches the banner
- While the system menu bar is revealed (pointer at the top edge), the bar slides down just below it instead of being covered
- App menus `visibility = "hover"` shows just the Apple logo (or the app's icon) until pointed at; with the logo, the menus fade in over the spaces, which fade out in place; the clock's `notification-center` click presses Globe-N (fn-N) by default, and `barik notification-center` does the same
- Status items open in a compact tray under a « chevron, like macOS's hidden menu bar items; drag one up into the bar to keep it there, and down out of the bar (or onto the chevron) to put it back; macOS's Wi-Fi, battery, sound, Control Center, clock and Now Playing items are left out while a Barik widget in the bar shows them; popups (weather's too) use Liquid Glass on macOS 26 and later
- With Screen Recording on macOS 27, the tray and the bar show the menu bar's real icons (an app's own glyph, the battery's charge and state), captured only when an item changes since each capture shows the recording indicator; without it, app icons in grayscale. New `default.controlcenter` widget: the system's indicators (the location arrow) sit small on the toggles' top right corner, and a moon on the bottom right one while a Focus such as Do Not Disturb is on
- `click-action = "system"` on the network, battery and volume widgets opens macOS's own Wi-Fi, Battery and Sound panels (Control Center when Sound isn't in the menu bar) instead of Barik's popups, centered under the widget with the system menu bar kept out of sight; the panels hold still once placed, also when a notification arrives or another panel (Wi-Fi, then Bluetooth from the tray) opens straight after, instead of shaking
- Clicking an item in the tray or the bar opens its popover just below that icon, without showing the system menu bar, and a click anywhere else closes it (menus, which can't be moved, open where the item is, still without the menu bar)
- `system-menu-bar = "hidden"` keeps macOS's menu bar invisible while Barik runs, even when the pointer reveals it; the Apple logo's body, not its leaf, lines up with the other icons
- App menus: once the Apple logo reveals them, the menus stay up for as long as the pointer is on the logo or on them, every time (not just the first), also over a just-launched app's name, so the Apple and application menus can always be clicked; the Apple logo stays while a just-launched app's menu bar is still being read, and the read is retried until it's complete
- The bar steps aside while a full-screen app is in front (a native full-screen space, or the front app covering the screen), handing the menu bar back to macOS there, and comes back as soon as the window is back to its normal size
- Closing an open Notification Center from the bar no longer reveals the system menu bar
- A widget dragged and dropped outside the bar no longer stays dimmed
- Spaces: windows hidden instead of closed no longer stay in the bar; drag a window icon onto another space to move it, or a space onto another to swap them; `space.show-empty`
- Spaces (yabai): the bar keeps following focus changes and windows moving between spaces after the widget list changes; Barik registers its own yabai signals, so no yabairc lines are needed
- Spaces: the row shrinks just enough to fit (down to 60%) instead of running under the notch when there are more spaces or windows than fit; windows an app closed but kept alive (Bitwarden) no longer show on any space; windows yabai can't focus (WhatsApp's) bring their app forward when clicked; app icons are found by process, fixing the question mark for WhatsApp
- Notch-aware layout: `notch` item, and widgets that don't fit move into a `+N` pill
- Now Playing shows any player (including browsers) when `media-control` is installed, with seeking from the popup
- Script widgets (`script.<name>`), `scripts/barik` CLI, and Zen Mode
- New widgets: `default.volume`, `default.nextmeeting`, `default.cpu`, `default.ram`, `default.netspeed`, `default.caffeinate`, `default.appmenus`, `default.statusitems`
- Time widget: `label`, per-widget `show-events`, `calendar.events-inline`; join buttons for Meet/Zoom/Teams/Webex events
- Calendar refreshes on calendar changes instead of polling and skips canceled and declined events
- External commands (yabai, AeroSpace) time out instead of freezing the bar; Escape closes popups
- Launch at Login in the right-click menu
- Barik no longer shows in the Dock or the app switcher, and its icon is an Icon Composer icon that macOS 26+ no longer shrinks onto a gray tile

## 0.5.1

> This release was supported by **ALinuxPerson** _(help with the appearance configuration, 1 issue)_, **bake** _(1 issue)_ and **Oery** _(1 issue)_

- Added yabai.path and aerospace.path config properties
- Fixed popup design
- Fixed Apple Music integration in Now Playing widget
- Added experimental appearance configuration:

```toml
### EXPERIMENTAL, WILL BE REPLACED BY STYLE API IN THE FUTURE
[experimental.background] # settings for blurred background
displayed = true          # display blurred background
height = "default"        # available values: default (stretch to full screen), menu-bar (height like system menu bar), <float> (e.g., 40, 33.5)
blur = 3                  # background type: from 1 to 6 for blur intensity, 7 for black color

[experimental.foreground] # settings for menu bar
height = "default"        # available values: default (55.0), menu-bar (height like system menu bar), <float> (e.g., 40, 33.5)
horizontal-padding = 25   # padding on the left and right corners
spacing = 15              # spacing between widgets

[experimental.foreground.widgets-background] # settings for widgets background
displayed = false                            # wrap widgets in their own background
blur = 3                                     # background type: from 1 to 6 for blur intensity
```

## 0.5.0

![Header](https://github.com/user-attachments/assets/182e7930-feb8-4e46-a691-7a54028d21a1)

> This release was supported by **AltaCursor** _([2 cups of coffee](https://ko-fi.com/mocki_toki), 3 issues)_ and **farhanmansurii** _(help with Spotify player)_

**Popup** — a new feature that allows opening an extended and interactive view of a widget (e.g., the battery charge indicator widget) by clicking on it. Currently, popups are available for the following **barik** widgets: Now Playing, Network, Battery, and Time (Calendar).

We want to make **barik** more useful, powerful, and convenient, so feel free to share your ideas in [Issues](https://github.com/mocki-toki/barik/issues/new), and contribute your work through [Pull Requests](https://github.com/mocki-toki/barik/pulls). We’ll definitely review everything!

Other changes:

- Added a new **Now Playing** widget — allowing control of music in desktop applications like Apple Music and Spotify. We welcome your suggestions for supporting other music services: https://github.com/mocki-toki/barik/issues/new
- More customization: Space key and title visibility, as well as a list of applications that will always be displayed by application name.
- Added the ability to switch windows and spaces by mouse click.
- Fixed the `calendar.show-events` config property functionality.
- Fixed screen resolution readjust
- Added auto update functionality, what's new popup

## 0.4.1

> This release was supported by **Oery** _(1 issue)_

- Fixed a display issue with the Notch.

## 0.4.0

> This release was supported by **AltaCursor** _(2 issues)_

- Added support for the `~/.barik-config.toml` configuration file.
- Added AeroSpace support 🎉.
- Fixed 24-hour time format.
- Fixed a desktop icon display issue.

## 0.3.0

- Added a network widget (Wi-Fi/Ethernet status).
- Fixed an incorrect color in the events indicator.
- Prioritized displaying events that are not all-day events.
- Added a maximum length for the focused window title.
- Updated the application icon.
- Added power plug battery status.

## 0.2.0

- Added support for a light theme.
- Added the application icon.

## 0.1.0

- Initial release.
