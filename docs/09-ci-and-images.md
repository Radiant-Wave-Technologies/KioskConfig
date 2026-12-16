# 9. CI Pipelines and Image Builds

All bootable images are built by GitHub Actions on a persistent self-hosted
runner named `orion-lxc`. Do not add per-branch copies of workflows; the same
workflow file works for `main`, `dev`, tags, and manual dispatch.

## Workflows

| File | Builds | Artifact |
|---|---|---|
| `.github/workflows/build.yml` | x86_64 ISO images: `home-iso`, `commercial-iso`, `android-iso` | `.iso` |
| `.github/workflows/build-rpi.yml` | Raspberry Pi 5 SD image: `radiantwavehome-rpi` | `.img.zst` |

### Triggers

Both workflows have the same trigger model:

- **push to `dev`** — builds development images for the pushed commit.
- **push of any new git tag** — builds production images for the tagged commit
  (tags live on `main`).
- **`workflow_dispatch`** — manual run with a required `branch` choice:
  - `main` -> production channel images
  - `dev` -> development channel images

For manual runs, `inputs.branch` is used as the ref to clone. For push runs,
the ref that triggered the workflow is used (`dev` for branch pushes, or the
tag name for tags). The workflow step `Resolve build ref` writes `BUILD_REF`.

### Environment

Both workflows set `NIX_CONFIG`:

```ini
extra-substituters = https://attic.radiantwavetech.com/radiantwave https://attic.radiantwavetech.com/radiantwave-dev https://nixos-raspberrypi.cachix.org
extra-trusted-public-keys = radiantwave:… radiantwave-dev:… nixos-raspberrypi.cachix.org-1:…
tarball-ttl = 0
```

- Both app channels and the Raspberry Pi Cachix are substituters so either
  channel builds without compiling dependencies.
- The public keys correspond to the Attic caches and RPi Cachix.
- `tarball-ttl = 0` ensures the eval-time manifest fetch is fresh, not an
  hour-old cached copy on the persistent runner.

There are no CI secrets required for the image build itself anymore: the app
closure is published by RadiantWave CI, and there is no preauth key or age
identity to inject.

## x86 workflow (`build.yml`) in detail

Job: `build`, runs on `orion-lxc`, matrix with `fail-fast: false`,
`max-parallel: 1` so variants build in deterministic order on the single
runner:

1. `home` — system `home-iso`, target `isoImage`, output `iso/*.iso`,
   manifest `manifest.json`
2. `commercial` — system `commercial-iso`, same target/ext/manifest
3. `android` — system `android-iso`, same target/ext/manifest

Steps:

1. **Resolve build ref** — sets `BUILD_REF` as described above.
2. **Clone repository** — cleans the workspace and shallow-clones
   `https://github.com/Radiant-Wave-Technologies/KioskConfig.git` at
   `BUILD_REF`; prints the commit.
3. **Determine channel** — runs
   `nix eval --impure --raw .#channelName`; if the result is `radiantwave`,
   `CHANNEL_LABEL=prod`, else `dev`. Also records `CHANNEL` and `CHANNEL_LABEL`
   for later steps.
4. **Verify published app closure is in the channel cache** — a fast failure
   guard:
   - reads `channelAtticUrl` and `channelManifestDir` from the flake,
   - curls the channel's manifest (per matrix `manifest`),
   - extracts `storePath` from the JSON,
   - derives the store hash (`basename | cut -d- -f1`) and requests
     `<attic>/<hash>.narinfo`.
   If the `.narinfo` is missing, the image would attempt to compile
   RadiantWave from source (impossible here — no app source) or fail; the step
   exits with a clear error. RadiantWave CI publishes the manifest only after
   its Attic push succeeds, so triggering RadiantWave's build first is part of
   the release recipe.
5. **Prepare output directory** — `$RUNNER_TEMP/radiantwave`.
6. **Build** — `export NIXPKGS_ALLOW_UNFREE=1`, sources the Nix profile, runs
   `nix build -L --impure ".#nixosConfigurations.<system>.config.system.build.isoImage"`.
   Because eval reads the manifest, `--impure` is required. The closure comes
   from the channel manifest and its Attic cache.
