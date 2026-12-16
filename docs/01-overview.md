# 1. What KioskConfig Is

## The one-sentence version

KioskConfig turns a small computer into a dedicated, self-updating RadiantWave
kiosk: it defines the operating system, the boot-to-app experience, the audio
and display stack, the network identity, and the automated update mechanism.

## What problem it solves

A RadiantWave home is not a normal desktop. It should:

- power on and show the RadiantWave splash without a login screen,
- start the RadiantWave application full screen automatically,
- talk directly to the display hardware through DRM/KMS (with a fallback),
- manage Wi-Fi and headless operation without a desktop environment,
- recover and update itself automatically from a remote source,
- be reachable for support over a private tailnet, and
- do all of this identically across several hardware models.

KioskConfig is the **operating-system recipe** that makes that happen. It is
written in Nix, specifically as a NixOS *flake*, so the same description can
build the exact same system closure on every machine and in CI.

## What lives here and what does not

**Lives in KioskConfig:**

- The NixOS system configuration (`configuration.nix`).
- Hardware variants and disk layouts for x86 NUC/commercial/android and
  Raspberry Pi 5.
- Boot splash theme (Plymouth) and kiosk startup scripts.
- Display backend selection: KMSDRM (default) or Cage/Wayland fallback.
- Network, Tailscale/Headscale enrollment, firewall, SSH, and user setup.
- System auto-updates and the live RadiantWave application updater.
- Zero-touch USB installer images.
- GitHub Actions workflows that build and publish bootable images.
- Operational tooling and this wiki.

**Does not live in KioskConfig:**

- The RadiantWave application source code (C++17/SDL3 lives in the separate
  `radiantwave` repository).
- The portal website, database, admin panel, or the Headscale server itself.
- Machine-specific customer data or database records.
- Private credentials. The kiosk asks the portal for short-lived enrollment
  credentials only when needed; no Headscale preauth key is stored in this
  repository or baked into images.

## The mental model: five layers

### 1. The operating system layer (NixOS)

NixOS is a Linux distribution where the entire system is built from a
declarative description. KioskConfig supplies that description. The result is
a *system closure*: a sealed set of software in `/nix/store` plus generated
configuration in `/etc`. Switching generations is atomic and can be rolled
back.

### 2. The boot experience (Plymouth → getty → app)

The kiosk boots with quiet kernel logs and a RadiantWave Plymouth splash
screen. A getty on `tty1` auto-logs in as user `kiosk`. That user's login shell
runs the kiosk startup script defined in `kiosk-display.nix`, which waits for
basic network, starts the audio initialisation user service, quits Plymouth,
and `exec`s RadiantWave as the foreground full-screen application.

The first-frame handoff is intentionally ordered so the user never sees a
console flash or a black screen between the splash and the app.

### 3. The display layer (DRM/KMS, with Cage fallback)

RadiantWave uses SDL3. SDL3 can render directly through DRM/KMS
(`SDL_VIDEODRIVER=kmsdrm`) without a compositor. KioskConfig makes that the
default for the normal home/commercial/Raspberry Pi configurations:

- `kiosk-display.nix` exports `SDL_VIDEODRIVER=kmsdrm` and
  `SDL_KMSDRM_ATOMIC=0` (the legacy CRTC/page-flip path is what has been
  verified cleanly on the tested amdgpu hardware).
- `services.seatd` is disabled because nothing uses libseat.
- The kiosk user belongs to `video` and `input`, so SDL can open
  `/dev/dri/card*` and `/dev/input/event*` directly.

The old Wayland/Cage path remains available as an explicit fallback
(`radiantwave.displayBackend = "wayland"`). The Android portrait variant still
uses that fallback because output rotation currently uses `wlr-randr`; direct
DRM plane rotation has not yet been implemented and tested on that model.

### 4. The application delivery layer

KioskConfig does not compile RadiantWave. The application is a published
artifact:

- RadiantWave CI builds the app and pushes its closure to an Attic binary cache.
- It writes a tiny JSON manifest announcing `{version, storePath}` on
  `https://files.radiantwavetech.com/<channel>/manifest.json`.
