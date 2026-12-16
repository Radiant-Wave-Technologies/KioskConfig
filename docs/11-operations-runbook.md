# 11. Operations Runbook

This is the practical "what do I type?" page. Commands assume you have the
KioskConfig checkout locally and SSH access to the kiosk as `root` with the
administrator key (`~/.ssh/id_ed25519`).

## Inspecting a kiosk

```bash
ssh root@<ip>
hostnamectl
cat /run/current-system/nixos-version
cat /etc/hostname

# Which KioskConfig commit/config is running
readlink -f /run/current-system
# (the booted generation path and /run/current-system/configurationRevision)

# Display backend / app process
ps -eo pid,etimes,cmd | grep -E 'radiantwave|cage|seatd' | grep -v grep
tail -n 60 /home/kiosk/.local/radiantwave/log.txt
grep -E 'SDL video driver|RenderPresent|Error|FATAL' \
  /home/kiosk/.local/radiantwave/log.txt | tail -20
tail -n 30 /tmp/home.log

# Does the app own a DRM framebuffer?
for f in /sys/kernel/debug/dri/*/state; do
  grep -q 'allocated by = .radiantwave' "$f" && echo "$f"
done

# Networking / tailnet
tailscale status
tailscale status --json | grep -m1 -A2 HostName
systemctl status tailscaled radiantwave-tailscale-auth.service --no-pager
journalctl -u radiantwave-tailscale-auth.service -n 40 --no-pager

# Updates
systemctl is-active nixos-upgrade.timer radiantwave-updater.timer
systemctl list-timers --all | grep -E 'nixos-upgrade|radiantwave'
journalctl -u nixos-upgrade.service -n 40 --no-pager
journalctl -u radiantwave-updater.service -n 30 --no-pager
readlink -f /var/lib/radiantwave/current
ls -l /var/lib/radiantwave/current /var/lib/radiantwave/.current-root

# Audio
systemctl --user -M kiosk@ status pipewire wireplumber radiantwave-audio-init
sudo -u kiosk XDG_RUNTIME_DIR=/run/user/1000 wpctl status
journalctl --user-unit pipewire --no-pager -n 30 2>/dev/null || true
```

### Restarting things

```bash
# Restart just the kiosk session/application (relaunches via getty auto-login)
systemctl restart getty@tty1

# Force an immediate live app-manifest check
systemctl start radiantwave-updater.service

# Force an immediate OS update from GitHub
systemctl start nixos-upgrade.service

# Restart Tailscale enrollment/rename check
systemctl restart radiantwave-tailscale-auth.service
```

### Data locations

```
/home/kiosk/.local/radiantwave/
├── config.yaml              # app settings (YAML)
├── radiantwave.db           # SQLite DB (system_kv: license, email, tokens, etc.)
├── radiantwave.db-wal/-shm  # SQLite WAL
├── license.txt              # mirror of active license key
├── log.txt                  # app log
├── schedule_cache.json      # cached schedule (ETag/304)
├── audio/                   # downloaded audio files
/home/kiosk/.local/radiantwave-backup/  # copy made before each OS upgrade
```

## Deploying a config change to one kiosk

From the workstation with the repo (evaluation happens on the target by
default with `--target-host`? For exact behavior, either run on the machine
itself or use):

```bash
# On the kiosk directly (fetches GitHub/config, builds or substitutes, switches)
ssh root@<ip>
nixos-rebuild switch --impure \
  --flake 'git+https://github.com/Radiant-Wave-Technologies/KioskConfig.git?ref=dev#radiantwavehome'

# From workstation targeting the kiosk (flake evaluated locally; requires
# local nix and the published store path available/substitutable)
NIXPKGS_ALLOW_UNFREE=1 nixos-rebuild switch --impure \
  --target-host root@<ip> --flake .#radiantwavehome
```

After switching generations that replace the app closure, either restart
`getty@tty1` or let the live updater swap/restart the app. Check the app log
afterward.

## Building and evaluating locally

```bash
# Parse/check syntax of the flake (Linux or macOS for eval; x86 build needs Linux)
nix-instantiate --parse flake.nix

# Which channel is this checkout?
nix eval --impure --raw .#channelName

# Evaluate a system's derivation path (requires the published app path)
NIXPKGS_ALLOW_UNFREE=1 nix eval --impure --raw \
  .#nixosConfigurations.radiantwavehome.config.system.build.toplevel.drvPath

# Build a system closure
NIXPKGS_ALLOW_UNFREE=1 nix build --impure \
  .#packages.x86_64-linux.radiantwavehome

# Build an ISO on a Linux x86 builder
NIXPKGS_ALLOW_UNFREE=1 nix build --impure \
  .#nixosConfigurations.home-iso.config.system.build.isoImage

# Build the RPi SD image
./build-rpi.sh
```

