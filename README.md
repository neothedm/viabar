# ViaBar

A small native macOS app for configuring VIA keyboards and SIDE-KEYBOARD macro
pads, and for turning their keys into shortcuts that run scripts. It lives in
the menu bar, with a full window for editing.

It talks to the devices directly over USB HID. You don't need a browser, the
VIA web app or the vendor's Windows software.

> Built and tested with an **Epomaker Split 70** (VIA) and a **SIDE-KEYBOARD
> 10-key pad with two knobs** (SDINNOVATION, USB `6d82:dc83`). Other VIA
> keyboards should work if you give ViaBar their VIA definition. Other pad
> layouts come from the vendor's model list and haven't been checked on real
> hardware.

## Features

**VIA keyboards**
- Keymap editor for every layer, with keycap labels and v12 keycodes
  (QMK basics, layers, media, mouse, lighting and custom keycodes).
- Lighting controls built from the keyboard's VIA definition menus
  (effect, brightness, speed, colour).
- Profiles: save the whole keymap and lighting to a file and apply it later,
  from the window or the menu bar.
- Remembers lighting. Some keyboards restart when the Mac sleeps (for example
  through a dock) and come back with their old effect. ViaBar notices the
  restart from the keyboard's uptime and puts your lighting back.

**SIDE-KEYBOARD pads**
- Edit every key and knob (press, turn left and turn right): keystrokes with
  modifiers, media keys, mouse actions, or "do nothing".
- Switch between the pad's onboard profiles and name them.
- Lighting modes and per-key colours.
- Pad backups: save all the onboard profiles, the lighting and the key
  colours to a file, and restore them later. A restore only writes what
  changed, because each write goes to the pad's flash.

**Actions**
- An action runs a shell command or an Apple Shortcut when its global hotkey
  is pressed. Assign an action to a pad key and ViaBar picks a free hotkey
  (`⌃⌥⇧F13`, `F16`–`F20`, …) and writes it to the pad.
- An optional HUD shows the command's output, or fixed text, on screen.
- You choose what happens if the key is pressed while the command is still
  running: run again, wait, ignore the press, or restart.
- **Key lights**: a pad key's colour can follow the state of its action, for
  example amber when a lamp is on and dark when it's off. Scripts report state
  by printing `@state <name>`, a status command checks it now and then, and
  any other program can set it with `viabar state "<action>" <state>`.

**App**
- Menu bar: profile switching, the lighting effect, and Open at Login.
- Settings are plain JSON files under `~/.config/viabar`. ViaBar watches
  them, so changes you make by hand show up straight away.

## Requirements

- macOS 15 or later, on Apple silicon or Intel.
- Swift 6 toolchain. Full Xcode is preferred because the SwiftUI macro plugins
  ship with it; `build.sh` uses it automatically when it's in `/Applications`.

## Build and install

```sh
./build.sh              # builds build/ViaBar.app and installs it to ~/Applications
./build.sh --no-install # build only
```

The app is signed ad hoc, so it runs locally without a developer certificate.
If ViaBar is running, `build.sh` quits it and starts the new build.

The first time ViaBar talks to a keyboard, macOS may ask for **Input
Monitoring** permission (System Settings → Privacy & Security).

### Command line

The app binary also works as a small CLI. A wrapper script on your `PATH` is
handy:

```sh
#!/bin/sh
exec "$HOME/Applications/ViaBar.app/Contents/MacOS/ViaBar" "$@"
```

```
viabar state "<action name>" <state>   # set an action's state (key light colour)
viabar login on|off                    # open ViaBar at login
```

## Configuration

Everything lives in `~/.config/viabar` (or `$XDG_CONFIG_HOME/viabar`):

```
config.json                        app-wide settings
actions/<name>.json                one file per action
keyboards/
  342d-e491-epomaker-split70/      one folder per device: vendor-product-name
    keyboard.json                  device state (remembered lighting, profile names…)
    definition.json                optional VIA definition, overrides the built-in one
    profiles/<name>.json           saved profiles or pad backups
```

