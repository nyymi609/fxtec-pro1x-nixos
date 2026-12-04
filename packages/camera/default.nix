{ lib
, stdenv
, python3
, wrapGAppsHook3
, gobject-introspection
, gtk3
, glib
, gst_all_1
, libjpeg_turbo
, libcamera
, wlr-randr
, mpv
, clickclack
, makeWrapper
, makeDesktopItem
, copyDesktopItems
}:

# The Pro1X camera app, ported from fxtec-pro1x-guix (device/camera,
# AGPL-3.0, pro1x-develop GPL-3.0+): pro1x-camera-app (GTK 3 + GStreamer's
# libcamerasrc), pro1x-develop (a raw frame to a JPEG), pro1x-camera-open
# (the launcher); and ours, pro1x-dng (a raw frame to a DNG).
# libcamera is the Pro1X's (pro1x-libcamera): its libcamerasrc has the
# patches the app relies on (af-state, packed raw caps, controls kept).
let
  python = python3.withPackages (p: [ p.pygobject3 ]);
  gst = with gst_all_1; [
    gstreamer
    gst-plugins-base
    (gst-plugins-good.override { gtkSupport = true; }) # gtksink, v4l2h264enc, mp4mux, pulsesrc
    gst-plugins-bad # h264parse
  ];
in
stdenv.mkDerivation {
  pname = "pro1x-camera";
  version = "0-unstable-2026-12-03";

  src = ./.;

  nativeBuildInputs = [ wrapGAppsHook3 gobject-introspection makeWrapper copyDesktopItems ];

  # In Phosh's, Sway's (wofi, fuzzel) and other launchers; its app id is the
  # window's, so docks match the running window to it.
  desktopItems = [
    (makeDesktopItem {
      name = "org.pro1x.Camera";
      desktopName = "Camera";
      genericName = "Camera";
      comment = "Photos, RAW and videos with manual controls";
      exec = "pro1x-camera-open";
      icon = "camera-photo";
      categories = [ "AudioVideo" "Video" "Photography" ];
      startupWMClass = "org.pro1x.Camera";
      extraConfig."X-Purism-FormFactor" = "Workstation;Mobile;";
    })
  ];
  buildInputs = [ python gtk3 glib libjpeg_turbo libcamera ] ++ gst;

  buildPhase = ''
    runHook preBuild
    $CC -O2 -Wall -o pro1x-develop pro1x-develop.c -ljpeg -lm -lpthread
    $CC -O2 -Wall -o pro1x-dng pro1x-dng.c -lm
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    # pro1x-develop next to the app: it is found from the app's own path.
    install -Dm755 pro1x-develop $out/bin/pro1x-develop
    install -Dm755 pro1x-dng $out/bin/pro1x-dng
    install -Dm755 pro1x-camera-app $out/bin/pro1x-camera-app
    install -Dm755 pro1x-camera-open $out/bin/pro1x-camera-open
    substituteInPlace $out/bin/pro1x-camera-app \
      --replace-fail "#!/usr/bin/env python3" "#!${python}/bin/python3"
    runHook postInstall
  '';

  dontWrapGApps = true;
  postFixup = ''
    wrapProgram $out/bin/pro1x-camera-app "''${gappsWrapperArgs[@]}" \
      --prefix GST_PLUGIN_SYSTEM_PATH_1_0 : "${libcamera}/lib/gstreamer-1.0" \
      --prefix PATH : ${lib.makeBinPath [ wlr-randr mpv clickclack ]}:$out/bin
    wrapProgram $out/bin/pro1x-camera-open \
      --prefix PATH : ${lib.makeBinPath [ glib ]}:$out/bin
  '';

  meta = {
    description = "Camera app for the F(x)tec Pro1X on libcamera";
    # The app AGPL-3.0, pro1x-develop GPL-3.0+ (fxtec-pro1x-guix); pro1x-dng ours.
    license = with lib.licenses; [ agpl3Plus gpl3Plus ];
    platforms = lib.platforms.linux;
    mainProgram = "pro1x-camera-open";
  };
}
