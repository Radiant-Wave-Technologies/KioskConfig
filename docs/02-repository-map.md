# 2. Repository Map

This page explains every file and directory at the root of KioskConfig. Some
are active configuration; some are historical planning records or helper
scripts. When in doubt, the active system is defined by `flake.nix`,
`configuration.nix`, `kiosk-display.nix`, and the modules they import.

## Quick table

| Path | Role | Active? |
|---|---|---|
| `flake.nix` | Nix flake entry point: inputs, configs, packages, images | Yes — core |
| `flake.lock` | Pinned revisions of nixpkgs/disko/facter/rpi inputs | Yes — core |
| `configuration.nix` | Shared NixOS configuration for every kiosk | Yes — core |
| `kiosk-display.nix` | Display backend option (KMSDRM/Wayland), startup script, seatd/groups | Yes — core |
| `rotated_display.nix` | Portrait-display option module (currently Wayland fallback) | Yes — android |
| `radiantwave-updater.nix` | Live app manifest poller and runtime pointer | Yes — core |
| `disk-config.nix` | Disko layout for NVMe x86 machines | Yes — home/android |
| `commercial-disk-config.nix` | Disko layout for SATA commercial hardware | Yes — commercial |
| `zero-touch-installer.nix` | Parameterised unattended installer module | Yes — ISOs |
| `plymouth-theme/` | Boot splash theme files | Yes |
| `assets/RWT-Circular-Color-ForOnDark.svg` | Source logo rendered into splash | Yes |
| `facter.json` | NixOS hardware report for the NUC 14 reference machine | Yes — x86 |
| `.github/workflows/build.yml` | CI: x86 ISO images | Yes |
| `.github/workflows/build-rpi.yml` | CI: Raspberry Pi SD image | Yes |
| `build-rpi.sh` | Local container helper to build the RPi SD image | Yes — optional |
| `edid-override.nix` | Reusable module for forcing EDID on a connector | Module available; not imported by default |
| `android-kiosk-edid.bin` | EDID blob for forced Android display modes | Referenced by operator configs when needed |
| `force_4k30_portrait_only.py` | Historical EDID helper script | Reference |
| `tools/find_systems.zsh` | LAN sweep to discover deployed homes over SSH | Operations helper |
| `tools/archive-images.sh` | Helper for archiving/deleting old images | Operations helper |
| `AGENTS.md` | Instructions for AI agents/contributors working here | Meta |
| `docs/` | This wiki | Documentation |
| `PLAN-drm-kms.md`, `PLAN-update-system.md`, `UPDATES.md` | Planning and history notes | Reference |
| `report.md`, `timeline.csv`, `kiosk-url-changes.csv` | Historical audit/changelog notes | Reference |
| `VERIFY-DEV.md`, `VERIFY-PROD.md` | Manual verification checklists | Reference |
| `.gitignore` | Git ignore rules (build outputs, local configs, etc.) | Meta |

## Core files in detail

### `flake.nix`

The single entry point Nix evaluates. It declares the external inputs
(nixpkgs, disko, nixos-facter-modules, nixos-raspberrypi), the channel toggle
(`main` vs `dev`), the four machine configurations, the umbrella packages
(`packages.x86_64-linux.radiantwavehome`, etc.), the ISO image configurations,
and the forever-preserved legacy aliases (`radiantwavekiosk*`, `kiosk-iso`).

Read [The Flake and Machine Configurations](03-flake-and-configs.md) for a
line-by-line explanation.

### `flake.lock`

Nix's lockfile. It pins the exact revision and content hash of nixpkgs, disko,
the facter module, and nixos-raspberrypi used to build images. Changing
`flake.nix` inputs or running `nix flake update` rewrites this file. Commit it;
do not hand-edit it.

### `configuration.nix`

The shared NixOS system definition imported by every machine variant. It sets
packages, boot loader, kernel modules, Plymouth, latency-free kernel logging,
sudo/polkit rules, timezone, NetworkManager, Tailscale/Headscale enrollment,
auto-updates, Nix settings and binary caches, the `kiosk` and root users, SSH,
PipeWire audio services, the audio initialisation user unit, and the backup
service.

It receives three special arguments from the flake:

- `radiantwaveApp` — the published RadiantWave app closure (a Nix store path
  pulled from Attic).
- `upgradeFlakeRef` — the exact git flake URL + attribute the machine should
  poll for OS updates.
