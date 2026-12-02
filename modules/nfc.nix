{ config, lib, pkgs, ... }:

# NFC: the NXP NCI 2.0 controller (PN557) on I2C1 at 0x28, driven by the
# kernel's nxp-nci (patches pro1x-nfc and pro1x-nfc-init, from
# fxtec-pro1x-guix). neard reads and writes tags through the kernel's NFC
# netlink interface and offers them on the system bus (org.neard); nfctool
# lists the adapter and a tag's UID:
#   nfctool -l              adapters (nfc0)
#   nfctool -d nfc0 -1 -p   power it on and poll once for a tag
# As in the Guix port: the adapter powered when neard starts, no constant
# polling (it keeps the radio busy and costs battery; a client starts a poll
# when it scans), and members of the users group may use neard on D-Bus
# (its own policy allows root and at_console sessions only, which a uwsm
# session is not).
let
  cfg = config.pro1x.nfc;
  policy = pkgs.writeTextDir "share/dbus-1/system.d/pro1x-neard-users.conf" ''
    <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
     "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
    <busconfig>
      <policy group="users">
        <allow send_destination="org.neard"/>
      </policy>
    </busconfig>
  '';
in
{
  options.pro1x.nfc.enable = lib.mkEnableOption "NFC (neard, nfctool) on the NXP controller";

  config = lib.mkIf cfg.enable {
    services.neard = {
      enable = true;
      settings.General = {
        DefaultPowered = true;
        ConstantPoll = false;
        ResetOnError = true;
      };
    };
    # NixOS's module installs the unit (Type=dbus) but neither starts it nor
    # gives it a D-Bus activation file: started at boot here
    systemd.services.neard.wantedBy = [ "multi-user.target" ];
    services.dbus.packages = [ policy ];
    environment.systemPackages = [ pkgs.neard ];
  };
}
