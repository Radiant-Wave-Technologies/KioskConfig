# RadiantWave KioskConfig

KioskConfig is the NixOS flake that builds, updates, and operates every
RadiantWave home kiosk. It defines the complete operating system for the
Intel NUC, commercial SATA, rotated Android-display, and Raspberry Pi 5
variants: boot splash, KMSDRM display startup, PipeWire audio, NetworkManager
Wi-Fi, Tailscale/Headscale enrollment, automatic OS and app updates, and
zero-touch installer images.

It does **not** contain the RadiantWave application source (that lives in the
separate `radiantwave` repository). RadiantWave CI publishes a sealed app
closure to the self-hosted Attic binary cache and writes a small manifest;
KioskConfig evaluates that manifest, bakes the exact published app closure
into each NixOS system, and serves it to machines.

## The full wiki

The complete, in-depth documentation lives in [`docs/`](docs/README.md):

- [What KioskConfig Is](docs/01-overview.md)
- [Repository Map](docs/02-repository-map.md)
- [The Flake and Machine Configurations](docs/03-flake-and-configs.md)
- [Boot, Display, and the Kiosk Session](docs/04-boot-and-display.md)
- [Audio, Users, and Local Services](docs/05-audio-and-session-services.md)
- [Updates, Channels, and the Live App Updater](docs/06-updates-and-channels.md)
- [Networking, Tailscale, Headscale, and Support Lookup](docs/07-networking-tailscale-headscale.md)
- [Storage, Users, SSH, and Security](docs/08-storage-users-security.md)
- [CI Pipelines and Image Builds](docs/09-ci-and-images.md)
- [Zero-Touch Installation](docs/10-zero-touch-install.md)
- [Operations Runbook](docs/11-operations-runbook.md)
- [Glossary and FAQ](docs/12-glossary-and-faq.md)
- [Support Troubleshooting (Staff Phone Workflow)](docs/13-support-troubleshooting.md)

The same wiki is also available read-only in the RadiantWave portal admin
panel at `/admin/wiki`.

## Quick facts

| Thing | Detail |
|---|---|
| Machine configurations | `radiantwavehome`, `radiantwavehome-commercial`, `radiantwavehome-android`, `radiantwavehome-rpi` |
| Installer images | `home-iso`, `commercial-iso`, `android-iso` (x86_64), `radiantwavehome-rpi` SD image |
| Channels | `main` = production (`radiantwave` cache), `dev` = development (`radiantwave-dev` cache) |
| Display default | Direct DRM/KMS (`SDL_VIDEODRIVER=kmsdrm`); Cage/Wayland fallback available; Android uses fallback + rotation for now |
| OS updates | `system.autoUpgrade` every 10 minutes from GitHub; backup runs first |
| App updates | Live manifest poll every 2 minutes, atomic `/var/lib/radiantwave/current` swap |
| Kiosk session | Auto-login `kiosk` on tty1 → startup script → Plymouth quit → `exec radiantwave` |
| Tailscale | Self-hosted Headscale at `hs.radiantwavetech.com`; node named from license key; single-use keys minted by portal on demand |
| Secrets | None in the repository or images; portal holds the Headscale API key |

## Common commands

```bash
# Build/evaluate on a Linux machine (the manifest fetch requires --impure)
NIXPKGS_ALLOW_UNFREE=1 nix build --impure .#packages.x86_64-linux.radiantwavehome
NIXPKGS_ALLOW_UNFREE=1 nix build --impure \
  .#nixosConfigurations.home-iso.config.system.build.isoImage

# Trigger CI builds
gh workflow run build.yml     -R Radiant-Wave-Technologies/KioskConfig -f branch=dev
gh workflow run build-rpi.yml -R Radiant-Wave-Technologies/KioskConfig -f branch=dev

# On a kiosk: force an update or restart the session
systemctl start nixos-upgrade.service
systemctl start radiantwave-updater.service
systemctl restart getty@tty1
```

See the [Operations Runbook](docs/11-operations-runbook.md) for full details.

## Repository status

This repository is public. Never commit private keys, API keys, passwords, or
preauth secrets. Existing field systems auto-upgrade from GitHub (and the
legacy Gitea remote, kept in sync) without re-imaging; keep the legacy
`radiantwavekiosk` configuration aliases in `flake.nix` forever.
