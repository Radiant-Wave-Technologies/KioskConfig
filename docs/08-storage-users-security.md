# 8. Storage, Users, SSH, and Security

This page describes how disks are laid out, how the machine is accessed, what
runs as which user, and the security model including secrets handling.

## Disk layouts

There are two disko modules that differ only in the block device:

| Module | Device | Used by |
|---|---|---|
| `disk-config.nix` | `/dev/nvme0n1` | `radiantwavehome`, `radiantwavehome-android`, and their installer ISOs |
| `commercial-disk-config.nix` | `/dev/sda` | `radiantwavehome-commercial` and `commercial-iso` |

Both define a GPT disk with two partitions:

- a 1 MiB `boot` partition (type EF00),
- a 500 MiB `ESP` partition, FAT (`vfat`), mounted at `/boot`, label
  `EFIBOOT`,
- the remaining space as an XFS root filesystem, mounted at `/`, label
  `nixos`, with mount options `defaults` and `pquota` (project quotas enabled;
  useful if project quota-based accounting is needed later).

The pairing of variant and disk module matters: home ISOs never format SATA
hardware and commercial ISOs never format NVMe. `mkIso` derives the installer's
disk script from the same module as the target closure, so a mismatched image
cannot be built accidentally without editing `flake.nix`.

> Note: `disk-config.nix` names both partitions with `type = "EF00"`; the
> actual filesystem content and labels are what NixOS mounts by. The installer
> uses the disko-generated script from the same module, so avoid changing
> labels (`EFIBOOT`, `nixos`) on existing machines without a migration plan —
> `configuration.nix` / the installed generation refer to the labels.

The frozen `system.stateVersion` is `24.05`, which controls stateful NixOS
migration behavior; do not change it when upgrading packages.

## Hardware report (`facter.json`)

x86 configurations use `nixos-facter-modules` with `facter.reportPath = ./facter.json`. That JSON is a hardware report captured on the Intel NUC 14
reference machine; it currently describes all x86 variants including the
commercial box. `configuration.nix` also adds the expected kernel modules
(`nvme`, `xhci_pci`, `ahci`, `usbhid`, `usb_storage`, `sd_mod`, `i915`, `drm`,
`drm_kms_helper`). `hardware.graphics.enable = true` provides Mesa/EGL/GBM.

Raspberry Pi configurations use the `nixos-raspberrypi` Pi 5 modules instead
and do not use `facter.json`.

## Boot and firmware settings

- systemd-boot on x86 (`boot.loader.systemd-boot.enable = true`,
  `canTouchEfiVariables = true`, timeout 0).
- Raspberry Pi uses the Pi kernel bootloader (`boot.loader.raspberry-pi.bootloader
  = "kernel"`), with sdboot and EFI variable touching forced off.
- `boot.initrd.availableKernelModules` includes the x86 storage/graphics
  modules listed above.
- Kernel command line: `quiet`, `splash`, `systemd.show_status=false`;
  console log level 0 to hide boot text behind Plymouth.

## SSH access

```nix
services.openssh.enable = true;
services.openssh.settings.PermitRootLogin = "prohibit-password";
users.users.root.openssh.authorizedKeys.keys = myKey;
users.users.kiosk.openssh.authorizedKeys.keys = myKey;
```

`myKey` is the administrator's public SSH key, duplicated in
`zero-touch-installer.nix` for the installer image so the ISO itself is
SSH-reachable. The private key is never in the repository. Password logins are
not configured for root; key-only inbound access is the model. Outbound SSH
from kiosks is not used; GitHub flake fetching uses HTTPS.

## Accounts and privileges summary

| Account | Purpose | Privileges |
|---|---|---|
| `root` | support/administration | full; key-only SSH |
| `kiosk` | runs the kiosk session and app | groups audio/video/input/networkmanager/wheel (+seat if Wayland); NOPASSWD only for `/run/current-system/sw/bin/plymouth`; polkit may restart `getty@tty1.service` only |

