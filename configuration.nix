{ config, pkgs, radiantwaveApp, upgradeFlakeRef, radiantwavePlymouth, ... }:

let
  # The published app is a store path with context (builtins.storePath in
  # flake.nix), so Nix substitutes it from the channel's Attic cache and the
  # system closure depends on it.
  radiantApp = radiantwaveApp;
  # When the live-updater module is enabled, RadiantWave launches through the
  # mutable /var/lib/radiantwave/current
  # pointer so it can be swapped without a full nixos-rebuild. Otherwise it
  # launches straight from the immutable system closure as before.
  launchBin =
    if config.services.radiantwaveUpdater.enable or false
    then "/var/lib/radiantwave/current/bin/radiantwave"
    else "/run/current-system/sw/bin/radiantwave";
  myKey = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIL4qWNZnYU5JaqR9c2qh6oFZktzVNBOx42PfDaGofCL6 cnclack@pm.me macbook" ];

in
{
  ############################################################
  # System configuration
  ############################################################

  # Included packages
  environment.systemPackages = [
    pkgs.cage pkgs.rsync pkgs.dbus pkgs.mesa pkgs.git pkgs.tailscale pkgs.sqlite pkgs.wireplumber
    radiantApp
  ];

  # This populates the EFI partition and tells the NUC how to start NixOS.
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;
  # Boot straight into the splash screen without waiting on the bootloader menu.
  boot.loader.timeout = 0;

  # Hardware-specific: NUC 14 needs these for the NVMe and Graphics
  boot.initrd.availableKernelModules = [ "nvme" "xhci_pci" "ahci" "usbhid" "usb_storage" "sd_mod" "i915" "drm" "drm_kms_helper" ];

  # --- RadiantWave splash: Plymouth from boot until the app's first frame ---
  boot.plymouth.enable = true;
  boot.plymouth.theme = "radiantwave";
  boot.plymouth.themePackages = [ (radiantwavePlymouth pkgs) ];

  # Silence the kernel/initrd output behind the splash. The module adds
  # "splash" itself; we keep "quiet" plus show_status=false and loglevel 0.
  boot.consoleLogLevel = 0;
  boot.initrd.verbose = false;
  boot.kernelParams = [ "quiet" "splash" "systemd.show_status=false" ];

  # Hold the splash until the app is ready to take over the display, instead of
  # quitting at multi-user.target (which would flash a black/console screen
  # during the login shell's network wait). The kiosk login shell runs
  # `sudo -n plymouth quit --wait` immediately before exec'ing cage.
  systemd.services.plymouth-quit.wantedBy = pkgs.lib.mkForce [ ];
  systemd.services.plymouth-quit-wait.wantedBy = pkgs.lib.mkForce [ ];

  # Allow the kiosk user to quit Plymouth (NOPASSWD, command-scoped).
  security.sudo.extraRules = [
    {
      users = [ "kiosk" ];
      commands = [
        {
          command = "/run/current-system/sw/bin/plymouth";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];

  # Let the home app apply pending updates by restarting its own TTY
  # session (re-autologin -> fresh cage + RadiantWave). Scoped to exactly
  # one unit and verb; everything else keeps stock (denied) policy.
  security.polkit.enable = true;
  environment.etc."polkit-1/rules.d/10-home-getty.rules".text = ''
    polkit.addRule(function(action, subject) {
      if (subject.user !== "kiosk") return null;
      if (action.id !== "org.freedesktop.systemd1.manage-units") return null;
      var unit = action.lookup("unit");
      var verb = action.lookup("verb");
      if ((unit === "getty@tty1.service" || unit === "getty@tty1") && verb === "restart") {
        return polkit.Result.YES;
      }
    });
  '';

  hardware.graphics.enable = true;

  time.timeZone = "America/Chicago";

  networking.networkmanager.enable = true;

  ############################################################
  # Tailscale (self-hosted Headscale control plane)
  ############################################################
  # The node joins the RadiantWave Headscale server at
  # hs.radiantwavetech.com using the active license key (from
  # ~/.local/radiantwave/license.txt) as its Tailscale node name, falling back
  # to the hardware serial before provisioning. This lets support map an email
  # or license key to the node and its tailnet IP.
  #
  # No Headscale credential is stored on the kiosk. When a node needs to enroll,
  # it asks the portal for a single-use short-lived key using its local license
  # key and email; the portal mints it via the Headscale API.
  services.tailscale = {
    enable = true;
    useRoutingFeatures = "client";
  };

  # Reach the home's services (SSH, etc.) over the tailnet without extra
  # per-port rules. Membership is gated by the preauth key.
  networking.firewall.trustedInterfaces = [ "tailscale0" ];

  systemd.services.radiantwave-tailscale-auth = {
    description = "Join/rename the RadiantWave tailnet node by license key";
    after = [ "tailscaled.service" "network-online.target" ];
    wants = [ "tailscaled.service" "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      # Deliberately no RemainAfterExit: the unit has to fall back to inactive
      # so the timer below can trigger it again. The script is idempotent, so
      # re-running it on an already-joined home is a cheap no-op.
    };
    path = [ pkgs.tailscale pkgs.sqlite pkgs.curl pkgs.jq pkgs.coreutils pkgs.gnused pkgs.gnugrep ];
    script = ''
      set -eu

      base_dir="/home/kiosk/.local/radiantwave"
      db="$base_dir/radiantwave.db"
      license_file="$base_dir/license.txt"
      license_raw=""
      email=""

      if [ -r "$license_file" ]; then
        license_raw="$(tr -d '[:space:]' < "$license_file")"
      fi
      if [ -r "$db" ]; then
        if [ -z "$license_raw" ]; then
          license_raw="$(${pkgs.sqlite}/bin/sqlite3 "$db" \
            "select value from system_kv where key='license_key' limit 1;" 2>/dev/null || true)"
        fi
        email="$(${pkgs.sqlite}/bin/sqlite3 "$db" \
          "select value from system_kv where key='email_address' limit 1;" 2>/dev/null || true)"
      fi
      email="$(printf '%s' "$email" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"

      desired="$(printf '%s' "$license_raw" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9')"
      if [ -z "$desired" ]; then
        # Fallback before the kiosk has a license key: hardware serial.
        serial=""
        for f in \
          /sys/class/dmi/id/product_serial \
          /sys/class/dmi/id/board_serial \
          /sys/firmware/devicetree/base/serial-number \
          /proc/device-tree/serial-number
        do
          if [ -r "$f" ]; then
            serial="$(tr -d '\000' < "$f" | tr -d '\n\r')"
            [ -n "$serial" ] && break
          fi
        done
        serial="$(printf '%s' "$serial" \
          | tr '[:upper:]' '[:lower:]' \
          | tr -c 'a-z0-9-' '-' \
          | sed -e 's/-\{1,\}/-/g' -e 's/^-//' -e 's/-$//' \
          | cut -c1-63)"
        [ -n "$serial" ] || serial="radiantwave-unknown"
        desired="$serial"
      fi

      state="$(tailscale status --json 2>/dev/null \
        | sed -n 's/.*"BackendState": *"\([A-Za-z]*\)".*/\1/p' | head -n1 || true)"
      if [ "$state" = "Running" ]; then
        current_host="$(tailscale status --json 2>/dev/null \
          | sed -n 's/.*"HostName": *"\([^"]*\)".*/\1/p' | head -n1 || true)"
        if [ "$current_host" != "$desired" ]; then
          echo "radiantwave-tailscale-auth: renaming node '$current_host' -> '$desired'"
          tailscale set --hostname="$desired" || exit 1
        else
          echo "radiantwave-tailscale-auth: already joined as '$desired'"
        fi
        exit 0
      fi

      if [ -z "$license_raw" ] || [ -z "$email" ]; then
        echo "radiantwave-tailscale-auth: waiting for license key and email before joining" >&2
        exit 0
      fi

      # Ask the portal for a single-use, 10-minute Headscale preauth key. The
      # portal holds the Headscale API credential; the key is never persisted.
      payload="$(${pkgs.jq}/bin/jq -nc \
        --arg email "$email" --arg licenseKey "$license_raw" \
        '{email: $email, licenseKey: $licenseKey}')"
      response=""
      if ! response="$(${pkgs.curl}/bin/curl -fsS \
        --connect-timeout 5 --max-time 10 \
        -X POST -H 'Content-Type: application/json' --data "$payload" \
        'https://www.radiantwavetech.com/api/v1/machines/tailnet-key' 2>/dev/null)"
      then
        echo "radiantwave-tailscale-auth: portal key request failed; will retry" >&2
        exit 0
      fi
      auth_key="$(printf '%s' "$response" \
        | ${pkgs.jq}/bin/jq -r '.key // empty' 2>/dev/null || true)"
      if [ -z "$auth_key" ]; then
        echo "radiantwave-tailscale-auth: portal returned no tailnet key; will retry" >&2
        exit 0
      fi

      echo "radiantwave-tailscale-auth: joining as '$desired' (state: ''${state:-unknown})"
      for _ in $(seq 1 5); do
        if tailscale up \
             --auth-key="$auth_key" \
             --login-server=https://hs.radiantwavetech.com \
             --hostname="$desired" \
             --accept-dns=false
        then
          unset auth_key
          echo "radiantwave-tailscale-auth: connected"
          exit 0
        fi
        sleep 2
      done
      unset auth_key

      echo "radiantwave-tailscale-auth: could not join tailnet after retries;" >&2
      echo "radiantwave-tailscale-auth: leaving the join to the retry timer" >&2
      exit 0
    '';
  };

  # The join only needs to happen once per node, but it fails for reasons
  # outside our control: the network may not be usable yet at boot, tailscaled
  # may be restarted later, or the preauth key may be rotated out from under
  # the fleet. A timer re-runs the (idempotent) join so a home recovers on its
  # own instead of needing a manual `systemctl restart`.
  #
  # This replaces the old behavior where the one-shot unit failed once at boot
  # and stayed failed forever (Restart=no, NRestarts=0).
  systemd.timers.radiantwave-tailscale-auth = {
    description = "Periodically ensure the home is joined to the tailnet";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      # The join is attempted at boot via multi-user.target above; this is the
      # first retry in case that one lost the race with the network.
      OnBootSec = "5min";
      # Measured from when the unit last went inactive, so a slow join doesn't
      # immediately retrigger.
      OnUnitInactiveSec = "10min";
      Unit = "radiantwave-tailscale-auth.service";
    };
  };

  system.autoUpgrade = {
    enable = true;
    flake = upgradeFlakeRef;
    dates = "*:00/10";
    # --impure: the flake reads the channel's published manifest at eval time
    # (builtins.fetchurl) to pick the app store path for the next generation.
    flags = [ "--refresh" "--impure" "-L" ];
    operation = "switch";
  };

  # Virtual machine declaration
  virtualisation.vmVariant = {
    boot.loader.systemd-boot.enable = pkgs.lib.mkForce false;
    boot.loader.efi.canTouchEfiVariables = pkgs.lib.mkForce false;
    virtualisation.forwardPorts = [
      { from = "host"; host.port = 2222; guest.port = 22; }
    ];
    virtualisation.qemu.options = [
      "-device intel-hda"
      "-device hda-duplex"
      "-vga virtio"
    ];
    virtualisation = {
      cores = 8;
      memorySize = 8192;
    };
    services.logrotate.enable = false;
  };
  virtualisation.diskSize = 10485760;

  # NixOS settings.
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  nix.settings.accept-flake-config = true;
  # The app baked into each generation comes from the channel's published
  # manifest, fetched at eval time with `builtins.fetchurl` (see flake.nix).
  # Disable the tarball cache so a rebuild during autoUpgrade always reads the
  # current manifest instead of a copy up to an hour old.
  nix.settings.tarball-ttl = 0;
  nix.settings.extra-substituters = [
    "https://attic.radiantwavetech.com/radiantwave"
    "https://attic.radiantwavetech.com/radiantwave-dev"
  ];
  nix.settings.extra-trusted-public-keys = [
    "radiantwave:QADrjpBWJssTZ3KmiZtcWEf4uAm66oOlHmtQI3jkrgA="
    "radiantwave-dev:B8FhLu3MQ9JfeEIHIKNrKxnP+3akzzkqMbTZR4hRfj0="
  ];
  system.stateVersion = "24.05";

  ############################################################
  # User configuration
  ############################################################

  users.users.root.openssh.authorizedKeys.keys = myKey;
  users.users.kiosk = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = ["audio" "video" "input" "networkmanager" "wheel" "seat"];
    openssh.authorizedKeys.keys = myKey;
  };

  services.getty.autologinUser = "kiosk";

  ############################################################
  # Service configuration
  ############################################################

  services.pipewire = { enable = true; alsa.enable = true; pulse.enable = true; };

  # New sinks with no stored volume default to ~40% in WirePlumber 0.5+.
  # Force every newly-created sink to 100% so switching the default sink
  # never changes the volume.
  services.pipewire.wireplumber.extraConfig."99-home-audio" = {
    "wireplumber.settings"."device.routes.default-sink-volume" = 1.0;
  };

  # --- Pin all system audio sinks to 100% before RadiantWave launches ---
  # User unit (PipeWire runs per-user in the kiosk session), owned by this
  # system config. Ordered after PipeWire/WirePlumber; the retry loop covers
  # sink readiness at boot. Pins every connected sink (not just the default)
  # and unmutes them, so switching the default sink never changes the volume.
  # The kiosk loginShellInit waits on this before launching RadiantWave.
  systemd.user.services.radiantwave-audio-init = {
    description = "Pin all system audio sinks to 100% and unmute";
    after = [ "pipewire.service" "wireplumber.service" ];
    wants = [ "pipewire.service" "wireplumber.service" ];
    serviceConfig = {
      Type = "oneshot";
    };
    script = ''
      # Wait until WirePlumber exposes at least one sink.
      # `wpctl list` output is tab-separated: ID, name, media/object type,
      # then `*` if the node is the current default. `cut -f1` grabs the ID.
      sinks=""
      for i in {1..30}; do
        sinks=$(${pkgs.wireplumber}/bin/wpctl list audio sinks 2>/dev/null \
          | ${pkgs.coreutils}/bin/cut -f1)
        if [ -n "$sinks" ]; then
          break
        fi
        sleep 1
      done

      # Pin and unmute every connected sink
      for sink_id in $sinks; do
        ${pkgs.wireplumber}/bin/wpctl set-volume "$sink_id" 1.0 2>/dev/null || true
        ${pkgs.wireplumber}/bin/wpctl set-mute "$sink_id" 0 2>/dev/null || true
      done

      # Fallback in case the sink list came up empty
      ${pkgs.wireplumber}/bin/wpctl set-volume @DEFAULT_AUDIO_SINK@ 1.0 2>/dev/null || true
      ${pkgs.wireplumber}/bin/wpctl set-mute @DEFAULT_AUDIO_SINK@ 0 2>/dev/null || true

      # Persist 100% as WirePlumber's default for any brand-new sink so it
      # comes up at full volume even before this service runs on next boot.
      ${pkgs.wireplumber}/bin/wpctl settings device.routes.default-sink-volume 1.0 --save 2>/dev/null || true
    '';
  };

  services.seatd.enable = true;
  services.openssh.enable = true;
  services.openssh.settings.PermitRootLogin = "prohibit-password";

  # Networking Network-Manager
  services.resolved.enable = false;
  systemd.services.NetworkManager-wait-online.enable = false;
  systemd.network.wait-online.enable = false;

  # --- Set ownership of Radiantwave files ---
  systemd.tmpfiles.rules = [
    "d /home/kiosk/.local/radiantwave 0770 kiosk kiosk -"
  ];

  # --- Backup service: runs before nixos-upgrade ---
  systemd.services.radiantwave-backup = {
    description = "Backup RadiantWave user data before upgrade";
    before = [ "nixos-upgrade.service" ];
    wantedBy = [ "nixos-upgrade.service" ];
    serviceConfig = {
      Type = "oneshot";
      User = "kiosk";
    };
    script = ''
      BACKUP_DIR="/home/kiosk/.local/radiantwave-backup"
      SOURCE_DIR="/home/kiosk/.local/radiantwave"

      mkdir -p "$BACKUP_DIR"

      ${pkgs.rsync}/bin/rsync -a \
        --exclude='audio/' \
        "$SOURCE_DIR/" "$BACKUP_DIR/"

      echo "Backup completed at $(date)" > "$BACKUP_DIR/.backup-timestamp"
    '';
  };
}