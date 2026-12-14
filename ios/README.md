# Kaona — iOS app

Camera app: ProRAW capture, a neutral in-house RAW development, and a 3D-LUT
look applied live in the viewfinder.

## Build

Requires macOS, Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
cd ios
DEVELOPMENT_TEAM=<your team id> xcodegen generate
open Kaona.xcodeproj
```

In Xcode, choose your team under **Signing & Capabilities** and set
`PRODUCT_BUNDLE_IDENTIFIER` to an identifier you own. The Info.plist keys,
including every permission text, come from `project.yml`. Check that
`Resources/Looks/*.cube` is in **Copy Bundle Resources**, or the look picker is
empty.

## Hardware

- A physical iPhone is required; the simulator has no camera.
- ProRAW needs an iPhone 12 Pro or later. Other devices fall back to Bayer RAW,
  then to processed HEIF. The badge at the top shows what the shutter produces.

## Permissions

The app asks for the camera, the microphone (video), the location (written into
the files, optional), and the photo library. It reads the library so its gallery
matches what is actually there, and adds the photographs it takes. See
`docs/privacy.md` for what is kept and what is sent.

## Layout

```
App/             entry point, language handling
Camera/          capture session, Metal preview, long exposure, level sensor
Render/          colour pipeline, film grain kernels, .cube reader, look catalog, recipes
Photos/          saving to the library, shot history
UI/              viewfinder, settings panel, editor, view models
Shared/          code compiled into both the app and the extensions
KaonaControls/   Control Center extension
KaonaCapture/    capture extension
tools/           localization scripts
```

## Render pipeline

1. Base: RAW developed with `boostAmount = 0` (still), or the ISP output as is
   (preview).
2. Tone curve.
3. White balance.
4. Halation.
5. Look (3D LUT).
6. Look intensity.
7. Black point.
8. Grain (Metal kernel).
9. Crop to the chosen aspect ratio.

The `CIContext` works in gamma-encoded sRGB rather than Core Image's default
linear space, because the LUTs are fitted in gamma sRGB (`tools/fit_lut.py`);
`tools/apply_lut.py` then manipulates the same numbers and serves as the
reference implementation. `boostAmount = 0` turns off Apple's contrast and
saturation boost so the tonal response is linear.

## Known limits

- The bundled `.cube` looks are hand-built approximations, not measured
  transforms of any camera.
- Viewfinder frames are already tone-mapped by the ISP, so the preview looks
  slightly more contrasty than the final file.
- The virtual triple camera caps at 24 MP; the 48 MP mode uses the main camera
  alone, so switching resolution switches device.
- Exposures longer than one second are stacked from viewfinder frames: lower
  resolution, no ProRAW.
- Re-grading a shot works on the stored preview; imports are re-graded at full
  resolution.
- Aids (zebras, focus peaking, grid, level) are drawn only through
  `CameraController.decorate()` and never reach a file.

## Localization

See `docs/localization.md`.
