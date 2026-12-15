# VM A/B results — Cage/Wayland vs DRM/KMS

Run on the local `radiantwavehome-vm` guest (QEMU `virt`, aarch64, HVF,
8 vCPU, 8 GiB, virtio-gpu with Mesa software/llvmpipe, 1280x800, virtio
keyboard, no audio device). Same system closure, only
`RADIANTWAVE_DISPLAY_BACKEND` changed at build time. Workload: first-run
RadiantWave tutorial screen (continuous full-screen rendering), 30 s sample
after app startup, metric rows from `radiantwave-metrics.csv`, CPU/RSS from
`tools/vm-benchmark.sh`.

| Metric | Cage/Wayland (2 runs) | DRM/KMS (3 runs) |
|---|---|---|
| SDL video driver / renderer | wayland / opengl | kmsdrm / opengl |
| Cage / seatd processes | 1 / 1 | 0 / 0 |
| RadiantWave CPU | 465%, 469% | 211%, 222%, 213% |
| System CPU busy | 60%, 61% | 26%, 27%, 27% |
| RSS average | 194 MB | 161 MB |
| FPS | 798–817 (uncapped) | 75.0 (vsync-capped) |
| Avg frame interval | 1.23–1.26 ms | 13.33 ms |
| P95 frame interval | 1.40–1.43 ms | 13.33–13.34 ms |
| Max frame interval | 6–7.9 ms | 13.4–30.0 ms |
| Avg present time | 0.035–0.050 ms | 0.43 ms |

## Observations

- DRM/KMS removes the compositor and runs at the display's 75 Hz cadence with
  VSync; CPU roughly halves and RSS drops ~33 MB.
- The current Cage + `WLR_RENDERER=pixman` path is not VSync-limited: the app
  spins at ~800 FPS and burns ~4.6 cores in the VM. That is a real finding to
  keep in mind for field hardware as well.
- `avg_present_ms` is larger under KMS (0.43 ms vs 0.04 ms) because
  `SDL_RenderPresent` waits for page flip/vsync; frame pacing is much tighter
  as a result.
- Emulated/virtualized numbers are relative only; no GPU acceleration was
  available inside this QEMU guest.

## Reproduce

Inside the guest:

```sh
cd /root/KioskConfig
RADIANTWAVE_DISPLAY_BACKEND=kmsdrm nixos-rebuild switch --impure --flake .#radiantwavehome-vm
systemctl restart getty@tty1
# wait for audio-init + app startup, then:
HOME=/home/kiosk /root/KioskConfig/tools/vm-benchmark.sh 30 /home/kiosk/bench-kmsdrm.txt
```

Swap the env value to `wayland` for the baseline.