- `radiantwavePlymouth` — function to build the Plymouth splash theme.

### `kiosk-display.nix`

Defines the `radiantwave.displayBackend` and `radiantwave.rotateOutput`
options and generates the `environment.loginShellInit` script that runs on
`tty1`. It also controls `services.seatd`, the `kiosk` user's supplementary
groups, and whether `wlr-randr` is installed. See
[Boot, Display, and the Kiosk Session](04-boot-and-display.md).

### `radiantwave-updater.nix`

Implements `services.radiantwaveUpdater`: the live app-pointer poller. It
defines the manifest URL, Attic cache URL, baseline store path, tmpfiles rule
for `/var/lib/radiantwave/current`, the two-minute service and timer, and the
script that fetches, roots, validates, and atomically swaps the symlink before
terminating the kiosk session. See
[Updates, Channels, and the Live App Updater](06-updates-and-channels.md).

### `disk-config.nix` and `commercial-disk-config.nix`

Disko declarations describing the GPT layout, EFI partition, and root XFS
filesystem, labels (`EFIBOOT`, `nixos`), and mount options. They differ only
in the block device (`/dev/nvme0n1` vs `/dev/sda`). See
[Storage, Users, SSH, and Security](08-storage-users-security.md).

### `zero-touch-installer.nix`

A module included in each USB ISO. On boot it conflicts with `getty@tty1`,
runs the target config's disko script to partition the disk, then runs
`nixos-install` with the baked NixOS closure and prints completion to the
console. It is parameterised by `targetConfig`. See
[Zero-Touch Installation](10-zero-touch-install.md).

### Plymouth files

`plymouth-theme/radiantwave.plymouth`, `radiantwave.script`, and the SVG asset
in `assets/` are turned into a reproducible Plymouth theme package by
`mkRadiantwavePlymouth` in `flake.nix`. The SVG is rendered with librsvg at
build time; paths in the `.plymouth` file are rewritten to store paths.

### `facter.json`

A hardware report captured on the Intel NUC 14 reference machine. Every x86
configuration currently applies it through `nixos-facter-modules`. If a
different x86 model needs its own report, generate one on that machine and
select it per variant in `flake.nix` (see the AGENTS instructions).

### `.github/workflows/`

The build pipeline:

- `build.yml` builds the three x86 ISO variants (`home-iso`,
  `commercial-iso`, `android-iso`) sequentially on the self-hosted
  `orion-lxc` runner and uploads them to the infrastructure file server.
- `build-rpi.yml` builds the Raspberry Pi 5 SD image on the same runner.

See [CI Pipelines and Image Builds](09-ci-and-images.md).

## Helper and reference files

- `edid-override.nix` is a ready-to-import NixOS module for forcing a custom
  EDID binary on a named DRM connector (useful for unusual displays or KVM
  extenders). It is not imported by default; include it in a variant's
  `extraModules` if needed.
- `android-kiosk-edid.bin` and `force_4k30_portrait_only.py` exist for the
  Android portrait display work; the binary can be passed to the EDID module.
- `tools/find_systems.zsh` scans a subnet for SSH-reachable homes and prints
  their hostname and KioskConfig revision so you can verify what is deployed.
  The SSH endpoint exposes the configuration revision baked into the system.
- `tools/archive-images.sh` is an operator helper for archiving/cleaning built
  images on the file server.
- `PLAN-*.md`, `report.md`, `timeline.csv`, `UPDATES.md`,
  `kiosk-url-changes.csv`, and `VERIFY-*.md` are historical planning and
  verification records. They are useful context, not runtime configuration.

## Files you will touch most often

| Task | Files |
|---|---|
| Change what runs on every kiosk | `configuration.nix`, `kiosk-display.nix` |
| Change display backend or rotation | `kiosk-display.nix`, `rotated_display.nix` |
| Change how the app updates live | `radiantwave-updater.nix` |
| Add/change a hardware model | `flake.nix`, disk config, possibly `facter.json` |
| Change partition layout | `disk-config.nix` / `commercial-disk-config.nix` |
| Change image build/publish | `.github/workflows/*.yml` |
| Change installer behavior | `zero-touch-installer.nix` |
| Change update branches/manifests | `channel` block in `flake.nix` |
| Document a change | `docs/` |

Next: [The Flake and Machine Configurations](03-flake-and-configs.md).
