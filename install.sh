#!/bin/bash
# Build and deploy the omarchy-osk bundle:
#   hypr-osk           (compositor plugin, C++)  -> ~/.local/share/hyprland/plugins/
#   hyprgrass          (vendored edge gestures)  -> ~/.local/share/hyprland/plugins/
#   ekollof.osk        (Quickshell overlay)      -> ~/.config/omarchy/plugins/
#   ekollof.osk-applet (bar widget)              -> ~/.config/omarchy/plugins/
#   hypr/osk.lua       (plugin load, gesture, keybind)
#   hypr/osk-toggle.sh                           -> ~/.config/hypr/scripts/
#   udev/99-omarchy-osk-steam-controller.rules   -> /etc/udev/rules.d/
#     (gamepad hidraw access; needs root once, install.sh uses
#     passwordless sudo when available and otherwise prints the commands)
#   pacman/99-omarchy-osk-rebuild.hook.in        -> /etc/pacman.d/hooks/
#     (rendered with this checkout's path/user; rebuilds the compositor
#     plugins after a Hyprland package upgrade — same sudo pattern)
#
# --rebuild-plugins: build/publish only the compositor .so files (the
# pacman hook calls this). Skips QML/glue/shell registration entirely.
#
# Idempotent: safe to re-run after every edit. The shell hot-reloads plugin
# code, but a stale component cache can serve old QML — run `omarchy restart
# shell` if changes don't land.
#
# Tools are invoked by absolute path (PATH is reset). Destinations are
# created/replaced only when they are directories/files owned by this uid
# and not symlinks; files are published via temp + rename.

set -euo pipefail
umask 022
export PATH=/usr/bin:/bin
export LC_ALL=C

# DIR is this script's own location, symlink-resolved: the pacman hook
# baked in step 2c (and every $DIR-relative build/deploy path) must name
# the real checkout even when install.sh is run via a symlink or PATH.
DIR=$(/usr/bin/dirname "$(/usr/bin/readlink -f -- "${BASH_SOURCE[0]}")")
UID_SELF=$(/usr/bin/id -u)

# Parsed before need() so a bad flag fails fast without touching anything.
REBUILD_PLUGINS=0
for arg in "$@"; do
  case "$arg" in
    --rebuild-plugins) REBUILD_PLUGINS=1 ;;
    *) echo "usage: $0 [--rebuild-plugins]" >&2; exit 2 ;;
  esac
done

need() {
  local p=$1
  [[ -x $p ]] || { echo "missing executable: $p" >&2; exit 1; }
}

need /usr/bin/meson
need /usr/bin/install
need /usr/bin/cp
need /usr/bin/rm
need /usr/bin/mv
need /usr/bin/mkdir
need /usr/bin/mktemp
need /usr/bin/stat
need /usr/bin/dirname
need /usr/bin/readlink
need /usr/bin/id
need /usr/bin/grep
need /usr/bin/sed
need /usr/bin/cmp
need /usr/bin/python3

hyprpm_has() {
  [[ -x /usr/bin/hyprpm ]] || return 1
  /usr/bin/hyprpm list 2>/dev/null | /usr/bin/grep -q -- "$1"
}

HYPR_OSK_MANAGED=0
HYPRGRASS_MANAGED=0
if hyprpm_has hypr-osk; then
  HYPR_OSK_MANAGED=1
fi
if hyprpm_has hyprgrass; then
  HYPRGRASS_MANAGED=1
fi

HYPRLAND_VERSION=""
if (( HYPR_OSK_MANAGED == 0 || HYPRGRASS_MANAGED == 0 )); then
  need /usr/bin/pkg-config
  if ! HYPRLAND_VERSION=$(/usr/bin/pkg-config --modversion hyprland 2>/dev/null); then
    echo "missing hyprland pkg-config; install Hyprland headers first" >&2
    exit 1
  fi
  if ! /usr/bin/pkg-config --atleast-version=0.57.0 hyprland; then
    echo "Hyprland 0.57 or newer headers are required" >&2
    exit 1
  fi
