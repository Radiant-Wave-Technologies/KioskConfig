# 12. Glossary and FAQ

## Plain-language glossary

- **Nix** — a package manager and build system where builds are described by
  exact recipes and outputs are stored in an immutable, content-addressed
  directory (`/nix/store`) with hash-named paths.
- **Derivation** — Nix's build plan/recipe for an output. Its name usually
  ends in `.drv`.
- **Store path / closure** — a specific output directory in `/nix/store`, plus
  all the other store paths it depends on. A "system closure" is the entire
  pinned set of software making up one NixOS generation.
- **NixOS generation** — one complete, bootable system version in the Nix
  profile history. You can switch between generations; switching is atomic.
- **Nix flake** — a standard project layout for Nix with `flake.nix` inputs and
  outputs plus `flake.lock` for exact revisions. Allows reproducible builds
  and fetching projects by URL/branch.
- **Impure evaluation (`--impure`)** — lets a Nix evaluation access the
  network/environment. Needed here because the flake reads the current app
  manifest over HTTP at evaluation time.
- **NixOS module** — a file that declares options and configuration values
  that NixOS merges into the final system (for example `kiosk-display.nix`
  defines the display backend option).
- **Disko** — a NixOS tool/module that describes disk partitions and
  filesystems declaratively and can generate a script to create them.
- **Facter / nixos-facter-modules** — a hardware-report mechanism: a JSON
  snapshot of detected hardware (PCI devices, kernel modules, etc.) consumed
  by NixOS modules to configure the machine.
- **Plymouth** — the graphical boot splash system. Here it shows the
  RadiantWave logo from early boot until the app takes over the display.
- **systemd unit / service / timer** — Linux's service manager. A service is a
  managed process/script; a timer is a schedule that starts a service.
  Examples here: `getty@tty1`, `radiantwave-updater.timer`,
  `nixos-upgrade.service`.
- **tmpfiles** — systemd's mechanism for creating directories/symlinks with
  fixed ownership at boot (`systemd.tmpfiles.rules`).
- **getty** — the terminal login program; `getty@tty1` normally shows a text
  login prompt. Here it auto-logs in as `kiosk`.
- **TTY** — a text virtual terminal (`tty1` is the first console screen).
- **DRM/KMS** — Linux's Direct Rendering Manager / Kernel Mode Setting stack.
  DRM manages GPUs and buffers; KMS configures display modes, connectors, and
  planes (what scans out framebuffers). Talking to DRM directly lets an app
  display pixels without X11/Wayland.
- **CRTC / plane / framebuffer (FB)** — KMS objects: a CRTC drives a display
  pipeline at a timing; a plane layers a framebuffer onto a CRTC; a framebuffer
  is a memory buffer formatted for scanout. Page flipping swaps the FB at
  vertical blank. Atomic KMS commits all property changes in one transaction;
  the legacy path uses `drmModeSetCrtc` and `drmModePageFlip`.
- **KMSDRM (SDL video driver)** — SDL3's video backend that opens DRM/GBM/EGL
  directly, used when `SDL_VIDEODRIVER=kmsdrm`.
- **GBM / EGL / Mesa** — Linux userspace graphics: GBM allocates GPU buffers,
  EGL creates rendering contexts/surfaces, Mesa provides OpenGL/Vulkan drivers.
- **Cage** — a Wayland kiosk compositor that shows one fullscreen application.
  It was the previous display layer; still available as the Wayland fallback.
- **Wayland / wlroots / seatd** — Wayland is the modern display protocol;
  wlroots is the compositor library Cage uses; seatd grants seat/device access
  to Wayland compositors via libseat.
- **Pixman** — a software rendering library used by Cage's `WLR_RENDERER=pixman`
  fallback path.
- **SDL3** — the Simple DirectMedia Layer library used by RadiantWave for
  graphics, audio, input, and networking-adjacent tasks.
- **PipeWire / WirePlumber** — the Linux audio/video server and its session
  policy manager. They manage audio devices/streams; services run per user.
- **NetworkManager** — Linux network connection manager; the kiosk app uses it
  over D-Bus to manage Wi-Fi.
