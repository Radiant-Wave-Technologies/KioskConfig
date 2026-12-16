# 6. Updates, Channels, and the Live App Updater

KioskConfig has two independent update mechanisms. Confusing them causes most
operational misunderstandings, so they are separated here explicitly.

## Update path 1 — the whole operating system (`system.autoUpgrade`)

Defined in `configuration.nix`:

```nix
system.autoUpgrade = {
  enable = true;
  flake = upgradeFlakeRef;
  dates = "*:00/10";
  flags = [ "--refresh" "--impure" "-L" ];
  operation = "switch";
};
```

What this means:

- **Every 10 minutes** (`*:00/10` — at :00, :10, :20, ...), systemd starts
  `nixos-upgrade.service`.
- `radiantwave-backup.service` is ordered before it and copies the kiosk data
  directory.
- The unit runs `nixos-rebuild switch --refresh --impure -L --flake
  <upgradeFlakeRef> --upgrade`.
- `--refresh` tells Nix to re-fetch the flake input from GitHub instead of
  trusting its cache.
- `--impure` is required because evaluating the flake reads the current app
  manifest via `builtins.fetchurl`.
- `switch` builds/downloads the new generation and activates it live. No
  reboot is performed (`operation = "switch"`), although services may restart
  or reload as required.
- `upgradeFlakeRef` comes from the flake and is baked into the generation:
  - dev: `git+https://github.com/Radiant-Wave-Technologies/KioskConfig.git?ref=dev#radiantwavehome`
  - main: `git+https://github.com/Radiant-Wave-Technologies/KioskConfig.git#radiantwavehome`
  (or the corresponding hardware attribute).
- When the attribute name was renamed from `radiantwavekiosk` to
  `radiantwavehome`, the legacy aliases in `flake.nix` let old units evaluate
  the old name once; the switch then rewrites the unit to the new attribute.

The system closure includes Nix settings:

```nix
nix.settings.experimental-features = [ "nix-command" "flakes" ];
nix.settings.accept-flake-config = true;
nix.settings.tarball-ttl = 0;
nix.settings.extra-substituters = [ ".../radiantwave", ".../radiantwave-dev" ];
nix.settings.extra-trusted-public-keys = [ ... ];
```