The flake exposes helper outputs:

```bash
nix eval --impure --raw .#channelName        # radiantwave or radiantwave-dev
nix eval --impure --raw .#channelAtticUrl    # Attic URL for the channel
nix eval --impure --raw .#channelManifestDir # manifest directory URL
```

## Triggering CI builds

See [CI Pipelines and Image Builds](09-ci-and-images.md) for full detail.

```bash
# RadiantWave app dev build: push/merge to radiantwave dev, or dispatch:
gh workflow run build.yml -R Radiant-Wave-Technologies/radiantwave

# KioskConfig x86 dev images (home, commercial, android)
gh workflow run build.yml -R Radiant-Wave-Technologies/KioskConfig -f branch=dev

# KioskConfig x86 prod images
gh workflow run build.yml -R Radiant-Wave-Technologies/KioskConfig -f branch=main

# KioskConfig Raspberry Pi dev/prod
gh workflow run build-rpi.yml -R Radiant-Wave-Technologies/KioskConfig -f branch=dev
```

KioskConfig image builds are quick-blocked by the "Verify published app closure
is in the channel cache" step if RadiantWave CI hasn't published the manifest
yet. Always wait for the RadiantWave dev build to succeed and check the
manifest with:

```bash
curl -fsS https://files.radiantwavetech.com/radiantwave-dev/manifest.json
```

Then watch KioskConfig CI:

```bash
gh run list --repo Radiant-Wave-Technologies/KioskConfig --branch dev --limit 5
gh run watch <run-id> --repo Radiant-Wave-Technologies/KioskConfig
```

Images appear at:
`https://files.radiantwavetech.com/images/radiantwave-<variant>-<dev|prod>-<timestamp>.<ext>`.
The publish step copies to `157.245.124.103:/mnt/infrastructure_data/files/images/`.

## Rolling back a bad generation

```bash
# On the kiosk
nixos-rebuild switch --rollback

# or choose a specific generation
nix-env --list-generations --profile /nix/var/nix/profiles/system
nix-env --switch-generation <number> --profile /nix/var/nix/profiles/system
/run/current-system/bin/switch-to-configuration switch
```

The app pointer can also be moved manually by editing
`/var/lib/radiantwave/current` (it is a symlink), but normally the live updater
manages it from the channel manifest. The old app closure remains in
`/nix/store` until garbage collection, so emergency rollback can point
`current` back at the previous store path and restart `getty@tty1`.

## Headscale / portal operations

On the infrastructure droplet:

```bash
ssh nclack@157.245.124.103

# Inspect Headscale
Use docker on the host:
docker exec headscale headscale nodes list
docker exec headscale headscale users list
docker exec headscale headscale preauthkeys list

# Expire an old preauth key (id shown by list)
docker exec headscale headscale preauthkeys expire -i <id> --force

# Create an API key for the portal (place in Vercel env HEADSCALE_API_KEY)
docker exec headscale headscale apikeys create --expiration 8760h
```

Portal environment (Vercel project `bill-gouldds-projects/radiantwavetech-website`):

- `HEADSCALE_API_KEY` — required for `/admin/machines` and
  `/api/v1/machines/tailnet-key`.
- Optional `HEADSCALE_API_URL` (default `https://hs.radiantwavetech.com`) and
  `HEADSCALE_USER_ID` (default `"2"`, user `radiantwave`).

To test the portal minting endpoint directly:

```bash
curl -sS -X POST https://www.radiantwavetech.com/api/v1/machines/tailnet-key \
  -H 'content-type: application/json' \
  -d '{"email":"<customer email>","licenseKey":"<16-char key>"}' | jq .expiresAt
```

Never paste the returned key into a ticket/channel; delete/expire the Headscale
key if you test it.

## Changing a machine's channel / promoting dev -> main

1. On `main`, ensure the `channel` block in `flake.nix` is:
   ```nix
   channel = { atticRepo = "radiantwave"; gitRef = ""; };
   ```
   On `dev` it must be:
   ```nix
   channel = { atticRepo = "radiantwave-dev"; gitRef = "?ref=dev"; };
   ```
   These two values are the only intentional difference between the branches.
   When merging dev into main, reconcile just this block back to main's values.
2. Merge RadiantWave `dev` -> `main`, tag a release (for example `v1.20`), push
   the tag; RadiantWave CI builds and publishes the production closure +
   manifest.
