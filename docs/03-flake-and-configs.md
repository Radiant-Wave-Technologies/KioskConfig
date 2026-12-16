# 3. The Flake and Machine Configurations

This page goes through `flake.nix` and explains every concept it uses. Read it
with `flake.nix` open beside you.

## What is a Nix flake?

A Nix flake is a repository with a standard structure and a lockfile. Its
`flake.nix` declares:

- **inputs**: other flakes it depends on (here: nixpkgs, disko,
  nixos-facter-modules, nixos-raspberrypi).
- **outputs**: things people or CI can ask for, such as packages, NixOS
  systems, and installer images.

`flake.lock` pins the exact revisions so builds are reproducible. Nix evaluates
the flake to pure data and builds derivations from it.

## Inputs

```nix
inputs = {
  nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  disko.url = "github:nix-community/disko";
  disko.inputs.nixpkgs.follows = "nixpkgs";
  nixos-facter-modules.url = "github:numtide/nixos-facter-modules";
  nixos-raspberrypi.url = "github:nvmd/nixos-raspberrypi/main";
};
```

- **nixpkgs** — the package set and NixOS modules. `nixpkgs-unstable` is used
  because RadianWave hardware/software is current and the fleet is pinned as a
  whole by `flake.lock`; updates happen deliberately by refreshing the lock.
- **disko** — declarative disk partitioning, used by the installer images and
  for filesystem definitions.
- **nixos-facter-modules** — consumes a hardware report (`facter.json`) to
  configure kernel modules, firmware, etc. for x86 machines.
- **nixos-raspberrypi** — Raspberry Pi 5 support modules and packages.

`disko.inputs.nixpkgs.follows = "nixpkgs"` keeps disko on the same nixpkgs as
the rest of the system.

## The channel block (the only difference between main and dev)

Near the top of the `let` block:

```nix
channel = {
  atticRepo = "radiantwave-dev";   # dev
  gitRef = "?ref=dev";             # dev
};
```

On `main` those two values are `"radiantwave"` and `""`. Everything else in the
repository is identical between branches.

Derived values:

- `channelName` — used by CI to label images and by humans to verify which
  channel a checkout resolves to.
- `channelAtticUrl` — `https://attic.radiantwavetech.com/<repo>` for fetching
  app closures.
- `channelManifestDir` — `https://files.radiantwavetech.com/<repo>` where the
  manifests live.

The channel determines three things at once: which app closure is baked into
the system, which Attic cache the live app updater fetches from, and which git
ref each config's `upgradeFlakeRef` points to for `autoUpgrade`.

## Published app manifests (how the app enters the system)

The RadiantWave application is not built here. Its CI publishes JSON manifests:

```json
{"version":"bb4f85d","storePath":"/nix/store/…-radiantwave-bb4f85d"}
```

and for RPi `aarch64-manifest.json`. KioskConfig functions:

```nix
manifestFor = manifestFile:
  builtins.fromJSON (builtins.readFile (builtins.fetchurl {
    url = "${channelManifestDir}/${manifestFile}";
  }));
publishedPath = manifestFile: (manifestFor manifestFile).storePath;
publishedApp = manifestFile: builtins.storePath (publishedPath manifestFile);
```

- `builtins.fetchurl` is an **impure** fetch. That is why every evaluation that
  reaches a machine config needs `--impure` (CI, `nixos-rebuild`, installer
  builds, `build-rpi.sh`).
- `builtins.storePath` makes the system closure depend on the exact published
  store path, which Nix substitutes from Attic. It never compiles RadiantWave
  from source here.
- `nix.settings.tarball-ttl = 0` forces a fresh manifest read on every
  evaluation, so an update never uses an hour-old cached manifest.

## `mkRadiantwavePlymouth`

A small derivation that runs `rsvg-convert` on
`assets/RWT-Circular-Color-ForOnDark.svg` to produce `splash.png`, rewrites the
`.plymouth` theme file's `/usr/` paths to the output store path, and installs
the theme scripts. The result is passed to NixOS as a theme package.

## `mkHomeSystem` — the x86 configuration builder

```nix
mkHomeSystem = { system, upgradeFlakeRef, hostName, diskModule, extraModules ? [] }:
  nixpkgs.lib.nixosSystem { ... };
```

It builds a NixOS system with:

- `nixpkgs.config.allowUnfree = true` (RadiantWave is proprietary),
- `networking.hostName` and `system.configurationRevision`,
- `./configuration.nix`,
- `./kiosk-display.nix`,
- `./radiantwave-updater.nix`,
- `disko` and the chosen `diskModule`,
- `nixos-facter-modules` with `facter.json`,
- any `extraModules` (for example the android rotation module and the
  `radiantwaveUpdaterModule` arguments).