`tarball-ttl = 0` is important: during autoUpgrade the manifest must be read
fresh from the fileserver, never from an hour-old Nix tarball cache. Both Attic
caches are trusted so the machine can substitute either channel's app closure
(and the current channel's manifest is the one baked at evaluation).

### What can go wrong safely

- If GitHub is unreachable don't worry; `nixos-upgrade` fails and the current
  generation keeps running. Next timer retries.
- If the new evaluation fails or the build fails, the current system is
  untouched (atomic switch behavior). The unit reports failure in the journal.
- If a new generation activates but a service fails, the machine still booted
  into the new system; rollback is possible with
  `nixos-rebuild switch --rollback` or choosing a previous generation.
- The timer is enabled by configuration; there is no apt/yum package manager
  or manual update step on a kiosk.

## Update path 2 — the RadiantWave app (`radiantwave-updater.nix`)

RadianWave releases independently from OS changes. The app updater checks the
channel's app manifest every two minutes and swaps only the application
closure:

```nix
services.radiantwaveUpdater = {
  enable = true;
  manifestUrl = "https://files.radiantwavetech.com/<repo>/manifest.json";
  atticUrl = "https://attic.radiantwavetech.com/<repo>";
  baselinePath = <published store path baked into the generation>;
};
```

### The pointer model

The startup script launches `launchBin`:

- if the updater is enabled: `/var/lib/radiantwave/current/bin/radiantwave`
- otherwise: `/run/current-system/sw/bin/radiantwave`

`/var/lib/radiantwave/current` is a mutable symlink to the currently selected
RadiantWave closure. On first boot/tmpfiles setup it is seeded to
`baselinePath` — the exact store path announced by the manifest when the
system generation was evaluated. That avoids a pointless initial "update" to
the same version.

> Operational note: tmpfiles rule `L` does not overwrite an existing symlink
> from older generations. On an existing machine whose pointer was left at an
> older app, the updater service will notice the manifest differs and swap it
> on its next run (or run `systemctl start radiantwave-updater.service`). The
> bedroom box experienced exactly this when switching from the old main to dev.

### The updater script, step by step

1. `curl -fsSL <manifestUrl> | jq -er .storePath` — fetch the latest manifest
   and extract the store path. On failure, log and exit 0 (timer will retry).
2. `readlink /var/lib/radiantwave/current` — see what is currently active.
3. If the new path equals current: ensure the GC root symlink
   `/var/lib/radiantwave/.current-root` points at it; log "already current";
   exit 0.
4. Otherwise acquire the new closure:
   `nix-store -r "$NEW_PATH" --add-root /var/lib/radiantwave/.current-root
   --option extra-substituters "$atticUrl https://cache.nixos.org"`.
   This fetches only from caches (Attic + cache.nixos.org); it never builds
   RadiantWave from source. If fetch fails, log and exit 1; old pointer stays.
5. Atomic swap:
   `ln -sfn "$NEW_PATH" /var/lib/radiantwave/current.tmp` then
   `mv -T current.tmp current`. Readers see either old or new, never a broken
   link.
6. `loginctl terminate-user kiosk` — end the kiosk session so getty restarts
   and the startup script launches the new closure.

### Timers

- `radiantwave-updater.timer`: `OnBootSec = 2min`, `OnUnitActiveSec = 2min`,
  `Persistent = true`.
- `radiantwave-updater.service`: oneshot without `RemainAfterExit` (keeping it
  active would stop the timer from re-arming).

### What the updater can update

Only the RadiantWave app closure and its dependencies. It cannot change kernel,
NixOS settings, drivers, systemd units, or the startup script. An app release
that requires an OS change needs the normal 10-minute OS update (a KioskConfig
commit) as well.

## Why two update paths?

- **App iterations are frequent and low risk**: a two-minute swap restarts the
  app in seconds without a NixOS rebuild.
- **OS changes are rarer, heavier, and require a backup**: a 10-minute
  `nixos-rebuild switch` may pull many Nix packages and restart services.
- Keeping the app pointer mutable also lets support publish a new closure
  without waiting for an image rebuild.

## Branch and channel promotion flow

### Development

1. Change RadiantWave source on its `dev` branch, push. RadiantWave CI builds
   the app, runs tests, pushes the closure to Attic `radiantwave-dev`, updates
   `https://files.radiantwavetech.com/radiantwave-dev/manifest.json`.
2. On KioskConfig `dev`, evaluate/build: the flake's `channel` block resolves
   to the dev manifest and Attic repo.
3. Push KioskConfig `dev` => GitHub Actions builds dev images on `orion-lxc`
   and uploads them to the fileserver.
4. Existing machines running the dev channel (config `upgradeFlakeRef` has
   `?ref=dev`) pick up the new KioskConfig commit within 10 minutes. Their live
   updater picks up the new app closure within 2 minutes.

### Production

1. Merge RadiantWave `dev` -> `main`; tag a release. CI builds a production
   closure with version = tag, pushes to Attic `radiantwave`, publishes
   `https://files.radiantwavetech.com/radiantwave/manifest.json`.
2. Merge KioskConfig `dev` -> `main` (keep the `channel` block values for the
   target branch: main has `radiantwave` and empty `gitRef`; dev has
   `radiantwave-dev` and `?ref=dev`; reconcile only that block).
3. Push or tag KioskConfig `main`; tag pushes run the image workflows for
   production (`-prod-` filenames). Machines on main update via autoUpgrade
   and their live updater.

### Gitea and GitHub sync

GitHub is the canonical CI and flake source. The old Gitea host still exists so
pre-migration kiosks can finish migrating: their autoUpgrade polls Gitea, whose
flake commits point `upgradeFlakeRef` at GitHub. Keeping Gitea's branches in
sync with GitHub (`git push origin <branch> && git push archive <branch>`)
means machines still pointing at Gitea pick up the latest changes and then
rewrite their updater to the GitHub URL, gradually moving themselves off Gitea.
The `archive` remote is the legacy Gitea repository; never delete it and keep
it synchronized until every old machine has migrated.

## How the app closure gets into a generation

At evaluation time, `publishedApp` calls `builtins.storePath` on the manifest's
store path. Nix therefore records the published app closure as a dependency of
the system closure. The system image and the machine's store pull it from
Attic (configured as a trusted substituter in `configuration.nix`). The
machine never compiles RadiantWave on its own.

## Manual update commands (for operators)

On a kiosk:

```bash
# force an immediate OS update from its configured flake
systemctl start nixos-upgrade.service

# see last upgrade result
journalctl -u nixos-upgrade.service -n 80 --no-pager

# force an app manifest check right now
systemctl start radiantwave-updater.service
journalctl -u radiantwave-updater.service -n 20 --no-pager

# inspect the current app pointer
readlink -f /var/lib/radiantwave/current
ls -l /var/lib/radiantwave/.current-root
```

On the local workstation (from the KioskConfig checkout):

```bash
# evaluate a config (requires --impure because of manifest fetch)
NIXPKGS_ALLOW_UNFREE=1 nix eval --impure --raw \
  .#nixosConfigurations.radiantwavehome.config.system.build.toplevel.drvPath

# build the system closure
NIXPKGS_ALLOW_UNFREE=1 nix build --impure .#packages.x86_64-linux.radiantwavehome

# deploy to a running machine over SSH (evaluates on target, needs key access)
nixos-rebuild switch --impure --target-host root@<ip> \
  --flake .#radiantwavehome
```

Next: [Networking, Tailscale, Headscale, and Support Lookup](07-networking-tailscale-headscale.md).
