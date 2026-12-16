# KioskConfig Wiki

Welcome to the **KioskConfig** wiki. This documentation explains the entire
RadiantWave home-kiosk operating-system repository: what it is, how a kiosk
boots, how software reaches the machines, how images are built and installed,
how networking and Tailscale/Headscale work, how secrets are handled, and how
to operate, debug, and change the system safely.

This wiki deliberately documents **KioskConfig only** — the NixOS system,
images, services, and deployment pipeline. The RadiantWave application itself
(C++, SDL3) lives in its own repository and is treated here as a published
artifact that KioskConfig consumes.

The pages are written for two audiences:

- A non-technical reader who wants to understand the purpose and moving parts
  in plain language.
- A slightly technical reader who needs the exact files, commands, services,
  and failure modes to work on the system confidently.

## Pages

1. [What KioskConfig Is](01-overview.md) — purpose, mental model, how a kiosk
   works end to end, and what belongs (and does not belong) in this repository.
2. [Repository Map](02-repository-map.md) — every directory and file explained.
3. [The Flake and Machine Configurations](03-flake-and-configs.md) — inputs,
   outputs, channel selection, system variants, hardware reports, disks, and
   the zero-touch images.
4. [Boot, Display, and the Kiosk Session](04-boot-and-display.md) — Plymouth,
   getty autologin, the display backend switch, KMSDRM vs Wayland/Cage,
   rotation, logging, and crash/restart behavior.
5. [Audio, Users, and Local Services](05-audio-and-session-services.md) —
   PipeWire, WirePlumber, the audio-init unit, kiosk user, backups, polkit and
   sudo rules, and local data.
6. [Updates, Channels, and the Live App Updater](06-updates-and-channels.md) —
   `autoUpgrade`, `main` vs `dev`, published manifests, Attic caches, the
   manifest-based app updater, and Gitea/GitHub migration.
7. [Networking, Tailscale, Headscale, and Support Lookup](07-networking-tailscale-headscale.md)
   — NetworkManager, self-hosted Headscale, license-key node naming, the
   portal-minted enrollment key flow, the admin machines lookup, and security
   properties.
8. [Storage, Users, SSH, and Security](08-storage-users-security.md) — disk
   layouts, XFS/EFI partitions, SSH access, secrets policy, firewall, and
   threat model.
9. [CI Pipelines and Image Builds](09-ci-and-images.md) — GitHub Actions,
   runners, triggers, cache preflight, image naming, publishing, and how to
   fire a build.
10. [Zero-Touch Installation](10-zero-touch-install.md) — what happens when a
    USB ISO boots, how the disk is formatted, how NixOS is installed, and what
    the operator must do.
11. [Operations Runbook](11-operations-runbook.md) — common commands and
    step-by-step procedures for inspecting, deploying, rolling back, rotating
    credentials, adding hardware, and debugging.
12. [Glossary and FAQ](12-glossary-and-faq.md) — plain-language definitions of
    every term used in this wiki and answers to common questions.
13. [Support Troubleshooting (Staff Phone Workflow)](13-support-troubleshooting.md)
    — a "what's your problem?" decision guide for staff helping customers over
    the phone, safe remote checks, and when/how to report a genuine bug.

## The shortest possible summary

KioskConfig is a **NixOS flake** that builds the entire operating system for a
RadiantWave home kiosk. It does not contain the RadiantWave application source;
instead it points at a published RadiantWave application closure (from an Attic
binary cache), builds a NixOS system that launches that application directly on
DRM/KMS (with a Cage/Wayland fallback), and produces bootable installer images.
Machines automatically re-evaluate the flake from GitHub every ten minutes and
switch to the newest generation without a reboot. The RadiantWave app also has
a faster, separate two-minute live updater that swaps just the application
closure.

```text
                     GitHub (KioskConfig flake)
                     ├─ main  = production channel
                     └─ dev   = development channel
                              │
          every 10 min        │  nixos-rebuild switch --impure --flake
      system.autoUpgrade ────┼──────────────────────────────┐
                              ▼                              ▼
                       NixOS generation              RadiantWave app
                       (systemd, drivers,            published manifest
                        kiosk services)               (every 2 min live
                                                       pointer swap)
                              │
                              ▼
                     Home kiosk hardware
                   (NUC, commercial, android, RPi)
                              │
                              ├─ DRM/KMS → RadiantWave directly
                              ├─ PipeWire audio
                              ├─ NetworkManager Wi-Fi
                              └─ Tailscale → Headscale control plane
                                   (node named after the license key)
```