- **D-Bus** — system/user message bus used by NetworkManager, systemd, and
  services.
- **Tailscale** — a WireGuard-based mesh VPN client; nodes get stable private
  IPs and MagicDNS names and connect peer-to-peer through NAT.
- **Headscale** — open-source reimplementation of the Tailscale control server.
  RadiantWave self-hosts it at `hs.radiantwavetech.com` instead of using
  Tailscale's hosted control plane.
- **Preauth key** — a one-time/reusable credential that lets a new Tailscale
  node register with a control server without interactive browser login.
  Here minted as single-use 10-minute keys by the portal.
- **MagicDNS** — Headscale/Tailscale's internal DNS naming for nodes. The
  suffix here is `ts.radiantwavetech.com`.
- **Attic** — self-hosted Nix binary cache. RadiantWave CI pushes app closures
  there; kiosks substitute (download) them instead of building.
- **Manifest** — the tiny JSON document (`{"version": "...","storePath":
  "..."}`) published by RadiantWave CI to announce the current app closure.
- **isoImage / sdImage** — NixOS build targets producing a bootable installer
  ISO or raw SD card image.
- **Runner (`orion-lxc`)** — the self-hosted GitHub Actions machine that builds
  KioskConfig images and emulates aarch64 for the Pi build.
- **Zero-touch** — installation with no prompts: boot the image, it formats
  and installs automatically, remove USB and reboot.
- **Sudo/polkit** — Linux privilege mechanisms. Sudo works per command/user
  (here only Plymouth for `kiosk`); polkit authorizes D-Bus actions (here only
  restarting `getty@tty1` by `kiosk`).
- **rsync** — file copy/sync tool used by the backup service.

## FAQ

### Why did we remove Cage?

Cage is a Wayland compositor: an extra user-space process, a session bus,
seatd/libseat, and a compositing layer that copied frames. Running RadiantWave
directly on KMSDRM removes that middle layer, lets SDL/EGL/GBM write directly
to GPU buffers and page-flip them, and removes seatd/Cage from the running
system. The cage fallback code remains for rollback and for the rotated
Android variant until DRM plane rotation is implemented.

### What if a kiosk loses internet for a while?

The kiosk keeps running the last installed OS generation and last installed
app closure. The RadiantWave app has its own license validation offline grace
window; the OS updater and app updater simply retry on their timers when
connectivity returns. Tailscale reconnects automatically. If the machine is
unprovisioned or loses its tailnet state, the portal enrollment retries every
10 minutes once online.

### Does every kiosk need to be re-imaged for changes?

No. OS changes reach machines through the 10-minute `autoUpgrade` from
GitHub/Gitea; app-only changes reach machines through the 2-minute live app
updater. Re-imaging is only for fresh hardware or if a machine's disk/root
state is lost. Existing machines can pick up new configs, services, display
backend, and even Tailscale behavior without re-image; already-connected nodes
do not drop their tunnel during an upgrade.

### Why are there `dev` and `main` branches instead of `-dev` configs?

The four machine configurations (`radiantwavehome`, `-commercial`, `-android`,
`-rpi`) are identical across branches; only the `channel` block in `flake.nix`
differs (Attic repo, manifest directory, update git ref). That prevents
copy-pasted configuration drift. Merging dev -> main promotes changes; only
reconcile the channel block.

### Why does the app's manifest update independently of the OS?

Most changes are application changes. Swapping only the app closure every two
minutes is fast and low risk; rebuilding the entire OS every two minutes would
be wasteful and more disruptive. The OS auto-upgrade is 10 minutes and can
change systemd units, drivers, and configuration.

### Why does the machine point at `#radiantwavekiosk` in old docs/code?

Before the rename, the attribute names were `radiantwavekiosk*`. Legacy
aliases resolve those names to the new `radiantwavehome*` attributes so old
offline machines can upgrade. Never remove the aliases.

### Why is the Tailscale node named after the license key?

Support calls start with something the customer can see — email or license
key. Naming the node from the license key makes it possible to look up the
machine and its tailnet IP directly in the portal admin Machines page. The
portal matches normalized license keys to normalized Headscale node names.

