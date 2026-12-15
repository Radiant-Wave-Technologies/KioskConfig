# VM A/B results — Cage/Wayland vs DRM/KMS

Run on the local `radiantwavehome-vm` guest (QEMU `virt`, aarch64, HVF,
8 vCPU, 8 GiB, virtio-gpu with Mesa software/llvmpipe, 1280x800, virtio
keyboard, no audio device). Same system closure, only
`RADIANTWAVE_DISPLAY_BACKEND` changed at build time. Workload: first-run
RadiantWave tutorial screen (continuous full-screen rendering), 30 s sample
after app startup, metric rows from `radiantwave-metrics.csv`, CPU/RSS from
`tools/vm-benchmark.sh`.

| Metric | Cage/Wayland (2 runs) | DRM/KMS legacy flip (2 runs) |
|---|---|---|
| SDL video driver / renderer | wayland / opengl | kmsdrm / opengl |
| Cage / seatd processes | 1 / 1 | 0 / 0 |
| RadiantWave CPU | 465%, 469% | 716%, 719% |
| System CPU busy | 60%, 61% | 89%, 90% |
| RSS average | 194 MB | 161 MB |
| FPS | 798–817 (uncapped) | 359–361 (uncapped in VM) |
| Avg frame interval | 1.23–1.26 ms | 2.77–2.79 ms |
| P95 frame interval | 1.40–1.43 ms | 2.97–3.02 ms |
| Max frame interval | 6.0–7.9 ms | 6.3–7.1 ms |
| Avg present time | 0.035–0.050 ms | 0.092–0.094 ms |
| Slow frames (>33 ms) | 0 | 0 |

## Findings

- **KMSDRM needs an SDL3 fix on virtio-gpu.** SDL 3.4.8 registers the window's
  ARGB8888 GBM buffers as ARGB8888 framebuffers; the virtio-gpu primary plane
  accepts only XRGB8888, so `drmModeSetCrtc` returns `EINVAL`
  ("Could not set videomode on CRTC") and the fbcon stays on screen. Applying
  upstream SDL PR #16928 (`sdl3-kmsdrm-xrgb8888.patch`) makes scanout work
  (`plane-0` switches to an app-owned `XR24` framebuffer, screen capture
  matches the Wayland run).
- **Atomic KMSDRM still fails on this virtio-gpu setup** with
  "Failed to issue atomic commit on pageflip", so the VM uses the legacy
  page-flip path (`SDL_KMSDRM_ATOMIC=0`). That is a VM/virtio-gpu-specific
  workaround; re-test atomic on real hardware before deciding.
- Both paths are uncapped in this VM (no real display vblank throttling), so
  FPS is not a hardware refresh measurement. Under KMS the app does less
  per-frame bookkeeping and drops ~33 MB RSS, but in this software-rendered
  virtio-gpu the direct EGL/GBM path costs more CPU per frame than the
  Cage/Wayland path (without virgl, both are llvmpipe; the compositor path
  appears to avoid some per-frame GBM copy/format work). These are emulated
  numbers and are not a substitute for real i915/vc4 hardware testing.
- Earlier KMS numbers recorded while the CRTC modeset was failing are
  discarded; those were the 75 FPS "SDL_Delay(10) in SwapWindow" fallback, not
  real presentation.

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
