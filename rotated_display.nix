{ lib, ... }:
{
  # Portrait display rotation still relies on the Wayland/Cage fallback until
  # a direct DRM plane rotation path is implemented and tested on this model.
  radiantwave.displayBackend = lib.mkForce "wayland";
  radiantwave.rotateOutput = true;
}
