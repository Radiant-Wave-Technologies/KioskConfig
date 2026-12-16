# 4. Boot, Display, and the Kiosk Session

This page follows a kiosk from power-on to the running RadiantWave screen and
explains the display-stack choices in detail.

## Boot sequence at a glance

```text
power on
  └─ firmware / bootloader (systemd-boot on x86, kernel boot on Raspberry Pi)
       └─ kernel + initrd
            └─ Plymouth splash (RadiantWave theme, quiet boot)
                 └─ multi-user.target
                      ├─ getty@tty1 auto-login as kiosk
                      │    └─ loginShellInit script on tty1
                      │         ├─ wait up to ~10s for basic internet race
                      │         ├─ systemctl --user start radiantwave-audio-init
                      │         ├─ sudo plymouth quit --wait
                      │         └─ exec radiantwave (foreground)
                      ├─ tailscaled + radiantwave-tailscale-auth
                      ├─ NetworkManager
                      ├─ PipeWire / WirePlumber
                      ├─ autoUpgrade timer (every 10 minutes)
                      └─ radiantwave-updater timer (every 2 minutes)
```

## Plymouth: the splash screen and handoff

`configuration.nix` enables Plymouth and sets `boot.plymouth.theme =
"radiantwave"`. The theme package is built by `mkRadiantwavePlymouth` in
`flake.nix` from `assets/RWT-Circular-Color-ForOnDark.svg` and the files in
`plymouth-theme/`.

The kernel command line includes `quiet`, `splash`, and
`systemd.show_status=false`; `boot.consoleLogLevel = 0` and
`boot.initrd.verbose = false` keep text off the screen while the splash is up.
The bootloader timeout is `0` (systemd-boot on x86), so there is no menu delay.

Normally Plymouth stops at `multi-user.target`, which would flash a console
screen during the login-shell network wait. KioskConfig intentionally removes
that auto-quit:

```nix
systemd.services.plymouth-quit.wantedBy = lib.mkForce [ ];
systemd.services.plymouth-quit-wait.wantedBy = lib.mkForce [ ];
```

Instead, the kiosk startup script runs:

```sh
sudo -n plymouth quit --wait
```

immediately before executing RadiantWave. `sudo` is allowed only for the exact
plymouth binary (`security.sudo.extraRules`, NOPASSWD, user `kiosk`), so the
kiosk user can release the splash but has no general passwordless root. The
`--wait` flag ensures Plymouth finishes releasing DRM/KMS before the app opens
the display device.

## Getter autologin and the kiosk session

`services.getty.autologinUser = "kiosk"` logs the `kiosk` user in on `tty1`
automatically. `configuration.nix` no longer defines a login-shell script
itself; `kiosk-display.nix` takes ownership of `environment.loginShellInit` and
generates the script for the selected backend.

The script runs only when `$(tty)` is `/dev/tty1`, so SSH sessions and other
ttys are unaffected.

## Display backends (`kiosk-display.nix`)

### Options

```nix
options.radiantwave = {
  displayBackend = lib.mkOption {
    type = lib.types.enum [ "wayland" "kmsdrm" ];
    default = "kmsdrm";
  };
  rotateOutput = lib.mkOption { type = lib.types.bool; default = false; };
};
```

- **`kmsdrm` (default)** — RadiantWave is the only client of the display.
- **`wayland`** — the old Cage compositor path, kept as a fallback for
  rollback or hardware that misbehaves.

Modules can override the options (for example `rotated_display.nix` forces the
Wayland fallback). The module also controls:

- `services.seatd.enable` — only true for `wayland` (Cage uses libseat).
- `users.users.kiosk.extraGroups` — `audio video input networkmanager wheel`
  for KMSDRM; adds `seat` for Wayland.
- `environment.systemPackages` — adds `wlr-randr` only when rotation is
  requested.

### KMSDRM startup path (the normal path)

```sh
export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt

# wait up to 10 seconds for a basic ping to 8.8.8.8 (best effort)
for i in {1..10}; do
  ping -c 1 8.8.8.8 && break
  sleep 1
done

export SDL_VIDEODRIVER=kmsdrm
export SDL_KMSDRM_ATOMIC=0

systemctl --user start radiantwave-audio-init.service || true
sudo -n plymouth quit --wait || true

exec /var/lib/radiantwave/current/bin/radiantwave -d -s > /tmp/home.log 2>&1
```

When the live app updater is enabled, `launchBin` is
`/var/lib/radiantwave/current/bin/radiantwave`; otherwise it is
`/run/current-system/sw/bin/radiantwave`.

**Why `SDL_KMSDRM_ATOMIC=0`?** SDL3's KMSDRM backend normally prefers atomic
KMS commits, but on the tested amdgpu hardware SDL 3.4.8's atomic path fails
its first page-flip commit. The legacy CRTC/page-flip path (`drmModeSetCrtc`
then `drmModePageFlip`) is clean and produces no render errors. No custom SDL
build or patch is used; this is just the documented SDL hint.