A device's folder is matched by its `vvvv-pppp` USB ID prefix, so you can
rename the rest of the folder name. **Show Config Folder** in the menu bar
opens it in Finder.

### Adding a VIA keyboard

ViaBar has the Split 70 definition built in. For another keyboard, use **Add
VIA Keyboard…** and pick its VIA definition JSON, or put the file at
`keyboards/<vvvv-pppp-name>/definition.json`. You can find definitions in the
[VIA keyboards repository](https://github.com/the-via/keyboards) or get them
from the keyboard's maker.

### Action file

```jsonc
{
  "name": "Desk lamp",
  "run": { "shell": "~/bin/lamp.sh toggle" },      // or { "shortcut": "Name", "input": "…" }
  "hotkey": "ctrl+alt+shift+F13",
  "whileRunning": "run-again",                     // run-again | wait | ignore | restart
  "hud": { "enabled": true, "title": "Lamp", "source": "output" },
  "colors": { "on": "#FFB000" },                   // key colour per state; other states are dark
  "status": { "shell": "~/bin/lamp.sh status", "every": 60 }
}
```

- Shell commands run with `zsh` from your home folder. `~/.bin`, `~/bin`,
  `~/.local/bin` and Homebrew are added to `PATH`.
- With `"source": "output"`, the HUD shows the command's last output line.
  A line in the form `Big|small` shows as a large value with a caption.
- Output lines that start with `@` don't appear on the HUD. `@state <name>`
  sets the action's state, which sets the key colour.
- `status` is checked at the interval set by `every` (in seconds, minimum 5),
  after the Mac wakes, and after each run that didn't print `@state`. Actions
  that share a status command share its result, which suits a group of keys
  like "input: Mac / DP / HDMI".

Example status script:

```sh
#!/bin/sh
# lamp.sh: toggle / status for a smart lamp
case "$1" in
  toggle) curl -s … && echo "On|Lamp" && echo "@state on" ;;
  status) curl -s … | grep -q '"on"' && echo "@state on" || echo "@state off" ;;
esac
```

## How it works

| Area | Files |
| ---- | ----- |
| VIA over raw HID (usage page `0xFF60`, 32-byte reports) | `Sources/ViaBar/VIA/` |
| VIA definitions, KLE layout parsing, keycode tables | `Sources/ViaBar/Definition/` |
| Device discovery, per-device state, profiles, config files | `Sources/ViaBar/Model/` |
| SIDE-KEYBOARD pad protocol (usage page `0xFF00`, 64-byte reports) | `Sources/ViaBar/SDPad/` |
| Actions, global hotkeys (Carbon), key lights | `Sources/ViaBar/Actions/` |
| SwiftUI window and menu bar | `Sources/ViaBar/UI/` |
| Throwaway HID probing tools used during development | `probe/` |

Notes:
- VIA requests are serialised, one at a time, and each has a timeout. The
  lighting watch reads four values every 30 seconds.
- Every pad write goes to its flash, so ViaBar writes only what changed and
  waits briefly before writing colour and lighting changes.
- `F14` and `F15` aren't used as hotkeys because macOS treats them as
  brightness keys.

## Credits

- [VIA](https://www.caniusevia.com/) and [QMK](https://qmk.fm/) for the
  protocol and keycodes. The bundled Epomaker Split 70 definition is the
  keyboard's published VIA definition.
- The SIDE-KEYBOARD protocol was documented by
  [rickskelton/sd-macro-pad](https://github.com/rickskelton/sd-macro-pad) and
  [parsaj-dev/sdcx-keypad](https://github.com/parsaj-dev/sdcx-keypad), and
  ViaBar has its own implementation of it.

ViaBar is an independent project. It isn't affiliated with VIA, QMK,
Epomaker or SDINNOVATION.

## License

[MIT](LICENSE). The bundled VIA keyboard definition
(`Resources/Epomaker_Split70.json`) belongs to its authors.
