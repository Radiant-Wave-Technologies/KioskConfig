# VM test runbook (drm-kms branch)

Local macOS hosts are `aarch64-darwin` and cannot build Linux closures
directly, so the VM is a NixOS `aarch64-linux` guest run under QEMU/UTM. The
guest is the builder and the test target.

The `radiantwavehome-vm` configuration imports the same `configuration.nix` as
the homes (kiosk user, getty autologin, PipeWire, NetworkManager, Plymouth,
audio-init) with fleet-only pieces removed (`vm.nix`) and a display backend
switch (`kiosk-display.nix`).

## Display backend

`radiantwavehome-vm` builds in one of two modes, selected at eval time:

```sh
RADIANTWAVE_DISPLAY_BACKEND=wayland nixos-rebuild switch --impure --flake .#radiantwavehome-vm
RADIANTWAVE_DISPLAY_BACKEND=kmsdrm  nixos-rebuild switch --impure --flake .#radiantwavehome-vm
```

Default is `wayland` (Cage + `dbus-run-session` + `SDL_VIDEODRIVER=wayland` +
`WLR_RENDERER=pixman` + seatd). `kmsdrm` drops Cage, seatd and the Wayland
environment, sets `SDL_VIDEODRIVER=kmsdrm`, keeps the kiosk user in
`video`/`input`, quits Plymouth, and execs the app directly on tty1.

The RadiantWave package comes from the `radiantwave` flake input on its
`drm-kms` branch, not from the published Attic manifest.

## Flake commands (run inside a Linux/aarch64 guest or builder)

```sh
nix build --impure .#nixosConfigurations.radiantwavehome-vm.config.system.build.toplevel
```

`--impure` is needed because the backend default reads
`RADIANTWAVE_DISPLAY_BACKEND` from the environment.

## Guest layout used for local testing

- QEMU `virt` machine, `aarch64`, HVF (or TCG), UEFI EDK2, virtio-scsi disk,
  virtio-net (user networking, SSH forwarded on host port 2222), virtio-gpu,
  virtio-keyboard.
- NixOS minimal aarch64 ISO installed to a qcow2 disk using
  `nixos-install --flake .#radiantwavehome-vm`.
- SSH as `root` with the admin key (`myKey` in `configuration.nix`).

## Metrics

RadiantWave only writes frame metrics when `RADIANTWAVE_METRICS_FILE` is set.
The VM login script sets it to `/home/kiosk/radiantwave-metrics.csv` for both
backends. Columns:

```
wall_s,frames,fps,avg_frame_ms,p95_frame_ms,max_frame_ms,avg_render_ms,avg_present_ms,max_present_ms,slow_frames
```

`tools/vm-benchmark.sh` samples process/system CPU, RSS, the active video driver
and the metrics CSV over a fixed run for A/B comparison.
