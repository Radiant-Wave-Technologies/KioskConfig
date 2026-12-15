{ config, lib, pkgs, ... }:

{
  networking.hostName = lib.mkForce "radiantwavehome-vm";

  # SDL 3.4.8 registers ARGB8888 GBM buffers as ARGB8888 framebuffers, but
  # virtio-gpu's primary plane only accepts XRGB8888, so SetCrtc/atomic commit
  # fails with EINVAL and the fbcon remains on screen. Apply the upstream
  # fix (SDL PR #16928) to the VM's SDL3 build.
  nixpkgs.overlays = [
    (final: prev: {
      sdl3 = prev.sdl3.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./sdl3-kmsdrm-xrgb8888.patch ];
        doCheck = false;
      });
    })
  ];

  # Virtual hardware: virtio disk/net/gpu/input.
  boot.initrd.availableKernelModules = lib.mkForce [
    "virtio_pci"
    "virtio_blk"
    "virtio_scsi"
    "virtio_net"
    "virtio_gpu"
    "virtio_input"
    "usbhid"
    "xhci_pci"
    "sd_mod"
  ];
  boot.kernelModules = [ "virtio_gpu" "virtio_input" ];

  # Fleet-only services are pointless inside the test VM.
  services.tailscale.enable = lib.mkForce false;
  services.tailscale.useRoutingFeatures = lib.mkForce "client";
  systemd.services.radiantwave-tailscale-auth.wantedBy = lib.mkForce [ ];
  systemd.services.radiantwave-tailscale-auth.wants = lib.mkForce [ ];
  systemd.timers.radiantwave-tailscale-auth.wantedBy = lib.mkForce [ ];
  system.autoUpgrade.enable = lib.mkForce false;
  systemd.services.radiantwave-backup.wantedBy = lib.mkForce [ ];

  services.openssh.settings.PasswordAuthentication = lib.mkForce true;
  services.openssh.settings.PermitRootLogin = lib.mkForce "yes";

  # Keep the VM bootable on its own disk.
  boot.loader.systemd-boot.enable = lib.mkForce true;
  # The QEMU EDK2 setup has no persistent NVRAM store; the firmware boots the
  # removable-path fallback \EFI\BOOT\BOOTAA64.EFI from /boot instead.
  boot.loader.efi.canTouchEfiVariables = lib.mkForce false;
  boot.kernelParams = [ "console=ttyAMA0" ];
  fileSystems."/" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-label/BOOT";
    fsType = "vfat";
    options = [ "fmask=0022" "dmask=0022" ];
  };

  networking.firewall.enable = lib.mkForce false;
}