fi

# Building against newer headers while the old compositor is still running is
# the normal post-upgrade, pre-reboot state. Deploy the rebuild, but never load
# it into the mismatched compositor or one whose version could not be
# confirmed (no/stale instance signature), or reload its config into a clash.
RUNNING_HYPRLAND_VERSION=""
LIVE_LOAD=1
if [[ -n $HYPRLAND_VERSION && -x /usr/bin/hyprctl ]]; then
  RUNNING_HYPRLAND_VERSION=$(/usr/bin/hyprctl version 2>/dev/null | /usr/bin/sed -n '1s/^Hyprland \([^- ]*\).*/\1/p' || true)
  if [[ $RUNNING_HYPRLAND_VERSION != "$HYPRLAND_VERSION" ]]; then
    LIVE_LOAD=0
  fi
fi

# Reconfigure an existing build directory so a Hyprland upgrade re-evaluates
# the headers before building. A version change wipes it: the source selects
# the compositor API with __has_include, so the old objects must not be reused.
meson_build() {
  local src=$1 build=$2
  local stamp="$build/.hyprland-version" old_version=""
  if [[ -f $stamp ]]; then
    old_version=$(<"$stamp")
  fi
  if [[ -d $build && -n $old_version && $old_version != "$HYPRLAND_VERSION" ]]; then
    echo "Hyprland changed ($old_version -> $HYPRLAND_VERSION): rebuilding ${build##*/}"
    /usr/bin/rm -rf "$build"
  fi
  if [[ -d $build ]]; then
    /usr/bin/meson setup --reconfigure "$build" "$src" >/dev/null
  else
    /usr/bin/meson setup "$build" "$src" >/dev/null
  fi
  /usr/bin/meson compile -C "$build"
  printf '%s\n' "$HYPRLAND_VERSION" > "$stamp"
}