### Wayland/Cage fallback path

```sh
export SDL_VIDEODRIVER=wayland
export QT_QPA_PLATFORM=wayland
export XDG_SESSION_TYPE=wayland
export WLR_RENDERER=pixman
export WLR_NO_HARDWARE_CURSORS=1

systemctl --user start radiantwave-audio-init.service || true
sudo -n plymouth quit --wait || true

exec dbus-run-session cage -- <launch-or-rotation-wrapper> > /tmp/home.log 2>&1
```

If `radiantwave.rotateOutput = true`, the script waits for `wlr-randr` to
become usable, finds the first output, and runs
`wlr-randr --output <name> --transform 90` before `exec`ing the app inside a
small helper shell under Cage. `rotated_display.nix` is just:

```nix
{ lib, ... }:
{
  radiantwave.displayBackend = lib.mkForce "wayland";
  radiantwave.rotateOutput = true;
}
```

The Android variant includes that module. Direct DRM plane rotation is future
work; until then Android remains on Cage.

### Seat and input permissions

For KMSDRM, SDL opens `/dev/dri/card*` and `/dev/input/event*` directly, so the
`kiosk` user is placed in `video` and `input`. `seatd` is forced off. Under
Wayland the `seatd` service is enabled, the `kiosk` user is in `seat`, and
Cage uses libseat through logind/seatd.

The kiosk app does not need a graphical login manager, X server, or session
bus under KMSDRM. Audio services and `systemctl --user` still work through the
normal systemd user manager created by PAM for the `kiosk` session.

## What happens when the app exits or crashes

The login shell used `exec` to replace itself with RadiantWave on `tty1`. If
the app exits or crashes, the login shell/session ends, `getty@tty1` sees its
child exit and is restarted by systemd, auto-login runs again, and the startup
script relaunches the app. Under KMSDRM the console/fbcon may briefly regain
the display during this restart. On a clean reboot Plymouth covers the gap.

The app also supports in-app update restart: the live updater terminates the
`kiosk` user session (`loginctl terminate-user kiosk`), which triggers the same
restart cycle so the new app closure is launched.

## RadiantWave graphics behavior (why the script looks this way)

- RadiantWave uses SDL3's callback API and creates a fullscreen window sized
  from the display's current mode (`SDL_GetCurrentDisplayMode`). The app
  re-asserts fullscreen after window creation, which helps backends like
  KMSDRM perform the initial modeset.
- The renderer is OpenGL through Mesa. On KMSDRM with stock SDL3 3.4.8, the
  framebuffer is registered as ARGB8888/XRGB8888 as the GPU driver accepts.
  Some virtual GPUs (QEMU virtio-gpu) only accept XRGB8888 and need an upstream
  SDL fix; the real amdgpu hardware works with stock SDL3. No SDL patches are
  carried in KioskConfig.
- VSync is enabled by the app and surfaces report `SDL video driver: kmsdrm,
  renderer: opengl` in the log.

## Logs and diagnostics

| What | Where |
|---|---|
| Kiosk startup stdout/stderr | `/tmp/home.log` (lost on reboot) |
| RadiantWave app log | `~/.local/radiantwave/log.txt` for `kiosk` (`/home/kiosk/.local/radiantwave/log.txt`) |
| App config (YAML) | `/home/kiosk/.local/radiantwave/config.yaml` |
| Local SQLite database | `/home/kiosk/.local/radiantwave/radiantwave.db` |
| License mirror | `/home/kiosk/.local/radiantwave/license.txt` |
| Schedule cache | `/home/kiosk/.local/radiantwave/schedule_cache.json` |
| Audio assets | `/home/kiosk/.local/radiantwave/audio/` (downloaded at runtime) |
| User data backup before upgrade | `/home/kiosk/.local/radiantwave-backup/` |
| System journal | `journalctl` |

Quick health checks over SSH:

```bash
journalctl -u getty@tty1 -n 50 --no-pager
cat /tmp/home.log
sudo -u kiosk tail -n 80 /home/kiosk/.local/radiantwave/log.txt
ps -eo pid,cmd | grep -E 'radiantwave|cage|seatd'
cat /sys/kernel/debug/dri/*/state | grep -A3 'allocated by = .radiantwave'
```

The DRM debugfs state is the definitive check that the app owns a scanout
framebuffer. A machine running KMSDRM should have no `cage` or `seatd`
processes.

## Changing the display backend

To switch one configuration to the Wayland fallback, add
`{ radiantwave.displayBackend = lib.mkForce "wayland"; }` to its module list
(or set the option in a local module). To make KMSDRM the default again,
remove the override — the option's default is already `kmsdrm`. The Android
config is intentionally overridden to Wayland until DRM rotation exists.

Next: [Audio, Users, and Local Services](05-audio-and-session-services.md).
