# 10. Zero-Touch Installation

KioskConfig produces bootable USB images that install a complete, ready-to-boot
NixOS kiosk system without interactive prompts. This page explains what the
image contains and exactly what happens when it boots.

## Image types

| ISO | Target config | Disk layout | Hardware |
|---|---|---|---|
| `home-iso` | `radiantwavehome` | `disk-config.nix` (`/dev/nvme0n1`) | Intel NUC 14 / NVMe |
| `commercial-iso` | `radiantwavehome-commercial` | `commercial-disk-config.nix` (`/dev/sda`) | Commercial SATA box |
| `android-iso` | `radiantwavehome-android` | `disk-config.nix` (`/dev/nvme0n1`) | NUC with rotated display |

The Raspberry Pi 5 uses a separate `sdImage` (`radiantwavehome-rpi`) written
to an SD card, not an installer ISO.

The same configuration names build both dev and prod images depending on the
branch or manual dispatch choice; artifact filenames include `-dev-` or
`-prod-` and a timestamp.

## What is inside an ISO

`mkIso` in `flake.nix` composes:

1. `nixpkgs/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix` — the
   minimal NixOS live environment.
2. `disko.nixosModules.disko` and the selected disk configuration module.
3. `zero-touch-installer.nix` with `{ targetConfig = "<config>"; }`.
4. A small module that:
   - adds the disko CLI package to the live system,
   - sets `image.baseName = "radiantwave-home"`,
   - sets `isoImage.storeContents = [ self.packages.x86_64-linux.${targetConfig} ]`
     — this pulls the entire target system closure into the ISO so the
     installer works without downloading the OS,
   - installs the disk config file at `/etc/disko-config.nix` for reference.

The live system also has Nix configured with flakes enabled, nixpkgs registry
pointing at the input path, `flake-registry = ""`, basic substituters, and
NetworkManager. Root SSH access to the live ISO is enabled with the same
administrator public key (`adminKey` in `zero-touch-installer.nix`).

## What happens on boot

`zero-touch-installer.nix` defines `systemd.services.zero-touch-install`:

```nix
wantedBy = [ "multi-user.target" ];
conflicts = [ "getty@tty1.service" ];
after = [ "systemd-udev-settle.service" "getty@tty1.service" ];
StandardInput = "tty";
StandardOutput = "tty";
StandardError = "tty";
TTYPath = "/dev/tty1";
TTYReset = true;
TTYVHangup = true;
TTYVTDisallocate = true;
```

- It conflicts with `getty@tty1` so the login prompt does not fight it for
  tty1; all output goes to tty1.
- It waits for udev to settle so disks exist.
- The service's `path` includes Nix, git, util-linux, nixos-install-tools,
  curl, NetworkManager, mount/umount, and disko.
- Environment variables pass `NIX_PATH`, `HOME_FLAKE`, and the target config's
  `diskoScript`.

The script runs:

```sh
set -euo pipefail

echo "Running disko script..."
echo "Script: $DISKO_SCRIPT"
$DISKO_SCRIPT

echo "Installing RadiantWave (${targetConfig})"
echo "Closure Path: ${targetSystem}"

nixos-install \
  --system "${targetSystem}" \
  --no-root-passwd \
  --no-channel-copy

echo "============================================"
echo " Installation complete!"
echo " Please shut down and remove the flash drive before restarting"
echo "============================================"
sleep infinity
```

### Step 1 — disk formatting (destructive)

The disko script is generated from the same disk module paired with the target
config in `flake.nix`. It creates the GPT layout, the EFI partition labeled
`EFIBOOT` (FAT), and the XFS root labeled `nixos` on the target device
(`/dev/nvme0n1` or `/dev/sda`). **Anything on the target disk is erased.**
Make sure the correct variant ISO is booted on the matching hardware; do not
boot the home ISO on a machine whose system disk is SATA if you expect it to
preserve that disk, and never boot install media with data disks attached that
match the target device path.

### Step 2 — NixOS installation

`nixos-install --system <store path> --no-root-passwd --no-channel-copy`
installs the baked NixOS closure onto the mounted target root, writes the boot
loader/systemd-boot entries (x86), and finishes. Because the closure is in the
ISO's Nix store, installation can complete offline without fetching the OS
from the internet; only external app closures or caches may need network later
if not already present in the baked system closure.

Root password is intentionally not set (`--no-root-passwd`); access is by SSH
key (the same administrator key baked into `configuration.nix`).

### Step 3 — operator action

The service prints a completion banner and sleeps forever so the message stays
on screen. The operator:

1. Watches for "Installation complete!".
2. Powers off the machine and removes the USB flash drive.
3. Powers the machine back on. It now boots from the internal disk into the
   installed RadiantWave kiosk.

On first normal boot, the installed system follows the normal lifecycle:
Plymouth splash → getty auto-login → kiosk startup script → RadiantWave →
first-run walkthrough → tailnet enrollment via portal key → automatic updates.

## Installing a new machine with the latest dev ISO

The x86 CI uploads images to:

```
https://files.radiantwavetech.com/images/
```

For the dev home build (example from this documentation's timeframe):

```
https://files.radiantwavetech.com/images/radiantwave-home-dev-2026-12-16_00-33-06.iso
```

Flashing to USB: write the `.iso` as a raw disk image to a USB stick
(`dd`, balenaEtcher, or similar). Boot the target hardware from the USB in UEFI
mode. The zero-touch installer takes over immediately.

## Inspecting an image or reproducing a build

On a Nix-capable Linux machine (or the `orion-lxc` runner):

```bash
export NIXPKGS_ALLOW_UNFREE=1
nix build -L --impure \
  .#nixosConfigurations.home-iso.config.system.build.isoImage
# result/iso/<name>.iso
```

You must evaluate the correct branch/channel for the ISO flavor you want. To
check what channel a checkout is on:

```bash
nix eval --impure --raw .#channelName
# radiantwave (prod) or radiantwave-dev (dev)
```

The same preflight the CI uses can be run manually by reading the channel
manifest and checking the closure exists in Attic; doing this before building
avoids a long build that fails because the app closure wasn't published yet.

## Common installer problems

- **Wrong disk / it didn't boot from the stick:** verify UEFI boot mode and the
  boot menu; the ISO is a hybrid UEFI image.
- **Installation stops at formatting:** the disk device name does not match
  the module (NVMe ISO on SATA hardware or vice versa). Use the correct ISO.
- **Network not ready during install:** installation of the baked closure does
  not require internet; first boot retries networking. If you need SSH to the
  live ISO, connect Ethernet/Wi-Fi via the installer environment.
- **Boot failure after install:** verify the USB was removed and the target
  disk's EFI partition contains the boot loader; a failed or interrupted
  install should be redone from the ISO.
- **No network on first boot:** the kiosk still boots to the app; provisioning
  includes Wi-Fi setup and will connect when available. Tailscale enrollment
  simply retries later.

Next: [Operations Runbook](11-operations-runbook.md).