Special arguments passed down: `upgradeFlakeRef`, `radiantwaveApp` (published
x86 closure), `radiantwavePlymouth`.

## `mkRpiHomeSystem` — the Raspberry Pi builder

Uses `nixos-raspberrypi.lib.nixosSystem` with the Raspberry Pi 5 modules:

- `sd-image`
- `raspberry-pi-5.base`
- `raspberry-pi-5.page-size-16k`
- `raspberry-pi-5.display-vc4`

It imports the same `configuration.nix`, `kiosk-display.nix`,
`radiantwave-updater.nix`, forces systemd-boot off and Raspberry Pi kernel
bootloader on, and adds the `nixos-raspberrypi.cachix.org` substituter. It uses
the `aarch64-manifest.json` app closure.

## The four machine configurations

| Attribute | Hardware | Disk | Display | App manifest |
|---|---|---|---|---|
| `radiantwavehome` | Intel NUC 14 (x86_64) | `/dev/nvme0n1` | KMSDRM | `manifest.json` |
| `radiantwavehome-commercial` | Commercial SATA hardware | `/dev/sda` | KMSDRM | `manifest.json` |
| `radiantwavehome-android` | Intel NUC 14 rotated display | `/dev/nvme0n1` | Wayland fallback + rotation | `manifest.json` |
| `radiantwavehome-rpi` | Raspberry Pi 5 | SD image | KMSDRM | `aarch64-manifest.json` |

Each sets:

```nix
upgradeFlakeRef = "git+https://github.com/Radiant-Wave-Technologies/KioskConfig.git${channel.gitRef}#<config-name>";
```

This exact string becomes the `flake` of `system.autoUpgrade` inside the built
system. On `dev` it includes `?ref=dev`; on `main` it has no ref (default
branch). This is how a machine knows which branch to follow in ten minutes.

Each also adds `radiantwaveUpdaterModule { repo = channel.atticRepo; baseline =
publishedPath "manifest.json"; }`, which configures the live app updater with
the channel cache and the baked baseline store path.

## Packages

```nix
packages.x86_64-linux.radiantwavehome = self.nixosConfigurations.radiantwavehome.config.system.build.toplevel;
...
```

These expose the system closures as flake packages (useful for
`nix build .#radiantwavehome` and tooling).

The legacy package names (`radiantwavekiosk*`) are aliases for compatibility.

## Legacy NixOS aliases (never delete)

```nix
radiantwavekiosk = radiantwavehome;
radiantwavekiosk-commercial = radiantwavehome-commercial;
radiantwavekiosk-android = radiantwavehome-android;
radiantwavekiosk-rpi = radiantwavehome-rpi;
kiosk-iso = home-iso;
```

Pre-rename kiosks have the old attribute name baked into
`nixos-upgrade.service`. On their next update they resolve the alias, switch to
the new attribute, and their unit is rewritten to the new name. An offline
machine could come back months later still asking for the old name; deleting
these would strand it forever. They cost nothing.

## ISO image configurations

`mkIso` builds an installation ISO for one target config:

```nix
mkIso = { targetConfig, diskModule }:
  nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
      disko.nixosModules.disko
      (import ./zero-touch-installer.nix { inherit targetConfig; })
      diskModule
      { ... environment.etc."disko-config.nix".source = diskModule;
        isoImage.storeContents = [ self.packages.x86_64-linux.${targetConfig} ];
      }
    ];
  };
```

Important details:

- The ISO uses the minimal installation CD module plus our zero-touch
  installer.
- `isoImage.storeContents` pulls the entire target system closure into the ISO
  so installation works offline from the stick.
- `environment.etc."disko-config.nix".source = diskModule` preserves the disk
  description for reference inside the image.
- The ISO variant names are `home-iso`, `commercial-iso`, `android-iso`.
- The same variant names build dev or prod images depending on which branch is
  checked out — there are no `-dev` attribute names.

## Evaluating vs building

- Evaluating: `nix eval .#nixosConfigurations.radiantwavehome.config.system.build.toplevel.drvPath`
  (on a machine with the published app store path available or substitutable).
- Building a closure: `nix build .#packages.x86_64-linux.radiantwavehome`.
- Building an image: `nix build .#nixosConfigurations.home-iso.config.system.build.isoImage`.
- Always add `--impure` and usually `NIXPKGS_ALLOW_UNFREE=1` when evaluating
  anything that reaches a machine configuration, because of the manifest fetch
  and the proprietary app.

## Why `--impure` is required

Pure evaluation forbids network access. Reading the manifest with
`builtins.fetchurl` needs the network, so the lockfile cannot hash the current
manifest; `--impure` lets evaluation read it at build time. This is intentional:
the app release process is decoupled from KioskConfig commits.

Next: [Boot, Display, and the Kiosk Session](04-boot-and-display.md).