- Plymouth sudo rule is scoped to the binary path and user `kiosk`.
- The polkit rule checks action id `org.freedesktop.systemd1.manage-units`, unit
  `getty@tty1.service`/`getty@tty1`, verb `restart`, and subject user `kiosk`.
  Any other action falls back to stock policy (deny).
- The kiosk user does not need root to read DRM or evdev because those device
  nodes are group `video` and `input`; seatd is disabled for KMSDRM.

## Secrets policy and why no secrets live in images

This repository is public. Anything written in Nix expressions ends up in the
world-readable `/nix/store` inside the system closure and inside every ISO/SD
image. Therefore secrets must **not** be placed in Nix configuration or
`builtins.fetchurl` fetches with credentials baked into store paths.

The design consequences:

- **No Headscale preauth key in KioskConfig.** It was previously hardcoded;
  that was removed and all old keys expired. Enrollment keys are minted by the
  portal at runtime.
- **No age identity or encrypted-secret bootstrap in images.** An earlier
  approach (age ciphertext plus a fleet identity in an activation script) was
  removed because the identity string still exists in the Nix store/ISO. The
  current portal-minted flow stores nothing.
- **Headscale API key** lives only in the portal's server environment
  (`HEADSCALE_API_KEY` in Vercel), never on kiosks.
- **Portal endpoint authorization** uses the customer's license key + email,
  checks active license, allows legacy shadow licenses, rate-limits by IP and
  license, issues single-use 10-minute keys, logs without key, returns
  no-store. A kiosk only calls it when not already connected.
- **SSH keys** are public keys for inbound authentication. The private key is
  held by the administrator, not the kiosk.
- **Wi-Fi credentials** entered on the kiosk go to NetworkManager's local
  connection store, not this repository.
- **License key** is stored locally on the device in `radiantwave.db` and
  mirrored to `license.txt`; it is needed for license validation and used for
  the tailnet node name and portal key request. It is not committed anywhere.

### What is intentionally public

- The admin SSH public key.
- Attic cache public signing keys (needed for Nix trust configuration).
- Portal/licensing URLs and contract.
- Documentation, service names, image artifacts.

If an old reusable preauth key is ever found again in Git history or terminal
logs, treat it as leaked: expire it in Headscale immediately. Keys minted by
the portal are single-use and expire in 10 minutes; there is no reusable fleet
secret to rotate.

## Update and backup safety

- `system.autoUpgrade` switches generations without reboot; Nix generations are
  immutable and can be rolled back.
- `radiantwave-backup.service` copies `/home/kiosk/.local/radiantwave/`
  (excluding `audio/`) to `/home/kiosk/.local/radiantwave-backup/` immediately
  before every upgrade attempt. Check `.backup-timestamp` to confirm freshness.
- The app data directory is owned by `kiosk:kiosk` with mode 0770 via tmpfiles.
- The app log is at `/home/kiosk/.local/radiantwave/log.txt`; the startup
  script's stdout/stderr is `/tmp/home.log`.
- Neither the NixOS store nor `/home/kiosk` contains credentials in plaintext
  other than the local license/email and the device's own Tailscale node state
  under `/var/lib/tailscale/`. The Tailscale node key is generated locally and
  never leaves in this repo.

## Security checklist for operators

- Never commit a real preauth key, API key, private SSH key, or password.
- Expire old Headscale preauth keys if any leak.
- Keep the portal endpoint deployed and its `HEADSCALE_API_KEY` rotated if
  compromised; an API key compromise is server-side and requires no kiosk
  change.
- Review KioskConfig commits on `main` before merging; they auto-deploy to the
  fleet within 10 minutes.
- Keep the legacy aliases; removing them can strand offline kiosks forever.
- Keep `/boot` and `/nixos` filesystem labels consistent with the disko modules.
- Use the tailnet for support SSH; don't open extra firewall ports.

Next: [CI Pipelines and Image Builds](09-ci-and-images.md).
