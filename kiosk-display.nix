{ config, lib, pkgs, ... }:

let
  cfg = config.radiantwave;
  launchBin =
    if config.services.radiantwaveUpdater.enable or false
    then "/var/lib/radiantwave/current/bin/radiantwave"
    else "/run/current-system/sw/bin/radiantwave";

  waitNetwork = ''
    for i in {1..10}; do
      if ${pkgs.iputils}/bin/ping -c 1 8.8.8.8 &> /dev/null; then
        break
      fi
      sleep 1
    done
  '';

  rotateWayland = ''
    # Wait for the Wayland display, then rotate the first output.
    for i in {1..10}; do
      if ${pkgs.wlr-randr}/bin/wlr-randr &>/dev/null; then
        break
      fi
      sleep 1
    done
    OUTPUT=$(${pkgs.wlr-randr}/bin/wlr-randr | grep -m1 '^\S' | awk '{print $1}')
    echo "Rotating output: $OUTPUT" >> /tmp/home.log
    ${pkgs.wlr-randr}/bin/wlr-randr --output "$OUTPUT" --transform 90 >> /tmp/home.log 2>&1 || echo "wlr-randr failed" >> /tmp/home.log
  '';
in
{
  options.radiantwave = {
    displayBackend = lib.mkOption {
      type = lib.types.enum [ "wayland" "kmsdrm" ];
      default = "kmsdrm";
      description = "Display stack RadiantWave launches under.";
    };
    rotateOutput = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Rotate the first output 90 degrees (Wayland fallback only).";
    };
  };

  config = {
    services.seatd.enable = lib.mkForce (cfg.displayBackend == "wayland");

    environment.systemPackages = lib.optional cfg.rotateOutput pkgs.wlr-randr;

    users.users.kiosk.extraGroups = lib.mkForce (
      [ "audio" "video" "input" "networkmanager" "wheel" ]
      ++ lib.optional (cfg.displayBackend == "wayland") "seat"
    );

    environment.loginShellInit = lib.mkForce (
      if cfg.displayBackend == "kmsdrm" then ''
        if [ "$(tty)" = "/dev/tty1" ]; then
          export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt

          ${waitNetwork}

          # Direct DRM/KMS: no compositor, no session bus, no seatd.
          export SDL_VIDEODRIVER=kmsdrm
          # SDL 3.4.8's atomic KMSDRM path fails its first pageflip commit on
          # the tested amdgpu hardware; the legacy CRTC/page-flip path is clean.
          export SDL_KMSDRM_ATOMIC=0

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

          ${waitNetwork}

          # Wayland fallback (Cage).
          export SDL_VIDEODRIVER=wayland
          export QT_QPA_PLATFORM=wayland
          export XDG_SESSION_TYPE=wayland
          export WLR_RENDERER=pixman
          export WLR_NO_HARDWARE_CURSORS=1

          # Pin system audio to 100% and unmute before launching RadiantWave
          ${pkgs.systemd}/bin/systemctl --user start radiantwave-audio-init.service || true

          # Release the splash screen right before the compositor takes over the display
          sudo -n plymouth quit --wait || true

          ${lib.optionalString cfg.rotateOutput rotateWayland}
          exec dbus-run-session cage -- ${lib.optionalString cfg.rotateOutput ''
            ${pkgs.bash}/bin/bash -c '${rotateWayland}; exec ${launchBin} -d -s'
          ''}${lib.optionalString (!cfg.rotateOutput) "${launchBin} -d -s"} > /tmp/home.log 2>&1
        fi
      ''
    );
  };
}