### What if a license has multiple kiosks?

The license key is the primary lookup key; if Headscale has multiple nodes
whose names normalize from the same license key (for example a multi-kiosk
license with distinct suffixes) the admin page lists them under that license.
Check the nodes column and IPs to pick the right device.

### How is the kiosk authenticated to the portal for a Tailscale key?

The kiosk sends its local license key + email to
`/api/v1/machines/tailnet-key`. The portal verifies the license is active and
the email matches (including legacy shadow licenses), applies IP and license
rate limits, and mints a single-use 10-minute Headscale preauth key with the
server-side Headscale API credential. The key is never stored on the kiosk.
This avoids carrying any shared secret in the repo or images.

### Why were old preauth keys expired?

Old reusable preauth keys had been stored in plaintext in the public
repository/history. Anyone with them and the Headscale URL could enroll a node.
All old keys were expired; the portal mint flow doesn't use reusable keys.

### What if Headscale or the portal is down when a new kiosk boots?

The kiosk still boots and runs RadiantWave. The tailscale auth service logs a
failure and exits 0; its timer retries every 10 minutes. Once the portal and
Headscale are back, a fresh key is minted and the node joins. Existing
connected kiosks are unaffected because they exit early when already running.

### Where can I look up a machine by customer email?

`https://www.radiantwavetech.com/admin/machines` (admin login required, read
only). It searches email/license/system/node/IP and shows tailnet IP/online
state plus license/activation data.

### How do I check what app version a kiosk is running?

On the kiosk: `readlink -f /var/lib/radiantwave/current` (store path name
contains the version/fingerprint, e.g. `radiantwave-bb4f85d`) and
`readlink -f /run/current-system/sw/bin/radiantwave` for the baked baseline.
The live updater journal shows swap messages.

### How do I check what OS revision/config a kiosk is running?

`readlink -f /run/current-system` shows the generation store path; compare its
derivation name or check `nixos-version`. The flake sets
`system.configurationRevision` from the git revision; inspect
`/run/current-system/configurationRevision` or the system derivation.
`tools/find_systems.zsh <subnet>` prints hostname and revision for LAN homes.

### Can I change display backend on one machine only?

Yes — add a module override (`radiantwave.displayBackend = lib.mkForce
"wayland";`) to that variant's config on a branch the machine follows, or set
it directly in its configuration and rebuild. Existing kiosks can also run
`nixos-rebuild switch` manually with a local override module.

### Why is `SDL_KMSDRM_ATOMIC=0` set?

SDL 3.4.8's atomic KMSDRM path failed its first page-flip commit on the tested
amdgpu hardware. The legacy CRTC/page-flip path works cleanly with stock SDL3
and zero render errors. If a future SDL/kernel version makes atomic clean,
remove the env var and verify DRM page flips and visuals.

### Why do old field machines need no re-image for the new tailscale behavior?

The updated `configuration.nix` (portal-minted enrollment, license-based node
name) arrives through the normal `autoUpgrade` flake revision. Existing
machines already have license/email locally in the app database; if they are
connected to Tailscale, the service early-exits and only renames; if they need
to enroll, they call the portal. No image rebuild or manual provisioning is
required. Keep Gitea synced so pre-migration machines still receive configs and
move over to GitHub.

### What happens if the kiosk loses power during an update?

Nix generations are switched atomically after build/activation; a power loss
before switch leaves the previous system in place. SQLite WAL and the backup
copy protect app data; the app's database is designed to recover. The next
boot resumes normal service.

### Does the kiosk send data anywhere?

It talks to:
- `files.radiantwavetech.com` (manifests), `attic.radiantwavetech.com` (Nix
  binary cache downloads), `cache.nixos.org` / Pi Cachix / GitHub (OS updates
  and packaging), the RadiantWave portal (license validation, content,
  announcements, Tailscale key endpoint), and the Headscale control server
  (`hs.radiantwavetech.com`) plus Tailscale DERP relays if direct connection
  is not possible. Wi-Fi credentials stay in NetworkManager locally. No
  analytics agent is installed by KioskConfig.

Return to the [KioskConfig Wiki index](README.md).
