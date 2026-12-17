final: prev: {
  pro1x-kernel = final.callPackage ./packages/kernel { };
  pro1x-firmware = final.callPackage ./packages/firmware { };
  pro1x-uboot = final.callPackage ./packages/uboot { };
  pro1x-audio = final.callPackage ./packages/audio { };
  pro1x-cameractrl = final.callPackage ./packages/cameractrl { };
  # The camera app (packages/camera), on the Pro1X libcamera
  pro1x-camera = final.callPackage ./packages/camera { libcamera = final.pro1x-libcamera; };
  pro1x-diag = final.callPackage ./packages/diag { };
  pro1x-xtra = final.callPackage ./packages/xtra { };
  pro1x-81voltd = final.callPackage ./packages/81voltd { };
  pro1x-fingerprint = final.callPackage ./packages/fingerprint { };

  # libcamera with the Pro1X sensors (S5K4H7 front, IMX582 rear): sensor helpers
  # with the analogue gain model and black level, then the Pro1X software ISP
  # and IPA (device/libcamera/README.md). Kept under its own name so nothing
  # else rebuilds. Held at 0.7.2: 0.8.0 moved the software ISP's IPA
  # (src/ipa/simple -> softisp) and brought its own lens shading and AGC/AWB,
  # which the patches have yet to be ported to.
  pro1x-libcamera = prev.libcamera.overrideAttrs (old: {
    version = "0.7.2";
    src = final.fetchgit {
      url = "https://git.libcamera.org/libcamera/libcamera.git";
      rev = "v0.7.2";
      hash = "sha256-vhFkeT1j2KKm+CVvGrtH5BEYJSEdaX7N7DRdA0a9EWk=";
    };
    patches = (old.patches or [ ]) ++ [
      ./device/libcamera/s5k4h7-sensor.patch
      ./device/libcamera/imx582-sensor.patch
      ./device/libcamera/libcamera-pro1x-pipeline.patch  # zone stats, LSC, VBLANK, GPU zero-copy
      ./device/libcamera/libcamera-pro1x-ipa.patch       # Otp, Lsc, Agc, Awb, Ccm, Af
      ./device/libcamera/libcamera-pro1x-gstreamer.patch # libcamerasrc for the camera app
    ];
    # Tuning files, looked up by sensor name (otherwise uncalibrated.yaml is used).
    postInstall = (old.postInstall or "") + ''
      install -Dm644 ${./device/libcamera/imx582.yaml} $out/share/libcamera/ipa/simple/imx582.yaml
      install -Dm644 ${./device/libcamera/s5k4h7.yaml} $out/share/libcamera/ipa/simple/s5k4h7.yaml
    '';
  });

  # phoc aborts on any switch that is neither lid nor tablet-mode, e.g. the keyboard
  # slide sensor (SW_KEYPAD_SLIDE), so Phosh crash-loops while the keyboard is open.
  # Ignore such switches instead.
  phoc = prev.phoc.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./device/phoc/ignore-unknown-switch.patch ];
  });
}
