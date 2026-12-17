{ config, lib, pkgs, ... }:

# Cameras through libcamera's software ISP with the Pro1X IPA (device/libcamera/): the
# patched libcamera knows the S5K4H7 and IMX582 sensors and the rear module's calibration.
# Apps: pro1x-camera (packages/camera; photos, RAW, video, manual controls), cameractr.
{
  options.pro1x.camera.enable = lib.mkEnableOption "camera stack (libcamera with the Pro1X sensors)";

  config = lib.mkIf config.pro1x.camera.enable {
    # The camera device is created inside WirePlumber, which loads libcamera through
    # PipeWire's SPA plugin. Point it at the patched libcamera (same version and ABI
    # as the stock one) instead of rebuilding PipeWire and everything above it. Only
    # while the versions match: pro1x-libcamera is held at 0.7.2 (overlay.nix), a
    # different soname from nixpkgs' 0.8.0, so PipeWire has the stock one for now.
    systemd.user.services.wireplumber.environment = lib.mkIf
      (pkgs.pro1x-libcamera.version == pkgs.libcamera.version)
      { LD_LIBRARY_PATH = "${pkgs.pro1x-libcamera}/lib"; };

    # XDG user dirs: without ~/.config/user-dirs.dirs camera apps have no
    # Pictures/Videos folder to save into. Created once, never overwritten.
    systemd.tmpfiles.rules =
      let
        u = config.users.users.nixos;
        own = "${u.name} ${u.group}";
        dirs = ''XDG_DESKTOP_DIR="$HOME/Desktop"\nXDG_DOWNLOAD_DIR="$HOME/Downloads"\nXDG_DOCUMENTS_DIR="$HOME/Documents"\nXDG_MUSIC_DIR="$HOME/Music"\nXDG_PICTURES_DIR="$HOME/Pictures"\nXDG_VIDEOS_DIR="$HOME/Videos"\n'';
      in
      [ "d ${u.home}/.config 0755 ${own} -" ]
      ++ map (d: "d ${u.home}/${d} 0755 ${own} -") [ "Desktop" "Downloads" "Documents" "Music" "Pictures" "Videos" ]
      ++ [ "f ${u.home}/.config/user-dirs.dirs 0644 ${own} - ${dirs}" ];

    environment.systemPackages = with pkgs; [
      pro1x-camera # the camera app: pro1x-camera-open
      pro1x-libcamera # `cam`
      pro1x-cameractrl # run: cameractr
      v4l-utils # media-ctl, v4l2-ctl
    ];

    services.udev.extraRules = ''
      # The rear module's EEPROM (lens shading, white balance and focus calibration)
      # is root-only; the IPA reads it as the user.
      ACTION=="add", SUBSYSTEM=="nvmem", KERNEL=="2-00502", RUN+="${pkgs.coreutils}/bin/chmod 0444 /sys%p/nvmem"
      # The camera app drives the white LED as its flash and torch.
      ACTION=="add", SUBSYSTEM=="leds", KERNEL=="white:flash-0", RUN+="${pkgs.coreutils}/bin/chgrp video /sys%p/brightness", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys%p/brightness"
    '';
  };
}
