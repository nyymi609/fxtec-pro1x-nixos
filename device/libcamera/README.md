# libcamera for the Pro1X

Patches for libcamera 0.7.2 (nixpkgs), applied in this order by `overlay.nix`
(`pro1x-libcamera`), and the tuning files the IPA reads by sensor name.

| File | What |
|---|---|
| `s5k4h7-sensor.patch`, `imx582-sensor.patch` | Sensor helpers: analogue gain model, black level |
| `libcamera-pro1x-pipeline.patch` | Software ISP and simple pipeline (below) |
| `libcamera-pro1x-ipa.patch` | The IPA's algorithms (below) |
| `libcamera-pro1x-gstreamer.patch` | libcamerasrc for the camera app (`packages/camera`) |
| `imx582.yaml`, `s5k4h7.yaml` | Tuning: calibration offsets, CCMs, AE/AWB/AF settings |

The Pro1X has no ISP that mainline drives: CAMSS delivers raw Bayer frames and
libcamera's software ISP debayers them, on the CPU or the GPU. These patches give it
statistics and algorithms in the manner of a hardware ISP's IPA (rkisp1/rkisp2).

## Pipeline (`libcamera-pro1x-pipeline.patch`)

- Statistics: a 16x12 zone grid (R, G, B of unclipped samples, clipped count, two
  green sharpness bands), every frame, gathered before debayering so that lens moves
  and exposure changes reach the sensor a frame sooner. Sparser lines above 6 MP.
- Lens shading correction: in the CPU debayer on the copied input lines; in the GPU
  shader from a small texture.
- GPU debayer: packed rows of a stride the GPU can't import (Adreno wants 64-byte
  pitches, CAMSS gives width x 5 / 4) are imported several rows at a time as RGBA
  texels, zero-copy, instead of a texture upload each frame; the statistics cover what
  the picture shows (upstream took the input's top left corner when scaling).
- Simple pipeline: VBLANK written before the exposure (exposures longer than a frame),
  the configured sensor mode passed to the IPA (it only had the default one), the
  focus lens, delayed controls written at frame arrival (CAMSS has no frame start
  event) and looked up by the frame's sensor sequence.
- IMX582 and S5K4H7 sensor delays as measured on the phone.

## IPA (`libcamera-pro1x-ipa.patch`)

- Otp: the rear module's factory calibration from its EEPROM (nvmem `2-00502`, made
  readable by `modules/camera.nix`): lens shading grid, white balance reference, lens
  codes at infinity and macro.
- Lsc: the shading grid mapped onto the sensor mode; less luminance correction at high
  gain (noise), colour shading always in full.
- Agc: libipa's AgcMeanLuminance on the zones: metering modes (spot on the focus window),
  constraint and exposure modes, EV, manual time and gain, 50 Hz flicker periods, frame
  duration through VBLANK, digital gain, lux.
- Awb: grey search along the colour temperature curve, moved through the module's
  reference; priors by lux; AwbMode ranges; manual gains or colour temperature; lock.
- Ccm: Qualcomm's matrices for these modules, interpolated by temperature, desaturated
  at high gain.
- Af: lens positions in dioptres from the calibration; contrast measure on the focus
  window; coarse scan with early stop, peak fitted and checked; continuous mode with
  scene change detection and a local climb; AfWindows, AfRange, AfSpeed, AfPause,
  LensPosition.

## libcamerasrc (`libcamera-pro1x-gstreamer.patch`)

From the fxtec-pro1x-guix port (moWerk's and theirs): control access serialised and
AfState as `af-state`; the 10-bit CSI-2 packed formats named in caps (the raw stream as
a pad); controls put into a request only once it is queued (changes made while
streaming were lost). Ours: ColourTemperature as `colour-temperature`.

## Working on it

Building libcamera natively on the phone is much faster than under emulation: a
`nix print-dev-env` of nixpkgs' libcamera, meson with the same options, then `cam` from
the build tree with `LIBCAMERA_IPA_CONFIG_PATH` pointing at these tuning files. The
patches are diffs of such a tree against libcamera 0.7.2 plus the two sensor patches.