7. **Publish** — names the file
   `radiantwave-<variant>-<channel-label>-<YYYY-MM-DD_HH-MM-SS>.iso`, copies it
   from `result/iso/*.iso`, and `scp`s it to
   `157.245.124.103:/mnt/infrastructure_data/files/images/`, which is served at
   `https://files.radiantwavetech.com/images/<filename>`.

Example naming:
- `radiantwave-home-dev-2026-12-16_00-33-06.iso`
- `radiantwave-commercial-prod-2026-…iso`

### Why the sequence matters

KioskConfig's image build bakes the exact app closure announced in the
manifest. The standard recipe is therefore:

```text
push/merge RadiantWave app change
        ↓
RadiantWave CI builds & publishes to Attic + manifest
        ↓
push/merge KioskConfig change (or manual dispatch)
        ↓
KioskConfig CI verifies closure in Attic → builds images → uploads
```

If KioskConfig CI runs before the RadiantWave build finishes publishing the
manifest, the preflight either checks the old closure (if manifest still old)
or fails if the announced path is not yet in Attic.

## Raspberry Pi workflow (`build-rpi.yml`)

Same structure and triggers, one matrix entry:

- label `rpi`, system `radiantwavehome-rpi`, target `sdImage`, output
  `sd-image/*.img.zst`, arch `aarch64-linux`, manifest
  `aarch64-manifest.json`.

Steps are the same: resolve ref, clone, determine channel, check that the
aarch64 app closure hash has a `.narinfo` in the channel Attic cache, prepare,
build, and publish to the same images directory with filename
`radiantwave-rpi-<channel-label>-<timestamp>.img.zst`.

The runner emulates aarch64 so this build is slower than native x86.

### Cancellation note for operators

The workflows have separate runs. Only one job runs at a time on
`orion-lxc`. If an old run (for example a slow RPi build) is still in progress
or queued when you need an x86 image, cancel that run in GitHub Actions so the
x86 matrix can start.

## Local Raspberry Pi build helper (`build-rpi.sh`)

For building on a workstation without GitHub Actions:

- Uses Podman with a `nixos/nix:latest` container.
- Persists `/nix/store` and `/nix/var/nix` in Podman volumes `home-nix-store`
  and `home-nix-state`.
- Mounts the repository at `/repo` and writes the image to the repo root as
  `radiantwave-raspberrypi-<timestamp>.img.zst`.
- Configures flakes, substituters (cache.nixos.org, RPi Cachix, both Attic
  repos), trusted keys, `max-jobs = 4`, `tarball-ttl = 0`, and builds
  `. #nixosConfigurations.radiantwavehome-rpi.config.system.build.sdImage`
  with `--impure --fallback --print-build-logs`.
- Note the script's built config name is `radiantwavehome-rpi`; it does not
  accept a branch parameter and uses the current checkout's channel block.

## Manual dispatch recipes

Use GitHub UI/`gh`:

```bash
# development x86 ISOs (home, commercial, android in order)
gh workflow run build.yml -R Radiant-Wave-Technologies/KioskConfig \
  -f branch=dev

# production x86 ISOs (from main)
gh workflow run build.yml -R Radiant-Wave-Technologies/KioskConfig \
  -f branch=main

# development Raspberry Pi image
gh workflow run build-rpi.yml -R Radiant-Wave-Technologies/KioskConfig \
  -f branch=dev

# production Raspberry Pi image
gh workflow run build-rpi.yml -R Radiant-Wave-Technologies/KioskConfig \
  -f branch=main
```

Watch runs:

```bash
gh run list --repo Radiant-Wave-Technologies/KioskConfig --branch dev --limit 5
gh run watch <run-id> --repo Radiant-Wave-Technologies/KioskConfig
```

Publishing target:

- Images are uploaded over SSH/SCP to the infrastructure host's
  `/mnt/infrastructure_data/files/images/` directory.
- They are publicly downloadable at
  `https://files.radiantwavetech.com/images/<filename>`.
- Old images can accumulate; `tools/archive-images.sh` is a helper for
  archiving/cleaning them on the file server.

## What is not built by KioskConfig CI

- The RadiantWave application itself. RadiantWave CI builds and publishes it
  (`radiantwave` or `radiantwave-dev` Attic cache + manifest + aarch64
  manifest).
- Updates to the Headscale server or portal. Those are separate deployments.

Next: [Zero-Touch Installation](10-zero-touch-install.md).