ensure_user_dir() {
  local d=$1
  if [[ -z $d || $d == / ]]; then
    echo "refusing directory: $d" >&2
    exit 1
  fi
  if [[ -L $d ]]; then
    echo "refusing symlink directory: $d" >&2
    exit 1
  fi
  if [[ -d $d ]]; then
    if [[ $d == "$HOME" || $d == "$HOME"/* ]]; then
      local ou
      ou=$(/usr/bin/stat -c '%u' "$d")
      if [[ $ou != "$UID_SELF" ]]; then
        echo "refusing directory owned by uid $ou: $d" >&2
        exit 1
      fi
    fi
    return 0
  fi
  if [[ -e $d ]]; then
    echo "not a directory: $d" >&2
    exit 1
  fi
  ensure_user_dir "$(/usr/bin/dirname "$d")"
  /usr/bin/mkdir -m 755 "$d"
}

publish_file() {
  local src=$1 dest=$2 mode=$3
  [[ -f $src && ! -L $src ]] || { echo "refusing source: $src" >&2; exit 1; }
  local parent
  parent=$(/usr/bin/dirname "$dest")
  ensure_user_dir "$parent"
  if [[ -L $dest ]]; then
    echo "refusing to overwrite symlink: $dest" >&2
    exit 1
  fi
  if [[ -e $dest ]]; then
    [[ -f $dest ]] || { echo "refusing non-file destination: $dest" >&2; exit 1; }
    local ou
    ou=$(/usr/bin/stat -c '%u' "$dest")
    if [[ $ou != "$UID_SELF" ]]; then
      echo "refusing file owned by uid $ou: $dest" >&2
      exit 1
    fi
  fi
  local tmp
  tmp=$(/usr/bin/mktemp "$parent/.osk.XXXXXX")
  /usr/bin/install -m "$mode" "$src" "$tmp"
  if [[ -L $tmp ]]; then
    /usr/bin/rm -f -- "$tmp"
    echo "temp path became a symlink: $tmp" >&2
    exit 1
  fi
  /usr/bin/mv -T -- "$tmp" "$dest"
}

publish_tree() {
  local src=$1 dest=$2
  [[ -d $src && ! -L $src ]] || { echo "refusing source tree: $src" >&2; exit 1; }
  local parent
  parent=$(/usr/bin/dirname "$dest")
  ensure_user_dir "$parent"
  if [[ -L $dest ]]; then
    echo "refusing to overwrite symlink: $dest" >&2
    exit 1
  fi
  if [[ -e $dest ]]; then
    [[ -d $dest ]] || { echo "refusing non-directory destination: $dest" >&2; exit 1; }
    local ou
    ou=$(/usr/bin/stat -c '%u' "$dest")
    if [[ $ou != "$UID_SELF" ]]; then
      echo "refusing directory owned by uid $ou: $dest" >&2
      exit 1
    fi
  fi
  local tmp bak
  tmp=$(/usr/bin/mktemp -d "$parent/.osk.XXXXXX")
  /usr/bin/cp -a --no-dereference -- "$src"/. "$tmp"/
  if [[ -d $dest ]]; then
    bak=$(/usr/bin/mktemp -d "$parent/.osk-old.XXXXXX")
    /usr/bin/mv -T -- "$dest" "$bak"
    /usr/bin/mv -T -- "$tmp" "$dest"
    /usr/bin/rm -rf -- "$bak"
  else
    /usr/bin/mv -T -- "$tmp" "$dest"
  fi
}

# 1+2. Build the compositor plugin and install it where Hyprland plugins
# live — unless hyprpm manages it (see hyprpm.toml): then its copy wins and
# a flat copy here would fight it (rebuild with: hyprpm update).
OSK_SO="$HOME/.local/share/hyprland/plugins/libhypr-osk.so"
OSK_LOCAL_BUILT=0
if (( HYPR_OSK_MANAGED )); then
  echo "hypr-osk is hyprpm-managed: skipping the local build (rebuild with: hyprpm update)."
else
  meson_build "$DIR/hypr-osk" "$DIR/hypr-osk/build"
  publish_file "$DIR/hypr-osk/build/libhypr-osk.so" "$OSK_SO" 644
  OSK_LOCAL_BUILT=1
fi

# 3. Build the vendored hyprgrass (edge-swipe gesture) the same way: upstream
# horriblename/hyprgrass + wf-touch, pinned in docs/PINS.md (no git clone).
# Skip when hyprpm manages it instead. glm must already be installed.
GRASS_SO="$HOME/.local/share/hyprland/plugins/hyprgrass.so"
GRASS_LOCAL_BUILT=0
if (( HYPRGRASS_MANAGED )); then
  echo "hyprgrass is hyprpm-managed: skipping the vendored build (rebuild with: hyprpm update)."
else
  GRASS_DIR="$DIR/vendor/hyprgrass-0.57"
  if [[ -x /usr/bin/pacman ]] && ! /usr/bin/pacman -Q glm >/dev/null 2>&1; then
    echo "warning: glm missing (pacman -Q glm); skipping vendored hyprgrass. Install glm and re-run." >&2
  else
    meson_build "$GRASS_DIR" "$GRASS_DIR/build"
    publish_file "$GRASS_DIR/build/src/libhyprgrass.so" "$GRASS_SO" 644
    GRASS_LOCAL_BUILT=1
  fi
fi

# Rebuild-only mode (pacman hook): the .so files above are the whole job.
# Never load into a mismatched running compositor (LIVE_LOAD=0 after an
# upgrade); when versions match, remap both locally-built plugins like the
# full install does. hyprgrass must be remapped too: publishing a new
# hyprgrass.so replaces the file on disk but leaves the running compositor
# with the old inode mapped (or unloaded entirely) — the edge swipe then
# silently stops working until the next session.
if (( REBUILD_PLUGINS )); then
  echo "omarchy-osk compositor plugins rebuilt for Hyprland ${HYPRLAND_VERSION:-unknown}."
  if [[ "$LIVE_LOAD" == 0 ]]; then
    echo "Running compositor is ${RUNNING_HYPRLAND_VERSION:-unknown}: rebuilt plugins load at the next Hyprland session (reboot or log out/in)."
  elif [[ -x /usr/bin/hyprctl ]]; then
    if [[ "$GRASS_LOCAL_BUILT" == 1 ]]; then
      /usr/bin/hyprctl plugin unload "$GRASS_SO" >/dev/null 2>&1 || true
      /usr/bin/hyprctl plugin load "$GRASS_SO" >/dev/null 2>&1 || true
    fi
    if [[ "$OSK_LOCAL_BUILT" == 1 ]]; then
      /usr/bin/hyprctl plugin unload "$OSK_SO" >/dev/null 2>&1 || true
      /usr/bin/hyprctl plugin load "$OSK_SO" >/dev/null 2>&1 || true
    fi
    if [[ "$GRASS_LOCAL_BUILT" == 1 ]]; then
      # Re-run osk.lua so the hyprgrass edge bind registers against the
      # freshly loaded plugin (no-op if it was already loaded).
      /usr/bin/hyprctl reload >/dev/null 2>&1 || true
    fi
  fi
  exit 0
fi

# 2b. hidraw/input access for the Steam Controller Puck (gamepad reader).
# Its hidraw nodes carry no ID_INPUT tag, so logind ignores them and they
# stay root-only: without this rule the plugin can never open report 0x42
# and gamepad control never enables. Needs root once; without it only
# standard evdev pads work. Re-applied live via trigger, no replug needed.
UDEV_SRC="$DIR/udev/99-omarchy-osk-steam-controller.rules"
UDEV_DEST="/etc/udev/rules.d/99-omarchy-osk-steam-controller.rules"
if [[ -f $UDEV_SRC ]]; then
  if [[ -f $UDEV_DEST ]] && /usr/bin/cmp -s "$UDEV_SRC" "$UDEV_DEST"; then
    : # rule already installed
  elif [[ -x /usr/bin/sudo ]] && /usr/bin/sudo -n true 2>/dev/null; then
    /usr/bin/sudo /usr/bin/install -m 644 "$UDEV_SRC" "$UDEV_DEST"
    /usr/bin/sudo /usr/bin/udevadm control --reload-rules
    /usr/bin/sudo /usr/bin/udevadm trigger --subsystem-match=hidraw --subsystem-match=input --action=change
  else
    echo "warning: cannot install $UDEV_DEST without root; gamepad hidraw stays root-only." >&2
    echo "run once:" >&2
    echo "  sudo install -m 644 \"$UDEV_SRC\" \"$UDEV_DEST\"" >&2
    echo "  sudo udevadm control --reload-rules" >&2
    echo "  sudo udevadm trigger --subsystem-match=hidraw --subsystem-match=input --action=change" >&2
  fi
fi

# 2c. pacman hook: rebuild the compositor plugins when Hyprland upgrades.
# The hook must name this checkout and this user (alpm runs it as root; it
# drops privileges via runuser), so install.sh renders the template rather
# than shipping a static hook: @OSK_DIR@ is $DIR above — wherever this
# script actually lives, resolved at render time. alpm splits Exec on
# whitespace with no shell, so checkout path/username characters outside a
# safe allowlist cannot be represented: warn and skip in that case.
HOOK_TEMPLATE="$DIR/pacman/99-omarchy-osk-rebuild.hook.in"
HOOK_DEST="/etc/pacman.d/hooks/99-omarchy-osk-rebuild.hook"
if [[ -f $HOOK_TEMPLATE ]]; then
  OSK_USER=$(/usr/bin/id -un)
  HOOK_OK=1
  for value in "$DIR" "$HOME" "$OSK_USER"; do
    case "$value" in
      *[!A-Za-z0-9_@%+=:,./-]*) HOOK_OK=0 ;;
    esac
  done
  if (( HOOK_OK == 0 )); then
    echo "warning: checkout path or username contains characters an alpm hook cannot represent; cannot install the pacman rebuild hook. Hyprland upgrades will need a manual ./install.sh." >&2
  else
    # Render in memory and pipe stdout into `sudo install /dev/stdin`:
    # never copy — or ask the user to copy — a persistent user-writable
    # file as root; a substituted hook there would execute as root on the
    # next pacman transaction. No rendered copy is kept on disk (the temp
    # file below is only for the cmp check and is deleted). Without
    # passwordless sudo, fall back to an interactive `sudo -v` prompt
    # when run from a terminal; never to a root copy of a staged file.
    hook_text=$(/usr/bin/python3 - "$HOOK_TEMPLATE" "$OSK_USER" "$HOME" "$UID_SELF" "$DIR" <<'PY'
import sys
from pathlib import Path
src, user, home, uid, checkout = sys.argv[1:6]
text = Path(src).read_text(encoding="utf-8")
for token, value in (("@OSK_DIR@", checkout), ("@OSK_USER@", user),
                     ("@OSK_HOME@", home), ("@OSK_UID@", uid)):
    text = text.replace(token, value)
if "@OSK_" in text:
    sys.stderr.write("unrendered token in pacman hook template\n")
    sys.exit(1)
sys.stdout.write(text)
PY
    )
    hook_tmp=$(/usr/bin/mktemp)
    printf '%s\n' "$hook_text" > "$hook_tmp"
    if [[ -f $HOOK_DEST ]] && /usr/bin/cmp -s "$hook_tmp" "$HOOK_DEST"; then
      : # hook already installed for this checkout/user
    elif [[ -x /usr/bin/sudo ]] && { /usr/bin/sudo -n true 2>/dev/null || { [[ -t 0 && -t 1 ]] && /usr/bin/sudo -v; }; }; then
      /usr/bin/sudo /usr/bin/mkdir -p /etc/pacman.d/hooks
      printf '%s\n' "$hook_text" | /usr/bin/sudo /usr/bin/install -m 644 /dev/stdin "$HOOK_DEST"
    else
      echo "warning: cannot install $HOOK_DEST without root; Hyprland upgrades will not auto-rebuild the plugins." >&2
      echo "re-run ./install.sh from a terminal to install it (it prompts for sudo once)." >&2
    fi
    /usr/bin/rm -f -- "$hook_tmp"
  fi
fi

# 4. Deploy the shell plugins. console.log is not part of a release
# install: Quickshell has no compile step, so the deploy filter deletes
# those calls unless this meson build was configured with debug info
# (-DHYPR_OSK_DEBUG). A missing build dir is treated as release.
QML_LOG_MODE=release
if [[ -f $DIR/hypr-osk/build/compile_commands.json ]] &&
  /usr/bin/grep -q -- '-DHYPR_OSK_DEBUG' "$DIR/hypr-osk/build/compile_commands.json"; then
  QML_LOG_MODE=debug
fi
ensure_user_dir "$HOME/.config/omarchy/plugins"
for p in ekollof.osk ekollof.osk-applet; do
  publish_tree "$DIR/shell/$p" "$HOME/.config/omarchy/plugins/$p"
  /usr/bin/python3 "$DIR/hypr-osk/qml_debug_logs.py" --mode "$QML_LOG_MODE" \
    "$HOME/.config/omarchy/plugins/$p"
done

# 5. Deploy the Hyprland integration
publish_file "$DIR/hypr/osk-toggle.sh" "$HOME/.config/hypr/scripts/osk-toggle.sh" 755
publish_file "$DIR/hypr/osk.lua" "$HOME/.config/hypr/osk.lua" 644
HYPRLAND="$HOME/.config/hypr/hyprland.lua"
if [[ -L $HYPRLAND ]]; then
  echo "refusing to edit symlink: $HYPRLAND" >&2
  exit 1
fi
if [[ -f $HYPRLAND ]]; then
  ou=$(/usr/bin/stat -c '%u' "$HYPRLAND")
  if [[ $ou != "$UID_SELF" ]]; then
    echo "refusing to edit file owned by uid $ou: $HYPRLAND" >&2
    exit 1
  fi
  # Crash-safe insert of require("hypr.osk"): exclusive flock, durable backup
  # announced before any edit, complete write loops to a same-dir staging
  # file, identity revalidation, then atomic rename. The live file is never
  # truncated. Leftover staging is discarded on the next run.
  need /usr/bin/python3
  /usr/bin/python3 - "$HYPRLAND" <<'PY'
import fcntl, os, stat, sys, time

path = sys.argv[1]
uid = os.getuid()
max_size = 1_000_000

def die(msg, code=1):
    sys.stderr.write(msg + "\n")
    sys.exit(code)

def read_all(fd, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = os.read(fd, n - len(buf))
        if not chunk:
            break
        buf.extend(chunk)
    return bytes(buf)

def write_all(fd, data):
    view = memoryview(data)
    while view:
        n = os.write(fd, view)
        if n <= 0:
            raise OSError("short write")
        view = view[n:]

def fsync_dir(p):
    dfd = os.open(os.path.dirname(p) or ".", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        os.fsync(dfd)
    finally:
        os.close(dfd)

def unlink_ours(p):
    try:
        st = os.lstat(p)
    except FileNotFoundError:
        return
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        die("refusing leftover path: " + p)
    if st.st_uid != uid:
        die("refusing leftover owned by uid %d: %s" % (st.st_uid, p))
    os.unlink(p)

def same_identity(st_a, st_b):
    return (st_a.st_dev, st_a.st_ino) == (st_b.st_dev, st_b.st_ino)

staging = path + ".osk-new"
unlink_ours(staging)

fd = os.open(path, os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC)
try:
    fcntl.flock(fd, fcntl.LOCK_EX)
    st = os.fstat(fd)
    if st.st_uid != uid or not stat.S_ISREG(st.st_mode):
        sys.exit(1)
    if st.st_size > max_size:
        sys.exit(1)
    data = read_all(fd, st.st_size)
    if len(data) != st.st_size:
        die("short read of hyprland.lua")
    text = data.decode("utf-8")
    if 'require("hypr.osk")' in text:
        sys.exit(0)
    needle = 'require("hypr.gestures")'
    if needle not in text:
        sys.stderr.write("hyprland.lua has no require(\"hypr.gestures\"); not editing\n")
        sys.exit(0)
    encoded = text.replace(needle, needle + '\nrequire("hypr.osk")', 1).encode("utf-8")
    mode = stat.S_IMODE(st.st_mode)

    backup = path + ".bak-before-osk-" + time.strftime("%Y%m%dT%H%M%S")
    bfd = os.open(backup, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, mode)
    try:
        write_all(bfd, data)
        os.fsync(bfd)
    finally:
        os.close(bfd)
    fsync_dir(backup)
    sys.stdout.write("backed up %s to %s\n" % (path, backup))
    sys.stdout.flush()

    sfd = os.open(staging, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, mode)
    try:
        write_all(sfd, encoded)
        os.fchmod(sfd, mode)
        os.fsync(sfd)
        st_live = os.fstat(fd)
        if st_live.st_uid != uid or not stat.S_ISREG(st_live.st_mode):
            die("hyprland.lua identity changed under lock")
        if not same_identity(st, st_live):
            die("hyprland.lua inode changed under lock")
        path_st = os.lstat(path)
        if stat.S_ISLNK(path_st.st_mode) or not same_identity(st, path_st):
            die("hyprland.lua path no longer names the locked inode")
        os.rename(staging, path)
        staging = None
    finally:
        os.close(sfd)
    fsync_dir(path)
finally:
    os.close(fd)
    if staging is not None:
        try:
            unlink_ours(staging)
        except Exception:
            pass
PY
fi
if [[ -f $HYPRLAND ]] && ! /usr/bin/grep -q 'require("hypr.osk")' "$HYPRLAND"; then
  echo "warning: $HYPRLAND has no require(\"hypr.osk\") and no hypr.gestures anchor;" >&2
  echo "plugins will NOT auto-load next session. Add require(\"hypr.osk\") manually." >&2
fi

# 6. Register with the shell and reload Hyprland
if [[ -x /usr/bin/omarchy-shell ]]; then
  /usr/bin/omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
  /usr/bin/omarchy-shell shell putBarWidget ekollof.osk-applet '{}' >/dev/null 2>&1 || true
  /usr/bin/omarchy-shell shell setPluginEnabled ekollof.osk true >/dev/null 2>&1 || true
fi
if [[ -x /usr/bin/hyprctl && "$LIVE_LOAD" == 1 ]]; then
  /usr/bin/hyprctl reload >/dev/null 2>&1 || true
fi

# hyprctl reload does not remap an already-loaded .so (the old inode stays
# mapped). Unload by full path, then load the copy we just installed —
# only when this script built that copy (hyprpm-managed machines rebuild
# with `hyprpm update`) and the running compositor matches the headers.
# The hyprctl reload above already re-ran osk.lua; loading hyprgrass here
# after that reload means its edge bind registers on the next config
# reload, so reload once more when we (re)loaded it.
if [[ "$LIVE_LOAD" == 1 && -x /usr/bin/hyprctl ]]; then
  if [[ "$GRASS_LOCAL_BUILT" == 1 ]]; then
    /usr/bin/hyprctl plugin unload "$GRASS_SO" >/dev/null 2>&1 || true
    /usr/bin/hyprctl plugin load "$GRASS_SO" >/dev/null 2>&1 || true
  fi
  if [[ "$OSK_LOCAL_BUILT" == 1 ]]; then
    /usr/bin/hyprctl plugin unload "$OSK_SO" >/dev/null 2>&1 || true
    /usr/bin/hyprctl plugin load "$OSK_SO" >/dev/null 2>&1 || true
  fi
  if [[ "$GRASS_LOCAL_BUILT" == 1 ]]; then
    /usr/bin/hyprctl reload >/dev/null 2>&1 || true
  fi
fi

# Copying QML fires omarchy-shell's plugin watcher (hot-reload) in the same
# second as hypr-osk.so remap. That has crashed quickshell in
# QQmlObjectCreator::finalize / __dynamic_cast. Restart the shell after the
# compositor plugin is in place so QML loads once, cleanly.
if [[ -x /usr/bin/omarchy ]]; then
  /usr/bin/omarchy restart shell >/dev/null 2>&1 || true
fi

echo "omarchy-osk installed."
if [[ "$LIVE_LOAD" == 0 ]]; then
  echo "compositor plugins: built for Hyprland $HYPRLAND_VERSION; running ${RUNNING_HYPRLAND_VERSION:-unknown}."
  echo "They load at the next Hyprland session (reboot or log out/in)."
elif [[ -x /usr/bin/hyprctl ]]; then
  if /usr/bin/hyprctl plugin list | /usr/bin/grep -q hypr-osk; then
    echo "compositor plugin: loaded"
  else
    echo "compositor plugin: NOT loaded yet (log out/in, or: /usr/bin/hyprctl plugin load $HOME/.local/share/hyprland/plugins/libhypr-osk.so)"
  fi
  if /usr/bin/hyprctl plugin list | /usr/bin/grep -q hyprgrass; then
    echo "hyprgrass: loaded"
  elif (( GRASS_LOCAL_BUILT )); then
    echo "hyprgrass: built and deployed; NOT loaded (log out/in, or: /usr/bin/hyprctl plugin load $GRASS_SO)"
  fi
fi
