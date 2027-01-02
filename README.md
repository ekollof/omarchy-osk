# omarchy-osk

On-screen keyboard + virtual touchscreen pointer device for
[Omarchy](https://omarchy.org) (Hyprland + Quickshell). Turns a touchscreen
laptop/tablet into a fully usable machine without a physical keyboard: the
compositor plugin consumes all touchscreen input and re-emits it as pointer
input, while the on-screen keyboard injects text and key events into whatever
window has focus — exactly like wvkbd, but native to the Omarchy shell.

<p align="center">
  <img src="screenshot.png" width="420" alt="Omarchy tablet in portrait: the on-screen keyboard docked at the bottom, the tabbed bar applet settings panel (Keyboard/Gamepad/Pointer) open over a fastfetch terminal">
</p>

## Components

| Component | What it is |
|---|---|
| `hypr-osk/` | Hyprland compositor plugin (C++23, meson): touch→pointer emulation, a synthetic keyboard device, and a unix-socket IPC server |
| `shell/ekollof.osk/` | Quickshell overlay plugin: the visible keyboard (wvkbd-style terminal layout) |
| `shell/ekollof.osk-applet/` | Bar widget: enable/disable, show/hide, layout picker, key-repeat settings |
| `hypr/osk.lua` | Hyprland integration: plugin autostart, gesture bind, SUPER+SHIFT+K |
| `hypr/osk-toggle.sh` | Debounced toggle script |
| `vendor/hyprgrass-0.57/` | Vendored hyprgrass + wf-touch for Hyprland 0.57 (exact commits in [docs/PINS.md](docs/PINS.md)) for the edge-swipe gesture |
| `hyprpm.toml` | Optional: build the compositor plugin with `hyprpm` instead of `install.sh` |
| `pacman/99-omarchy-osk-rebuild.hook.in` | Pacman hook (installed by `install.sh`): rebuilds the compositor plugins automatically after a Hyprland upgrade |

## How it works

- **Touch → pointer**: the plugin consumes all touchscreen input and
  re-emits it as pointer input — one finger = cursor under the finger,
  tap = left click, move past a small slop = drag, still hold ≈450 ms =
  right click; two fingers = scroll on both axes (touchpad-style pixels
  with acceleration and a decaying fling on lift); two-finger pinch =
  zoom (ctrl+wheel); quick two-finger tap = right click; 3+ fingers are
  left to hyprgrass for workspace gestures.
- **Key tap → typed text**: taps inside the keyboard panel become synthetic
  clicks on the keyboard layer (keyboard focus never leaves the target
  window). Keys travel over a unix socket to the compositor plugin, which
  resolves each character against the *active* xkb keymap of its synthetic
  keyboard device and injects real evdev keycodes — compositor keybinds and
  dead-key composition just work.
- **Layouts**: any layout installed under `/usr/share/X11/xkb`
  (`LAYOUT dk`, `us(intl)`, …). The plugin dumps the letter grid of the
  active keymap to the shell, so labels always match what typing produces.
  The default comes from the session locale (`da_DK` → `dk`, …). The overlay
  follows the active XKB group of the keyboard being typed on: switching
  with Alt+Shift or `hyprctl switchxkblayout` redraws the grid to that layout
  for the session, without changing the saved default.

## Install

```bash
./install.sh
```

Builds both compositor plugins (hypr-osk + vendored hyprgrass), deploys the
shell plugins, the Hyprland glue and registers everything. Idempotent —
re-run after every edit.

`./install.sh` selects the matching hypr-osk API and vendored hyprgrass
tree and rebuilds both (it wipes the build dirs when the Hyprland version
changes, so stale objects from the old API are never reused).

`install.sh` also installs a pacman hook
(`/etc/pacman.d/hooks/99-omarchy-osk-rebuild.hook`, rendered with this
checkout's path and your username; needs root once — passwordless sudo if
available, otherwise it prompts for sudo when run from a terminal). After a
`hyprland` package upgrade the hook runs as root, drops to your user, and
rebuilds just the compositor plugins against the new headers
(`./install.sh --rebuild-plugins`) before pacman returns — so no manual
rebuild is needed, and a reboot right after the update cannot race it. The
rebuild is deployed but **not** loaded into the still-running old
compositor; it takes effect at the next session (reboot or log out/in).
Re-run `./install.sh` after moving this checkout so the hook's baked-in
path stays correct. Likewise, if newer headers are installed while the old
compositor is still running (or the running version cannot be confirmed),
a manual `./install.sh` deploys the rebuild but skips loading it.

This is **manual setup**: `omarchy plugin add` installs the shell UI only.
The compositor plugin (touch→pointer, key injection) still requires
`./install.sh` (or the hyprpm route below). `install.sh` deploys the same
plugins in its own layout and supersedes a plugin-add copy — pick one path.

**Build inputs** (exact SHAs: [docs/PINS.md](docs/PINS.md)):

- Hyprland headers matching the running compositor: **0.57.x** (`v0.57.0` /
  `0aa6745f705f2c4b0a5004eb019ef76e5bbdb426`). The plugin requires 0.57 or
  newer headers, so a Hyprland upgrade only needs a rebuild.
- meson, ninja, gcc, pkg-config; meson deps: pixman, libinput,
  wayland-server, xkbcommon, libdrm
- `glm` for vendored hyprgrass/wf-touch (must already be installed; the
  installer does not invoke the package manager)
- Vendored hyprgrass `hl-0.57.0` (commit
  `8ca1af717d5b4ea1215a781df52bcef02d7b15e6`) in
  `vendor/hyprgrass-0.57/`, with wf-touch
  `8974eb0f6a65464b63dd03b842795cb441fb6403` — already in-tree; the build does
  not clone git. The retired 0.56 tree is not supported.

`hyprpm` is an alternative route for the compositor plugin
(`hyprpm update && hyprpm add <repo-url> && hyprpm enable hypr-osk`); the
local install is the primary path and `install.sh` defers to hyprpm when it
manages a plugin. On the hyprpm route the pacman hook only reports that
`hyprpm update` is needed; it does not run it for you (that can prompt for
sudo interactively).

The repository root also carries an Omarchy shell-plugin manifest, so the
checkout validates with `omarchy plugin validate` and is discoverable for
the plugin marketplace.

## Usage

Toggle the keyboard:

- swipe up from the bottom screen edge (hyprgrass),
- SUPER+SHIFT+K,
- bar applet: keyboard icon (left-click = settings, right-click = toggle).

Touch gestures: tap = click, drag = move, hold = right click, two-finger
drag = scroll (including sideways), two-finger tap = right click, three+
fingers = hyprgrass workspace gestures. On-screen keys: hold
backspace/arrows (or any key) for auto-repeat; sticky Ctrl/Alt/Super and
one-shot shift behave phone-style.

An optional **suggestion strip** can appear above the keys: it tracks the
word being typed and offers the most frequent dictionary completions;
tapping one replaces the partial word and types a space after it (a
leading capital is kept, and an all-caps prefix commits in capitals). Enable it in the bar applet
("Word suggestions") or with `omarchy-shell ekollof.osk setPredict on`.
The word list for the active layout is loaded only while suggestions are
on. Dictionaries ship for English and the wordfreq small lists for
Danish, German, Spanish, French, Italian, Dutch, Portuguese, Swedish,
Norwegian Bokmål, Finnish and Polish, chosen from the xkb layout
including variants that change language (`ca` is French, `ca(eng)` is
English, `ch(fr)` is French). Layouts and variants with no list simply
show no strip. The tracked word is built purely from our own taps, so
the strip can go stale if you also type with a physical keyboard while
it is open. Words longer than 20 letters stop offering completions, so
accepting one cannot overflow the compositor command queue.

Settings live in `~/.config/omarchy/osk.json` (layout, repeat, fling,
pointer slop/long-press, touch swallow, word suggestions) and are editable
from the bar applet or the IPC:

```bash
omarchy-shell ekollof.osk getState
omarchy-shell ekollof.osk setLayout dk
omarchy-shell ekollof.osk setRepeat 400 60
omarchy-shell ekollof.osk setRepeatEnabled off
omarchy-shell ekollof.osk setPointer 12 450
omarchy-shell ekollof.osk toggle
```

## 2-in-1 convertibles: use autorotation

On a convertible or tablet, running an autorotation daemon is strongly
recommended. The touch mapping follows the monitor orientation, so if you
rotate the device without keeping the touch device's transform in sync with
the monitor, taps and scrolling land rotated. This is often not set up out
of the box: Omarchy does not install `iio-sensor-proxy` by default. Install
the `iio-sensor-proxy` package and run a small rotation daemon that
moves the monitor and touch transforms together (see the
[GPD Pocket 4 discussion](https://github.com/omacom/omarchy/discussions/9032)
for a working example).

## Privileged compositor surface

All touch swallowing, virtual pointer/keyboard injection, socket access
control, timers, threading and teardown live in one file:
[`hypr-osk/src/main.cpp`](hypr-osk/src/main.cpp) (protocol and access
control are in the header comment). Short map:

- **Touch → pointer**: touch callbacks only record state and schedule a
  zero-time apply timer. `applyTouches()` on the compositor idle phase
  mutates input. `SWALLOW 0` stops consuming the touchscreen (native
  `wl_touch` / Hyprland pointer emulation); toggling mid-gesture unwinds
  (button release, fling/ctrl reset, slot clear).
- **Key injection**: synthetic keyboard device `hypr-osk-vk`. `TEXT`/`KEY`/
  `MOD` map through the *active* xkb keymap and the real input pipeline.
- **Socket**: `$XDG_RUNTIME_DIR/hypr-osk.sock`, one client (a new connect
  replaces the previous). `SO_PEERCRED` requires the same uid, and
  `/proc/<pid>/exe` must realpath to the packaged `/usr/bin/quickshell`
  (root-owned, not group/world-writable). That is only a first filter:
  the compositor pins the installed omarchy-shell instance (the Wayland
  client that already owns mapped `omarchy-bar`) with a pidfd. While that
  pin is live, accept refuses any other process.
  `TEXT`/`KEY`/`MOD` additionally require that same instance to own a
  mapped `ekollof-osk` layer (visibility, not identity). Sends are
  non-blocking so a stalled client cannot pin the compositor or block
  plugin unload. `PMOVE`/`PBTN` always return `err pointer disabled`.
- **Threads**: the socket thread never calls compositor APIs. Commands go
  through a fixed ring buffer; an eventfd wakes the Wayland loop, which
  arms a 0 ms drain timer. Touch handlers likewise only schedule work.
  The gamepad reader is the same: hidraw on its own thread, apply on drain
  (`PADKEY`/`PADPTR`/`PADCHORD`/`PADWAKE`/`PADSTATE`); it never writes the
  client socket or calls compositor APIs.
- **Gamepad**: auto-starts at plugin load. Prefers Steam Controller hidraw
  (`HID_ID=` VID `28de`, PID `1302`/`1304`, report `0x42`); otherwise the
  first evdev node with `BTN_SOUTH` (Bluetooth DualSense/Xbox/8BitDo, not
  grabbed so games still see it). Allowlisted `PADMAP`/`PADBTN` from the
  pinned shell (`osk.json` `gamepadMap`). Injection is stamped `pid=0` so
  a socket client cannot forge pad events. `GAMEPAD off` parks the reader.
  `gamescope` and exclusive-fullscreen games get the pad alone (hidraw/evdev
  closed); browsers / media players keep it. The OSK overlay reopens it.
  Lizard-mode grabs are `Puck Mouse`/`Puck Keyboard` (and Steam Controller
  mouse/keyboard names) only.
- **Teardown (`PLUGIN_EXIT`)**: gamepad stop + join (releases grabs) →
  socket stop flag + wake pipe → thread join → drain eventfd source
  remove + close → bus disconnect → timer removal → key release →
  device destroy. The `.so` is unmapped after unload.

## Security

The IPC socket (`$XDG_RUNTIME_DIR/hypr-osk.sock`) can type into the focused
session, so:

- connections are validated with `SO_PEERCRED` (same uid) plus a
  realpath allowlist of the packaged `/usr/bin/quickshell` binary
  (root-owned, not group/world-writable)
- injection authority is a compositor-pinned pidfd of the session's
  omarchy-shell instance (the client that owns mapped `omarchy-bar`),
  not a caller-chosen layer namespace; a second quickshell mapping
  `ekollof-osk` is refused
- `TEXT`/`KEY`/`MOD` also require that pinned instance to own the mapped
  `ekollof-osk` layer (the panel is actually showing)
- `PMOVE`/`PBTN` are disabled (`err pointer disabled`)
- gamepad injection is local hidraw of a matching controller, not a
  socket command; enable/disable is pinned-shell only; default-on means
  "works when the pad is detected", and `GAMEPAD off` is the kill switch

## Removal

- **Pacman hook**: `sudo rm /etc/pacman.d/hooks/99-omarchy-osk-rebuild.hook`.
- **Compositor plugins**: `hyprctl plugin unload ~/.local/share/hyprland/plugins/libhypr-osk.so`
  (same for `hyprgrass.so`, full path required), then delete the `.so` files
  to make it permanent. If hyprpm manages one: `hyprpm remove hypr-osk`.
- **Shell plugins**: delete `~/.config/omarchy/plugins/ekollof.osk` and
  `~/.config/omarchy/plugins/ekollof.osk-applet` (or
  `omarchy plugin remove ekollof.osk` for a plugin-add copy), then
  `omarchy-shell shell rescanPlugins`.
- **Hyprland glue**: remove `~/.config/hypr/osk.lua`, the
  `require("hypr.osk")` line in `~/.config/hypr/hyprland.lua`, and
  `~/.config/hypr/scripts/osk-toggle.sh`.

## Development

Edit this tree, run `./install.sh`. QML changes hot-reload (restart the
shell if a stale component cache serves old code); C++ changes need
`hyprctl plugin unload <path> && hyprctl plugin load <path>` (full `.so`
path — a `hyprctl reload` keeps the old inode mapped). Socket protocol,
access control, threading and teardown: header of `hypr-osk/src/main.cpp`.
Vendored/build pins: [docs/PINS.md](docs/PINS.md).

## Tests

Portable checks live in `tests/run`: manifest parsing and entry points,
shell syntax, and the config-helper tests in `tests/osk-json-test.py`.
Run `bash tests/run`; CI runs it on every push and pull request in an Arch
container. Live Omarchy/QML and compositor checks stay in the local testing
checklist in `AGENTS.md`.

## License

MIT for this repo's code (`LICENSE`). Vendored hyprgrass keeps its upstream
BSD license (`vendor/hyprgrass-0.57/LICENSE`); wf-touch is MIT
(`vendor/hyprgrass-0.57/subprojects/wf-touch/LICENSE`).

The suggestion dictionaries are third-party data, not MIT. English
(`shell/ekollof.osk/Predict.js`) is from hermitdave/FrequencyWords, MIT
(`Predict.en-LICENSE.txt`). The other lists are derived from wordfreq
"small" lists and stay under CC BY-SA 4.0
(`Predict.wordfreq-LICENSE.txt`); that license is not changed by shipping
them next to MIT code.
