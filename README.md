<p align="center" dir="auto">
  <img src="resources/header-image.png" alt="Barik">
</p>

# barik-but-better

A fork of [barik](https://github.com/mocki-toki/barik) that replaces the macOS menu bar entirely, built for macOS 26 and 27 and Liquid Glass.

## A whole menu bar, not just a bar beside it

- **The system menu bar stays out of sight** - `system-menu-bar = "hidden"` keeps macOS's bar invisible while Barik runs, even when the pointer reaches the top edge; behind a full-screen app Barik steps aside and the system bar is back
- **App menus under the Apple logo** - The Apple logo sits where macOS draws it; point at it and the front app's real menus fade in over the spaces, then fade back out
- **A tray for menu bar icons** - Other apps' menu bar icons live in a compact tray under a « chevron, drawn as the real icons; drag one up into the bar to keep it there, and its popup opens right under it without the system bar showing
- **macOS's own panels, opened from Barik** - The Wi-Fi, battery and Control Center widgets show macOS's own icons, with every state, and open the real Wi-Fi, Battery and Control Center panels centered under the widget; the clock opens Notification Center
- **Liquid Glass throughout** - Popups, the tray and the calendar use the system's glass on macOS 26 and later
- **Notifications show over the bar** - Banners, including ones arriving while Notification Center is open, draw over the bar, and their close button stays reachable
- **Works on macOS 27** - Clicks reach the bar while the menu bar is auto-hidden, and the bar follows the menu bar's new MenuBarAgent

## More

- **Spaces that fit** - Event-driven yabai spaces (its own signals, no yabairc lines), shrink to fit beside the notch, drag a window icon onto another space to move it, or a space onto another to swap them
- **Notch-aware layout** - A `notch` item keeps widgets clear of the notch; widgets that don't fit collapse into a `+N` pill
- **Drag-and-drop widget reordering** - Drag widgets in the bar to rearrange them; the order is saved to your config
- **Now Playing for any player** - With [`media-control`](https://github.com/ungive/media-control) installed, shows browsers and every other player, with seeking
- **Claude Code and Codex usage widgets** - Rolling-window and weekly usage in a ring, with a popup of details
- **Widgets** - Next meeting with one-click join, calendar day view, weather with an hourly forecast, pomodoro, countdown, caffeinate, CPU, memory, network speed, volume and output device
- **Script widgets** - Draw any shell command's JSON output in the bar, refreshed on an interval, as a stream, or on `barik trigger`
- **Zen mode and Launch at Login** - From the right-click menu, plus the `barik` CLI
- **Light on CPU** - Event-driven updates instead of polling for music, spaces, audio and the battery

---

**barik** is a lightweight macOS menu bar replacement. If you use [**yabai**](https://github.com/koekeishiya/yabai) or [**AeroSpace**](https://github.com/nikitabobko/AeroSpace) for tiling WM, you can display the current space in a sleek macOS-style panel with smooth animations. This makes it easy to see which number to press to switch spaces.

<br>

<div align="center">
  <h3>Screenshots</h3>
  <img src="resources/preview-image-light.png" alt="Barik Light Theme">
  <img src="resources/preview-image-dark.png" alt="Barik Dark Theme">
</div>
<br>
<div align="center">
  <h3>Video</h3>
  <video src="https://github.com/user-attachments/assets/33cfd2c2-e961-4d04-8012-664db0113d4f">
</div>
    
https://github.com/user-attachments/assets/d3799e24-c077-4c6a-a7da-a1f2eee1a07f

<br>

## Requirements

- macOS 14.6+

## Quick Start

### Install via Homebrew

```sh
brew install --cask bettercoderthanyou/formulae/barik-but-better
```

### Or build from source

1. Clone the repo and build with Xcode:

```sh
git clone https://github.com/bettercoderthanyou/barik-but-better.git
cd barik-but-better
xcodebuild -scheme Barik -configuration Release build
```

2. Copy the built app to Applications:

```sh
cp -R ~/Library/Developer/Xcode/DerivedData/Barik-*/Build/Products/Release/Barik.app /Applications/
```

> **Note:** Building from source requires Xcode (not just Command Line Tools).

### Troubleshooting: "damaged and should be moved to Trash"

If macOS says the app is damaged, run this command to remove the quarantine attribute:

```sh
xattr -cr /Applications/Barik.app
```

Alternatively, you can right-click the app in Finder and select **Open** to bypass the Gatekeeper warning.

This happens because the app is not notarized with Apple. It is safe to use — you can verify by [building from source](#or-build-from-source).

### Set up your desktop

1. _(Optional)_ To display open applications and spaces, install [**yabai**](https://github.com/koekeishiya/yabai) or [**AeroSpace**](https://github.com/nikitabobko/AeroSpace) and set up hotkeys. For **yabai**, you'll need **skhd** or **Raycast scripts**. Don't forget to configure **top padding** — [here's an example for **yabai**](https://github.com/mocki-toki/barik/blob/main/example/.yabairc).

2. Hide the system menu bar in **System Settings** and uncheck **Desktop & Dock → Show items → On Desktop**.

3. Launch **barik** from the Applications folder.

4. Add **barik** to your login items for automatic startup.

**That's it!** Try switching spaces and see the panel in action. You can drag widgets to reorder them directly in the menu bar.

## Configuration

When you launch **barik** for the first time, it will create a `~/.barik-config.toml` file with an example customization for your new menu bar.

```toml
# If you installed yabai or aerospace without using Homebrew,
# manually set the path to the binary. For example:
#
# yabai.path = "/run/current-system/sw/bin/yabai"
# aerospace.path = ...

theme = "system" # system, light, dark
system-menu-bar = "hidden"        # keep macOS's menu bar invisible while Barik runs, even when revealed

[widgets]
displayed = [ # widgets on menu bar
    "default.spaces",
    "spacer",
    "default.claude-usage",
    "default.codex-usage",
    "default.pomodoro",
    "default.nowplaying",
    "default.network",
    "default.battery",
    "default.controlcenter",          # macOS's Control Center icon; opens Control Center
    "divider",
    # { "default.time" = { time-zone = "America/Los_Angeles", format = "E d, hh:mm" } },
    "default.time",
]

[widgets.default.spaces]
space.show-key = true        # show space number (or character, if you use AeroSpace)
window.show-title = true
window.title.max-length = 50

# A list of applications that will always be displayed by application name.
# Other applications will show the window title if there is more than one window.
window.title.always-display-app-name-for = ["Mail", "Chrome", "Arc"]

[widgets.default.nowplaying.popup]
view-variant = "horizontal"

[widgets.default.battery]
show-percentage = true
warning-level = 30
critical-level = 10
click-action = "popup"            # "popup" | "system": macOS's own panel (also network, volume)

[widgets.default.time]
format = "E d, J:mm"
calendar.format = "J:mm"

calendar.show-events = true
# calendar.allow-list = ["Home", "Personal"] # show only these calendars
# calendar.deny-list = ["Work", "Boss"] # show all calendars except these

[widgets.default.time.popup]
view-variant = "box"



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

Currently, you can customize the order of widgets (time, indicators, etc.) and adjust some of their settings. Soon, you’ll also be able to add custom widgets and completely change **barik**'s appearance—making it almost unrecognizable (hello, r/unixporn!).

## Widgets and options added in this fork

Add any of these ids to `widgets.displayed`. All settings are optional; defaults are shown.

```toml
[widgets]
displayed = ["default.spaces", "notch", "spacer", "default.nextmeeting", "default.volume", "default.battery", "default.time"]

[widgets.default.spaces]
space.show-empty = false          # also show spaces with no windows
window.show-title-on-notch = false # focused window title on a notched display

[widgets.default.volume]
show-percentage = false
scroll-enabled = true             # scroll over the widget to change volume
scroll-step = 5
show-input-devices = true
click-action = "popup"            # "system": macOS's Sound panel, or Control Center without one

[widgets.default.nextmeeting]     # next or current meeting with a Join button
only-meetings = true              # only events with a Meet/Zoom/Teams/Webex link
lookahead-hours = 12
max-title-length = 30

[widgets.default.time]
label = "LON"                     # dimmed text before the time, for a second clock with time-zone
# show-events = false             # overrides calendar.show-events for this widget
click-action = "calendar"         # "calendar" | "notification-center"

[keybinds.notifications]         # what "notification-center" presses (needs Accessibility);
keyCode = 45                      # defaults to Globe-N (fn-N), macOS's own shortcut
flags = ["fn"]                    # "fn" | "cmd" | "opt" | "ctrl" | "shift"

[widgets.default.time.calendar]
events-inline = false             # next event left of the clock; click joins its meeting

[widgets.default.nowplaying]
# media-control-path = "~/bin/media-control"  # only outside /opt/homebrew/bin and /usr/local/bin

[widgets.default.caffeinate]      # keep the Mac awake; the display can still sleep
click-action = "toggle"           # "toggle" | "popup"; Option-click does the other
keep-display-awake = false
show-remaining = true
durations = [15, 30, 60, 120]

[widgets.default.cpu]
warning-level = 70
critical-level = 90
update-interval = 2

[widgets.default.ram]
display = "percentage"            # "percentage" | "used"
update-interval = 2

[widgets.default.netspeed]
interface = "auto"
layout = "stacked"                # "stacked" | "inline"
update-interval = 2

[widgets.default.appmenus]        # front app's menus (needs Accessibility)
visibility = "always"             # "always" | "hover" | "click"; until revealed, hover shows just the
                                  # Apple logo (or the app's icon), click the app's icon; spaces step aside
max-menus = 8
show-apple-menu = false           # Apple menu, always shown

[widgets.default.statusitems]     # menu bar icons in a tray behind a « chevron (needs Accessibility)
show-system-items = true          # macOS's own items, except those a Barik widget in the bar shows (Wi-Fi, battery, sound, Control Center, clock, Now Playing)
icon-size = 16                    # stand-in icons; with Screen Recording the tray, the network, battery,
                                  # volume and Control Center widgets show the menu bar's real icons

[zen]
hide = ["default.weather"]        # widgets hidden while Zen Mode is on (right-click menu or `barik zen`)
```

CPU, memory and network sampling pauses while the bar is hidden or the Mac sleeps, and only runs while one of those widgets is shown.

### Script widgets

Any `script.<name>` in `widgets.displayed` runs a shell command and draws the JSON it prints:

```toml
[widgets.script.uptime]
command = "~/.config/barik/uptime.sh"
mode = "interval"        # "interval" | "stream" (one JSON document per output line)
interval = 60            # seconds; 0 = only at start, on events and after clicks
timeout = 10
events = ["uptime_change"]
```

```json
{"items":[{"icon":"clock","label":"3 days","color":"green","style":"pill",
  "click":"open -b com.apple.ActivityMonitor","popup":["plain row",{"icon":"sf:gear","label":"Settings"}]}]}
```

`icon` takes an SF Symbol name, `sf:<symbol>`, `text:<chars>` (emoji work), or `app:<bundle id>`. `color` takes a name (`accent`, `red`, `green`, …) or `#rrggbb`. The command gets `BARIK_WIDGET` and `BARIK_EVENT` in its environment. A failing command shows a ⚠ with its error instead of breaking the bar.

`scripts/barik` talks to the running app:

```sh
scripts/barik trigger <event>   # re-run script widgets listening for <event>
scripts/barik reload            # reload the config file
scripts/barik zen [on|off]      # toggle Zen Mode
```

## Future Plans

I'm not planning to stick to minimal functionality—exciting new features are coming soon! The roadmap includes full style customization, the ability to create custom widgets or extend existing ones, and a public **Store** where you can share your styles and widgets.

Soon, you'll also be able to place widgets not just at the top, but at the bottom, left, and right as well. This means you can replace not only the menu bar but also the Dock! 🚀

## What to do if the currently playing song is not displayed in the Now Playing widget?

Install [`media-control`](https://github.com/ungive/media-control) (`brew install media-control`). Barik picks it up automatically and then shows whatever Control Center shows, including browsers.

Without it, the Now Playing widget supports:

1. Spotify (requires the desktop application)
2. Apple Music (requires the desktop application)

## Where Are the Menu Items?

[#5](https://github.com/mocki-toki/barik/issues/5), [#1](https://github.com/mocki-toki/barik/issues/1)

Add the `default.appmenus` widget to show the front app's menus in the bar, and `default.statusitems` for other apps' menu bar icons. Both need the Accessibility permission. You can still move the mouse to the top of the screen to reveal the system menu bar.

## Contributing

Contributions are welcome! Please feel free to submit a PR.

## License

[MIT](LICENSE)

## Trademarks

Apple and macOS are trademarks of Apple Inc. This project is not connected to Apple Inc. and does not have their approval or support.

## Stars

[![Stargazers over time](https://starchart.cc/bettercoderthanyou/barik-but-better.svg?variant=adaptive)](https://starchart.cc/bettercoderthanyou/barik-but-better)
