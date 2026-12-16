# 5. Audio, Users, and Local Services

This page describes the local services that support the kiosk: audio, the
kiosk user and permissions, the backup unit, time, networking basics, and the
local data layout.

## Users

Two accounts matter on a kiosk:

### `root`

- SSH login is enabled with key-only authentication
  (`PermitRootLogin = "prohibit-password"`).
- The authorized key is `myKey` in `configuration.nix`. This is the inbound
  administrator key used for support. It is a public key; the private half is
  never in this repository.
- Root can inspect everything, decrypt nothing (there is no stored secret),
  run `nixos-rebuild`, and service commands.

### `kiosk`

- UID 1000, normal user, auto-logged in on `tty1`.
- Supplementary groups: `audio`, `video`, `input`, `networkmanager`, `wheel`,
  plus `seat` only when the Wayland backend is active. `kiosk-display.nix`
  forces this list so the group set always matches the selected backend.
- SSH key `myKey` is also authorized for `kiosk` (useful for diagnostics that
  need the user's environment), but `sudo` from `kiosk` is deliberately
  limited.
- Owns all application data under `/home/kiosk/.local/radiantwave/`.

The kiosk user is in `wheel`, but there is no password set for it and standard
wheel sudo still asks for a password. The only NOPASSWD sudo rule is for the
Plymouth binary.

## Sudo and polkit rules

`configuration.nix` creates two narrow privileges:

1. **Sudo for Plymouth** — user `kiosk` may run
   `/run/current-system/sw/bin/plymouth` with `NOPASSWD`, and nothing else.
   This is used by the startup script's `sudo -n plymouth quit --wait`.
2. **Polkit for the getty session** — a rule in
   `/etc/polkit-1/rules.d/10-home-getty.rules` allows `kiosk` to manage
   exactly one systemd unit (`getty@tty1.service` or `getty@tty1`) and exactly
   one verb (`restart`). This lets in-app updates restart the kiosk session
   without granting general service control. Everything else keeps the stock
   deny policy.

## Time zone

`time.timeZone = "America/Chicago"`. The app also stores a per-kiosk timezone
preference in its own database/config, which the scheduler uses; the NixOS
timezone is the system default. `tap`/RTC behavior follows NixOS defaults.

## Networking basics (system side)

- `networking.networkmanager.enable = true`; the app talks to NetworkManager
  over the system D-Bus (`sd_bus_open_system()`) to list Wi-Fi networks and
  connect. No desktop network applet exists.
- `services.resolved.enable = false`, and NetworkManager wait-online and
  networkd wait-online are disabled so boot is not delayed by network
  availability. The startup script does its own short ping wait before
  launching the app.
- The only firewall special case is
  `networking.firewall.trustedInterfaces = [ "tailscale0" ]`, so support SSH
  and other services work over the tailnet without opening extra public ports.
- SSH is enabled for inbound administration; there are no outbound SSH keys
  stored on kiosks.

## PipeWire audio

PipeWire provides the audio graph, with ALSA and Pulse compatibility layers:

```nix
services.pipewire = { enable = true; alsa.enable = true; pulse.enable = true; };
```

### WirePlumber default sink volume

WirePlumber 0.5+ defaults newly-created sinks to about 40% volume. That is
undesirable on a kiosk where the app owns the volume control. KioskConfig
forces every new sink to start at 100%:

```nix
services.pipewire.wireplumber.extraConfig."99-home-audio" = {
  "wireplumber.settings"."device.routes.default-sink-volume" = 1.0;
};
```

### `radiantwave-audio-init` user service

A systemd **user** service (declared system-wide by the NixOS config) runs in
the `kiosk` user manager before the app starts:

```sh
# wait up to 30 seconds for at least one audio sink
for i in {1..30}; do
  sinks=$(wpctl list audio sinks | cut -f1)
  [ -n "$sinks" ] && break
  sleep 1
done

# set every sink to 100% and unmute
for sink_id in $sinks; do
  wpctl set-volume "$sink_id" 1.0
  wpctl set-mute "$sink_id" 0
done

# fallbacks for the default sink
wpctl set-volume @DEFAULT_AUDIO_SINK@ 1.0
wpctl set-mute @DEFAULT_AUDIO_SINK@ 0

# persist this for future brand-new sinks
wpctl settings device.routes.default-sink-volume 1.0 --save
```

The startup script calls
`systemctl --user start radiantwave-audio-init.service || true` and does not
wait for it to finish (oneshot), so a missing audio device never blocks
launch; the app has its own audio device handling. The retry loop exists
because at boot PipeWire/WirePlumber may take a moment to publish sinks.

All failures are tolerated (`|| true`): audio problems should degrade sound,
not prevent the kiosk from starting.

## Time, logs, and filesystem tmpfiles

`systemd.tmpfiles.rules` ensures the app data directory exists with the right
owner:

```text
d /home/kiosk/.local/radiantwave 0770 kiosk kiosk -
```

The app itself creates its config, SQLite database, WAL files, logs, audio
cache, and schedule cache there. The system does not overwrite them.

`services.logrotate.enable` is left stock (rotation of system logs is not a
kiosk concern; the app log is small and handled by the app).

## Backup service

Before every `nixos-upgrade.service` run, a oneshot service copies the kiosk
data directory:

```nix
systemd.services.radiantwave-backup = {
  description = "Backup RadiantWave user data before upgrade";
  before = [ "nixos-upgrade.service" ];
  wantedBy = [ "nixos-upgrade.service" ];
  serviceConfig = { Type = "oneshot"; User = "kiosk"; };
  script = ''
    mkdir -p /home/kiosk/.local/radiantwave-backup
    rsync -a --exclude='audio/' \
      /home/kiosk/.local/radiantwave/ \
      /home/kiosk/.local/radiantwave-backup/
    echo "Backup completed at $(date)" > .../.backup-timestamp
  '';
};
```

The audio folder is excluded because it is large and re-downloadable. This
backup runs before any automatic system switch, giving a recent copy of the
database, config, license mirror, and schedule cache if an upgrade goes wrong.
It is a simple copy, not a versioned history; restore by copying files back
while the app is stopped.

## What the app owns vs what the OS owns

| Concern | Owned by OS (KioskConfig) | Owned by app (RadiantWave) |
|---|---|---|
| Boot splash | Yes | no |
| Display device/mode | Yes (env + wrapper) | window/renderer creation |
| Audio devices/sinks | Yes (PipeWire, wireplumber) | selecting playback device / track |
| Master volume | System sinks pinned 100% | app mixer gain (0–100%) |
| Wi-Fi credentials | NetworkManager storage | app UI asks user and connects via NM |
| License/email | Tailscale auth reads them | app stores and validates them |
| App data backup | copies directory before upgrades | creates/maintains files |
| Timezone | system default | user preference stored by app |

Next: [Updates, Channels, and the Live App Updater](06-updates-and-channels.md).
