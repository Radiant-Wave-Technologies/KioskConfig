{ config, lib, pkgs, ... }:

let
  cfg = config.radiantwave.displayBackend;
  envBackend = builtins.getEnv "RADIANTWAVE_DISPLAY_BACKEND";
  defaultBackend = if envBackend == "kmsdrm" then "kmsdrm" else "wayland";

  launchBin =
    if config.services.radiantwaveUpdater.enable or false
    then "/var/lib/radiantwave/current/bin/radiantwave"
    else "/run/current-system/sw/bin/radiantwave";
in
{
  options.radiantwave.displayBackend = lib.mkOption {
    type = lib.types.enum [ "wayland" "kmsdrm" ];
    default = defaultBackend;
    description = "Display stack RadiantWave launches under (VM branch only).";
  };

  config = {
    services.seatd.enable = lib.mkForce (cfg == "wayland");

    users.users.kiosk.extraGroups = lib.mkForce (
      [ "audio" "video" "input" "networkmanager" "wheel" ]
      ++ lib.optional (cfg == "wayland") "seat"
    );

    environment.loginShellInit = lib.mkForce (
      if cfg == "kmsdrm" then ''
        if [ "$(tty)" = "/dev/tty1" ]; then
          export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt

          # Smart Network Wait
          for i in {1..10}; do
            if ${pkgs.iputils}/bin/ping -c 1 8.8.8.8 &> /dev/null; then
              break
            fi
            sleep 1
          done

          # Direct DRM/KMS: no compositor, no session bus, no seatd.
          export SDL_VIDEODRIVER=kmsdrm
          # SDL 3.4.8's atomic KMSDRM path fails with EINVAL on the QEMU
          # virtio-gpu test device (atomic commit on pageflip). The legacy
          # CRTC/page-flip path works once the ARGB8888->XRGB8888 framebuffer
          # patch is applied (see vm.nix).
          export SDL_KMSDRM_ATOMIC=0
          export RADIANTWAVE_METRICS_FILE=/home/kiosk/radiantwave-metrics.csv

          # Pin system audio to 100% and unmute before launching RadiantWave
          ${pkgs.systemd}/bin/systemctl --user start radiantwave-audio-init.service || true

          # Release the splash screen before RadiantWave takes the DRM device
          sudo -n plymouth quit --wait || true

          exec ${launchBin} -d -s > /tmp/home.log 2>&1
        fi
      '' else ''
        if [ "$(tty)" = "/dev/tty1" ]; then
          export GODEBUG=netdns=cgo
          export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt

          # Smart Network Wait
          for i in {1..10}; do
            if ${pkgs.iputils}/bin/ping -c 1 8.8.8.8 &> /dev/null; then
              break
            fi
            sleep 1
          done

          # Graphics fixes
          export SDL_VIDEODRIVER=wayland
          export QT_QPA_PLATFORM=wayland
          export XDG_SESSION_TYPE=wayland
          export WLR_RENDERER=pixman
          export WLR_NO_HARDWARE_CURSORS=1
          export RADIANTWAVE_METRICS_FILE=/home/kiosk/radiantwave-metrics.csv

          # Pin system audio to 100% and unmute before launching RadiantWave
          ${pkgs.systemd}/bin/systemctl --user start radiantwave-audio-init.service || true

          # Release the splash screen right before the compositor takes over the display
          sudo -n plymouth quit --wait || true

          exec dbus-run-session cage -- ${launchBin} -d -s > /tmp/home.log 2>&1
        fi
      ''
    );
  };
}