- KioskConfig reads that manifest during evaluation and bakes the exact store
  path into the NixOS generation.
- A separate live updater polls the same manifest every two minutes and can
  swap `/var/lib/radiantwave/current` to a newer app closure without rebuilding
  the whole OS.

### 5. The identity and support layer

Every kiosk joins the self-hosted Headscale control plane with Tailscale. The
tailnet node is named from the active license key (lowercased, punctuation
removed), falling back to the hardware serial before provisioning. Support can
look up a machine from the portal admin panel by customer email or license key
and see the Headscale node and tailnet IP. When a kiosk needs to enroll, it
asks the RadiantWave portal for a single-use, ten-minute preauth key instead of
carrying a shared secret.

## The two software channels

KioskConfig has two long-lived branches that are identical except for one
small `channel` block in `flake.nix`:

| Branch | Attic cache | App manifest | Flake ref for updates | Meaning |
|---|---|---|---|---|
| `main` | `radiantwave` | `manifest.json` | no `?ref=` | production |
| `dev` | `radiantwave-dev` | `manifest.json` | `?ref=dev` | development |

There are **no separate `-dev` machine configurations**. The same config name
(`radiantwavehome`, `radiantwavehome-commercial`, `radiantwavehome-android`,
`radiantwavehome-rpi`) evaluates to the dev channel on the `dev` branch and the
production channel on `main`. Promoting a change is a merge, not a copy.

## How a change reaches a kiosk

There are two independent update paths, and they are worth keeping separate in
your head:

1. **System update (`autoUpgrade`)** — every 10 minutes each machine runs
   `nixos-rebuild switch --impure --refresh --flake <KioskConfig git URL>`.
   This can change anything: drivers, services, NixOS settings, systemd units,
   startup scripts, the zero-touch installer, and the default app closure.
   It switches generations live; no reboot is needed. Before each attempt a
   backup service copies the kiosk data directory.
2. **Live app update (`radiantwave-updater`)** — every 2 minutes each machine
   reads the channel manifest, fetches the announced RadiantWave closure from
   Attic if it is different, atomically swaps the
   `/var/lib/radiantwave/current` symlink, and terminates the kiosk user
   session so the app restarts on the new closure. This path changes only the
   application and does not touch the OS.

## What happens in the first ten minutes of a new kiosk

1. The zero-touch USB installer image boots on the target hardware.
2. Disko partitions the internal disk according to the variant's disk layout
   and installs the baked NixOS closure with `nixos-install`.
3. The installer says installation is complete; the operator removes the USB
   stick and reboots.
4. Plymouth shows the RadiantWave splash; getty auto-logs in as `kiosk`.
5. The login shell launches `radiantwave` directly on KMSDRM (or the Wayland
   fallback for the Android rotation variant).
6. The user enters email and license key in the first-run walkthrough. The app
   stores them locally and writes `~/.local/radiantwave/license.txt`.
7. The tailscale auth unit sees the license key, asks the portal for a
   single-use Headscale preauth key, joins the tailnet, and names the node
   after the license key.
8. `system.autoUpgrade` and the live app updater take over from there.

## Key design decisions (and why)

- **No app source in this repo.** The OS and app release independently; NixOS
  only bakes the published app closure from Attic. This keeps image builds
  fast and predictable and prevents an accidental source build from sneaking
  into a release.
- **Direct KMSDRM by default.** Removing Cage removes a compositor process, a
  Wayland session, seatd, and a software pixman compositing layer. The app
  writes to GPU buffers directly.
- **Two-minute app updates vs ten-minute OS updates.** The common update is
  just the application; the heavier system rebuild runs less often and is
  backed up first.
- **One config per hardware, branch selects channel.** No copy-pasted
  `-dev`/`-prod` variants that drift.
- **Legacy names are forever.** Old kiosks still ask for
  `#radiantwavekiosk`; aliases map them to the renamed `radiantwavehome`
  configurations so offline machines are never stranded when they return.
- **Secrets never live in the repo or images.** The kiosk gets a short-lived
  enrollment key from the portal at the moment it needs one.

Continue with [Repository Map](02-repository-map.md).