3. Merge KioskConfig `dev` -> `main`; push/tag. The dev->main merge carries all
   code/config/tests; check the channel block after merging.
4. Existing main machines auto-upgrade within 10 minutes to the new commit and
   their live updater picks up the new prod app closure within 2 minutes.
5. Keep Gitea synchronized (`git push origin <branch> && git push archive
   <branch>`) until all legacy machines have migrated.

## Adding a new hardware variant

1. Determine the disk device and partition layout; copy an existing
   `*-disk-config.nix` and adjust `device`.
2. Capture a hardware report on the actual machine:
   `sudo nix shell nixpkgs#nixos-facter -c nixos-facter -o facter-<model>.json`
   and commit it.
3. Add a `mkHomeSystem` entry in `flake.nix` (or `mkRpiHomeSystem` for Pi)
   with `hostName`, `diskModule`, `upgradeFlakeRef`, and appropriate
   `extraModules` (including the `radiantwaveUpdaterModule` with the correct
   manifest/baseline).
4. Add matching `packages.x86_64-linux.<name>` and, if it needs an installer,
   a `mkIso` entry and a CI matrix row in `.github/workflows/build.yml`.
5. Optionally add legacy aliases matching the naming style.
6. Evaluate locally, build the closure/ISO on a Linux builder, test on the
   hardware, then push dev.

## Rotating the Headscale API key

1. Create a new API key on the Headscale host:
   `docker exec headscale headscale apikeys create --expiration 8760h`.
2. Update `HEADSCALE_API_KEY` in Vercel (production + preview) without
   committing it; redeploy or let the next deployment pick it up.
3. Expire the old Headscale API key (`headscale apikeys list` to get id, then
   `headscale apikeys expire -i <id> --force` or delete).
4. No kiosk changes are needed: kiosks never hold the Headscale API key.

## Rotating kiosk enrollment

There is no fleet preauth key to rotate. Each enrollment requests a fresh
single-use key from the portal. If a license is compromised, deactivate or
rotate the license in the portal/admin; future portal mint requests fail
validation. Existing Tailscale node keys persist until the node is removed in
Headscale or its local `/var/lib/tailscale` state is wiped.

## Troubleshooting quick reference

| Symptom | Checks / fix |
|---|---|
| Black screen or console text instead of app | Check `/tmp/home.log`; confirm `SDL_VIDEODRIVER=kmsdrm` in the process env; check app log `SDL video driver: kmsdrm`; check DRM state for app framebuffer. For virtual GPUs that reject ARGB8888, use real hardware or upstream SDL with XRGB fix (not a custom KioskConfig patch). |
| App exits repeatedly | `journalctl -u getty@tty1`; `/tmp/home.log`; check app log for fatal SDL/audio errors; `systemctl restart getty@tty1`. |
| Audio missing / too quiet | `systemctl --user -M kiosk@ status pipewire wireplumber radiantwave-audio-init`; `wpctl status`; check sink not muted/100% via the audio-init unit; app log `Audio` lines. |
| Volume change freezes app | Fixed in RadiantWave dev app (deadlock in AudioManager::setVolume). Check `/var/lib/radiantwave/current` points to a closure containing the fix. |
| Kiosk not on tailnet / wrong node name | `journalctl -u radiantwave-tailscale-auth.service`; confirm `license.txt` and SQLite `email_address` exist; check portal endpoint/Headscale is reachable; check `tailscale status`. Existing node wrong name → `tailscale set --hostname=<license alnum lowercase>`. |
| `/admin/machines` says tailnet lookup unavailable | `HEADSCALE_API_KEY` missing/invalid in Vercel env or Headscale unreachable; portal still shows license rows. |
| Auto-upgrade failing | `journalctl -u nixos-upgrade.service`; check GitHub URL/reachability, flake eval errors, disk space; `nixos-rebuild switch --impure --flake ...` manually to see error. |
| New image build fails at cache preflight | RadiantWave dev/main CI hasn't published manifest/Attic closure yet; wait for app CI, verify manifest store path and `narinfo`. |
| New image build failed mid-commercial/android | Check GitHub Actions run; runner is single (`orion-lxc`), old runs may need cancellation. |
| App updater did not pick up new app | `journalctl -u radiantwave-updater.service`; ensure `current` symlink differs; run `systemctl start radiantwave-updater.service`. |
| Installer formatted wrong disk | Stop; the ISO matched the wrong disk layout. Re-run with the correct variant ISO. |
| Cannot SSH to kiosk | Attach keyboard/serial or local network; ensure machine has network and SSH key matches `myKey`; check firewall/tailnet. |

Next: [Glossary and FAQ](12-glossary-and-faq.md).
