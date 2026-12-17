{ config, lib, pkgs, ... }:

let
  cfg = config.pro1x.modem;
  verbose = lib.optionalString cfg.verbose " -v";
in
{
  options.pro1x.modem = {
    enable = lib.mkEnableOption "Qualcomm modem userspace services (tqftpserv, rmtfs, ModemManager)";
    verbose = lib.mkEnableOption "verbose logging for the modem services";
    efsWritable = lib.mkEnableOption ''
      writing the modem's EFS back to modemst1/modemst2 (rmtfs without -r),
      as Android does. Off: the modem's writes (NV changes, network
      registration state) stay in RAM until reboot. Back up modemst1,
      modemst2, fsg and fsc first'';
    xtra.enable = lib.mkEnableOption ''
      XTRA for faster GPS fixes: the predicted orbits file is fetched from the
      modem's own servers (xtracloud.net, ~50 KB, at most once a day) and
      injected with the current time after boot and every 12 hours'';
    volte.enable = lib.mkEnableOption ''
      VoLTE: 81voltd serves the IMS data connection the modem's own IMS stack
      asks the host for (without it the modem logs "IMS PDN cannot be brought
      up on AP" and calls go over 2G/3G), and a watchdog restarts it when the
      phone is on 4G without an IMS bearer'';
  };

  config = lib.mkIf cfg.enable {
    nixpkgs.overlays = [
      (final: prev: {
        tqftpserv = prev.tqftpserv.overrideAttrs (old: {
          postPatch = ''
            substituteInPlace translate.c \
              --replace-fail '"/lib/firmware/"' '"/run/current-system/firmware/"'
          '';
        });
      })
    ];

    networking.modemmanager.enable = true;
    # mm-netlink calls a transaction's completion function after freeing it:
    # ModemManager segfaults (netlink_messages_cb) when it sets up qmapmux0.0,
    # often after a resume, and mobile data is gone until it is back. Only the
    # daemon is patched, so what links libmm-glib isn't rebuilt.
    networking.modemmanager.package = pkgs.modemmanager.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ../packages/modemmanager/netlink-use-after-free.patch ];
    });
    environment.systemPackages = with pkgs; [ libqmi qrtr ]
      ++ lib.optional cfg.volte.enable pkgs.pro1x-81voltd;

    systemd.services = {
      ModemManager = {
        wantedBy = [ "multi-user.target" ];
        wants = [ "rmtfs.service" "tqftpserv.service" ];
        after = [ "rmtfs.service" "tqftpserv.service" ];
      };

      tqftpserv = {
        description = "TFTP server over QRTR (firmware for the modem)";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = "${pkgs.tqftpserv}/bin/tqftpserv${verbose}";
          Restart = "always";
          RestartSec = 1;
        };
      };
      rmtfs = {
        description = "Qualcomm remote filesystem service (modemst1/2, fsg, fsc)";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStartPre = pkgs.writeShellScript "rmtfs-wait-modem" ''
            export PATH=${lib.makeBinPath [ pkgs.coreutils ]}
            i=0
            while [ "$i" -lt 180 ]; do
              for n in /sys/class/remoteproc/*/name; do
                [ -r "$n" ] && [ "$(cat "$n")" = modem ] && exit 0
              done
              i=$((i + 1))
              sleep 1
            done
            echo "modem remoteproc did not appear" >&2
            exit 1
          '';
          TimeoutStartSec = 240;
          ExecStart = "${pkgs.rmtfs}/bin/rmtfs${lib.optionalString (!cfg.efsWritable) " -r"} -P -s${verbose}";
          Restart = "always";
          RestartSec = 1;
        };
        unitConfig.StartLimitIntervalSec = 0;
      };

      # The GNSS engine comes up locked (NV 452 gps1_lock = 3, MI and MT):
      # Android's location HAL unlocks it, here nothing did and every session
      # stayed silent. rmtfs -r keeps the modem's NV writes in RAM, so it is
      # unlocked again at every boot. ModemManager's GPS reads NMEA, and its
      # own "setup NMEA traces" times out on this modem (the Get NMEA Types
      # indication comes before the response), so the types are set here too.
      pro1x-gnss-unlock = {
        description = "Unlock the modem's GNSS engine";
        wantedBy = [ "multi-user.target" ];
        after = [ "rmtfs.service" "ModemManager.service" ];
        wants = [ "rmtfs.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = 300;
        };
        path = [ pkgs.libqmi pkgs.qrtr pkgs.gnugrep pkgs.coreutils ];
        script = ''
          # The modem's location service (16) shows up a while after boot
          for _ in $(seq 120); do
            qrtr-lookup | grep -q '^ *16 .* 0 ' && break
            sleep 2
          done
          for _ in $(seq 5); do
            qmicli -d qrtr://0 --loc-set-engine-lock=none &&
              qmicli -d qrtr://0 --loc-set-nmea-types='gga|rmc|gsv|gsa|vtg' &&
              exit 0
            sleep 5
          done
          exit 1
        '';
      };

      # The modem asks over QRTR (service 770) for its IMS data connection and
      # 81voltd opens it through ModemManager (APN chosen by the modem). From
      # the Guix port (mlaparie/fxtec-pro1x-guix): incoming calls on 4G rang 8
      # of 8 with it against about 1 in 3 without, outgoing calls rang in ~1 s
      # over VoLTE. ModemManager dials the number only; the modem picks IMS.
      pro1x-81voltd = lib.mkIf cfg.volte.enable {
        description = "IMS data service for the modem's VoLTE (81voltd)";
        # Goes and comes back with ModemManager (it also restarts after its
        # crashes, see the patch above)
        wantedBy = [ "multi-user.target" "ModemManager.service" ];
        after = [ "ModemManager.service" ];
        bindsTo = [ "ModemManager.service" ];
        environment = lib.mkIf cfg.verbose { G_MESSAGES_DEBUG = "all"; };
        serviceConfig = {
          ExecStart = lib.getExe pkgs.pro1x-81voltd;
          Restart = "always";
          RestartSec = 2;
        };
      };

      # After a stay on 3G (a call fell back there) the modem closed the IMS
      # bearer and, back on 4G, 81voltd opened no new one until it was
      # restarted (Guix port, 2026-11-05). So: on 4G for 30 s without a
      # connected bearer on the "ims" APN, delete the dead IMS bearers and
      # restart 81voltd; wait 90 s, twice as long after each restart that did
      # not help (at most 30 min), for networks without VoLTE.
      pro1x-volte-watch = lib.mkIf cfg.volte.enable {
        description = "Restart 81voltd when 4G has no IMS bearer";
        wantedBy = [ "multi-user.target" ];
        # wants, not bindsTo: it restarts 81voltd itself
        after = [ "pro1x-81voltd.service" ];
        wants = [ "pro1x-81voltd.service" ];
        path = [ config.networking.modemmanager.package pkgs.gnused pkgs.gnugrep pkgs.coreutils config.systemd.package ];
        serviceConfig.Restart = "always";
        script = ''
          kv() { sed -n "s/^$1 *: //p"; }
          miss=0 wait=90
          while :; do
            sleep 10
            m=$(mmcli -m any --output-keyvalue 2>/dev/null) || { miss=0; continue; }
            grep -q '^modem.generic.access-technologies.value.*: lte' <<<"$m" || { miss=0; continue; }
            up="" stale=""
            for b in $(sed -n 's/^modem.generic.bearers.value[^:]*: *//p' <<<"$m"); do
              k=$(mmcli -b "$b" --output-keyvalue 2>/dev/null)
              apn=$(kv bearer.properties.apn <<<"$k")
              [ "''${apn,,}" = ims ] || continue
              if [ "$(kv bearer.status.connected <<<"$k")" = yes ]; then up=1; else stale="$stale $b"; fi
            done
            if [ -n "$up" ]; then miss=0 wait=90; continue; fi
            miss=$((miss + 1))
            [ $miss -ge 3 ] || continue
            echo "on 4G without an IMS bearer: restarting 81voltd (next wait $wait s)"
            for b in $stale; do mmcli -m any --delete-bearer="$b" >/dev/null 2>&1; done
            systemctl restart pro1x-81voltd.service
            sleep $wait
            wait=$((wait * 2)); [ $wait -le 1800 ] || wait=1800
            miss=0
          done
        '';
      };

      # Injected data lives in the modem's RAM; ModemManager won't inject it
      # here (see packages/xtra), so this does
      pro1x-xtra = lib.mkIf cfg.xtra.enable {
        description = "Fetch and inject XTRA (GPS predicted orbits) and time";
        wantedBy = [ "multi-user.target" ];
        after = [ "pro1x-gnss-unlock.service" "network-online.target" ];
        wants = [ "pro1x-gnss-unlock.service" ];
        serviceConfig = {
          Type = "oneshot";
          StateDirectory = "pro1x-xtra";
          ExecStart = "${pkgs.pro1x-xtra}/bin/pro1x-xtra";
        };
      };
    };

    systemd.timers.pro1x-xtra = lib.mkIf cfg.xtra.enable {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnUnitActiveSec = "12h";
        RandomizedDelaySec = "30m";
      };
    };
  };
}
