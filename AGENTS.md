# AGENTS.md

## What this repo is

NixOS flake that defines home systems running the RadiantWave app. Not application code — this is the OS image and deployment configuration. The app itself is not pinned or built here: each channel's **published manifest** (served from `files.radiantwavetech.com`, pushed by RadiantWave CI to Attic) is the single source of truth for the baked closure.

Hosted on GitHub: `https://github.com/Radiant-Wave-Technologies/KioskConfig` (remote `origin`). The old Gitea instance is kept as the `archive` remote purely so pre-migration systems can finish switching themselves over — see [Migration off Gitea](#migration-off-gitea).

## Prod/dev split

Two branches — `main` (prod) and `dev`. There are **no `-dev` configs**: each hardware target has exactly one config, and the branch selects its channel via the single `channel` block at the top of `flake.nix`:

- `main`: `atticRepo = "radiantwave"`, `gitRef = ""` (default branch).
- `dev`: `atticRepo = "radiantwave-dev"`, `gitRef = "?ref=dev"`.

Everything downstream (the configs, ISOs, updater module, autoUpgrade refs) reads from `channel`, so a `dev`→`main` merge carries your changes automatically — no copying between sibling configs. To flip a channel, change only those two `channel` values. When merging, reconcile just this one block.

**No app version is pinned anywhere.** At eval time `flake.nix` fetches the channel's published manifest (`https://files.radiantwavetech.com/<atticRepo>/<manifestFile>`) with `builtins.fetchurl` and bakes its `storePath` verbatim as the app closure. Nix substitutes that exact closure from the channel's Attic cache, so images always match what RadiantWave published and never compile the app from source. Because that fetch is impure (no hash), **every eval that reaches the app needs `--impure`**: CI, local `build-rpi.sh`, and the home system's `system.autoUpgrade` (which passes `--impure`). `tarball-ttl = 0` is set in CI and on the homes so a rebuild never reuses a stale manifest.

Both repos are public: all git access from the homes, in flake/upgrade refs, and in CI is plain HTTPS (`git+https://...` / `https://...`), no SSH keys or access tokens. Don't reintroduce `git+ssh` URLs in flake/upgrade refs.

## Key commands

```bash
# Build a system closure (any config name from flake.nix).
# --impure is required: the app closure comes from the channel manifest,
# fetched at eval time (see the prod/dev split above).
nix build --impure .#nixosConfigurations.<name>.config.system.build.toplevel

# Build a bootable ISO
nix build --impure .#nixosConfigurations.<name>.config.system.build.isoImage

# Deploy to a remote home over SSH
nixos-rebuild switch --impure --flake .#<name> --target-host root@<host>

# Push build result to Attic cache (not currently wired into any config)
attic push home ./result

# Evaluate available config names (pure-safe: does not force the app fetch)
nix eval .#nixosConfigurations --apply builtins.attrNames
```

## Config variants

One config per hardware target. Dev/prod is the branch, not the config — see `channel` in `flake.nix`:

| Name | Target hardware | Disk device | App closure |
|---|---|---|---|
| `radiantwavehome` | Intel NUC 14 (NVMe) | `/dev/nvme0n1` | channel manifest `manifest.json` |
| `radiantwavehome-commercial` | Commercial HW (SATA) | `/dev/sda` | channel manifest `manifest.json` |
| `radiantwavehome-android` | Intel NUC 14, rotated display | `/dev/nvme0n1` | channel manifest `manifest.json` |
| `radiantwavehome-rpi` | Raspberry Pi 5 (SD image) | — | channel manifest `aarch64-manifest.json` |

On the `dev` branch, the same four configs read the `radiantwave-dev` manifests (`?ref=dev`).

Every variant sets its own `networking.hostName` (same as the config name) and `system.configurationRevision`, so `tools/find_systems.zsh` can identify fleet members.

### USB images (zero-touch installers)

Each ISO installs exactly one closure using that closure's disk layout (`mkIso` in `flake.nix` derives both from the target config name):

| ISO | Installs | Disk layout |
|---|---|---|
| `home-iso` | `radiantwavehome` | NVMe (`disk-config.nix`) |
| `commercial-iso` | `radiantwavehome-commercial` | SATA (`commercial-disk-config.nix`) |
| `android-iso` | `radiantwavehome-android` | NVMe |

These same names build **dev-flavored** images when the flake is checked out on the `dev` branch (the channel block selects the dev manifest, attic repo, and upgrade ref), so there are no separate `-dev` ISOs.

The installer lives once in `zero-touch-installer.nix` and is parameterized by `targetConfig`. Adding a new variant = add the `nixosConfigurations.*` entry, a matching `packages.x86_64-linux.*` line, and an ISO if needed.

Raspberry Pi systems are built as SD images, not ISOs:
`nix build --impure .#nixosConfigurations.radiantwavehome-rpi.config.system.build.sdImage` (see `build-rpi.sh`).

## Hardware facter reports

`facter.json` is a hardware report captured on a **NUC 14**. It is currently applied to **every x86 variant**, including the commercial SATA hardware — acceptable until per-model reports exist.

To generate a report for a hardware model:

1. Boot that hardware from any NixOS live image (the home installers work).
2. With real peripherals attached (display(s), audio), run:
   ```bash
   sudo nix shell nixpkgs#nixos-facter -c nixos-facter -o facter-<model>.json
   ```
3. Commit `facter-<model>.json` to the repo root.
4. Wire it up at the marked spot in `flake.nix` (`facter.reportPath` inside `mkHomeSystem`) by selecting the right file per variant.

Regenerate when major hardware changes, not on a schedule — reports are snapshots. RPi configs don't use the facter module, so no report is needed there.

## CI

`.github/workflows/build.yml` and `build-rpi.yml` — triggered on pushes to `dev`, on new tags (production), and by `workflow_dispatch`, all on the GitHub self-hosted `orion-lxc` runner. They build and publish exactly the closure the channel manifest announces, so a release is published by RadiantWave CI alone; there is no `flake.lock` bump to make here. Both workflows set `tarball-ttl = 0` and fail fast if the announced closure is not in the channel's Attic cache.

There is no Gitea CI. The old `.gitea/workflows/` copies were removed, so pushing to the `archive` remote builds nothing. The GitHub workflows clone the triggering ref over anonymous HTTPS (public repo, no deploy key) and stage artifacts in `$RUNNER_TEMP`, which means the ref being built must exist on GitHub.

Manual runs take an explicit `branch` choice — `main` (production) or `dev` (development) — and ignore the ref selected in the UI. The four manual actions are: `build.yml` + `branch=main` (production ISOs), `build.yml` + `branch=dev` (development ISOs), `build-rpi.yml` + `branch=main` (production SD image), and `build-rpi.yml` + `branch=dev` (development SD image). A new tag pushed on `main` triggers both workflows automatically and builds that tag, producing `-prod-` images without any manual step.

## Migration off Gitea

Every flake and upgrade reference points at GitHub over plain HTTPS:

- prod (`main`): `git+https://github.com/Radiant-Wave-Technologies/KioskConfig.git`
- dev (`dev`): `git+https://github.com/Radiant-Wave-Technologies/KioskConfig.git?ref=dev`

Nothing in the tree may send a home or a person back to the old host. The Gitea repo survives only as the exit ramp for systems baked before the migration:

1. Those systems poll `git+https://gitea.radiantwavetech.com/RadiantWaveTech/KioskConfig.git` every 10 minutes (`system.autoUpgrade`, `--refresh --impure`).
2. Pushing the migration commit there makes their next run evaluate this flake and `switch` to it.
3. That switch rewrites `nixos-upgrade.service` with the GitHub `flake` ref, so the run after that fetches from GitHub. No home has to be touched by hand. The Gitea copy no longer has CI workflows — it only serves the flake to systems that have not migrated yet.

It only completes while all of these hold:

- The Gitea repo stays public (old homes carry no tokens or keys) and keeps `main` as its default branch, plus `dev` for dev-channel systems.
- The migration commit reaches **both** remotes on **both** branches. Miss one and those homes keep re-fetching their own old config and never move.
- The GitHub repo stays public: after the switch, anonymous HTTPS cloning of GitHub is the home's only upgrade path.
- The `dev` branch must exist on GitHub. Dev-channel homes poll `...?ref=dev`, so until `dev` is pushed to `origin` their auto-upgrade cannot resolve at all.

```bash
git push origin main && git push archive main
git push origin dev  && git push archive dev
```

`tools/find_systems.zsh <subnet>` shows the fleet's `rev`; on a sample home `systemctl cat nixos-upgrade.service | grep -i github` confirms the unit now points at GitHub. Once every system has switched, the Gitea repo can be archived.

## Important gotchas

- **Disk device differs by variant**: `disk-config.nix` uses `/dev/nvme0n1`, `commercial-disk-config.nix` uses `/dev/sda`. `mkIso` pairs each ISO with the correct layout automatically — keep new ISOs paired correctly.
- **Legacy aliases are permanent**: `nixosConfigurations.radiantwavekiosk*` and `kiosk-iso` in `flake.nix` exist so pre-rename `nixos-upgrade.service` refs still resolve. Never delete them; the comment above them explains why.
- **Changing a config name** requires updating that config's `upgradeFlakeRef` in `flake.nix` (it embeds the name).
- **The `channel` block is the dev/prod toggle** in `flake.nix` — `atticRepo` and `gitRef`. When merging `dev`→`main`, keep this block's values for the target branch; only this block differs between branches.
- **`rotated_display.nix` uses `mkForce`** on `loginShellInit` — it replaces the entire home startup script from `configuration.nix`; don't edit both.
- **Auto-update**: `system.autoUpgrade` runs every 10 min (`*:00/10`) with `--refresh --impure`, operation `switch`, no auto-reboot. A `radiantwave-backup` rsync runs before each attempt. The health-check/rollback service is written but commented out in `configuration.nix`.
- **Live app updater**: each config's `radiantwaveUpdaterModule` points at a per-arch manifest — x86 uses `<repo>/manifest.json`, RPi uses `<repo>/aarch64-manifest.json` (via the `manifestFile` arg). A 2-min timer polls it and fetches the announced closure from the channel's Attic repo. RPi live updates require RadiantWave CI to publish both an aarch64 closure and `aarch64-manifest.json`; until then the RPi stays on the baked baseline.
- **App closure comes from Attic**: both channels (`radiantwave`, `radiantwave-dev`) are configured as trusted substituters in `configuration.nix`, so the baked app and its updates are substituted, never compiled, on the homes. nixpkgs deps still come from cache.nixos.org.
- **Secrets**: no plaintext secrets in-tree. Encrypted age secrets live in `secrets/` (public key in `secrets/age.pub`; ciphertexts committed); the fleet age identity is the GitHub Actions secret `KIOSK_AGE_KEY` for CI image builds and `/var/lib/radiantwave-secrets/age.key` on homes. `autoUpgrade` picks up rotated ciphertexts from the flake revision without any CI secret change; `configuration.nix` decrypts on demand at runtime. See `secrets/README.md` for rotation and first-time key provisioning. Never commit `secrets/*.key` or plaintext values. If either repo goes private, re-add auth via `nix.settings.access-tokens` in `configuration.nix`.
- **App inputs**: there are none. Do not re-add a pinned `radiantwave` flake input or an `appVersion`; that is exactly what drifted from the published releases. The manifest is the source of truth.
- **SSH keys on machines are inbound-only** (`authorizedKeys` for admin access); outbound git is HTTPS. The root key in `zero-touch-installer.nix` must stay in sync with `myKey` in `configuration.nix`.

## File map

- `flake.nix` — entry point: inputs, the `channel` dev/prod selector, builders (`mkHomeSystem`, `mkRpiHomeSystem`, `mkIso`), all system definitions, facter report wiring
- `configuration.nix` — shared NixOS config (packages, services, kiosk user, auto-upgrade, health check, VM variant)
- `secrets.nix` — installs the fleet age identity on CI-built images (`KIOSK_AGE_KEY`, write-if-missing only)
- `secrets/` — age-encrypted secret ciphertexts, public key, and rotation README
- `zero-touch-installer.nix` — parameterized USB installer module used by all three ISOs
- `disk-config.nix` — NVMe disk layout (NUC)
- `commercial-disk-config.nix` — SATA disk layout (commercial HW)
- `rotated_display.nix` — portrait display override for Android variant
- `facter.json` — hardware facter report (NUC 14)
- `assets/` — logo and splash image
- `plymouth-theme/` — boot splash theme
- `tools/find_systems.zsh` — subnet sweep for fleet inventory over SSH
- `build-rpi.sh` — containerized RPi SD-image build helper
- `PLAN-*.md`, `report.md`, `timeline.csv`, `kiosk-url-changes.csv` — planning/history notes, not configuration
