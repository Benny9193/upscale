# Photo Upscaler

Local AI photo upscaling on Windows (Real-ESRGAN, optional GFPGAN face restore). Nothing is uploaded.

## Use

- **Window:** run `install-shortcuts.ps1` once, then open "Photo Upscaler" (or run `gui.ps1`).
- **Drag and drop:** drop photos or folders onto `upscale.bat` or `upscale-faces.bat`.
- **Command line:** `.\upscale.ps1 C:\Photos -Scale 2 -Format jpg` (see `Get-Help .\upscale.ps1 -Full`).
- **Right-click / Send to:** run `install-menu.ps1`. `uninstall-menu.ps1` removes the menu and shortcuts.

### Finishing options

These run after the upscale, in the window (Enhance, Smoothing, Texture) or on the command line. They use the
same Python tools as face restoration, so they are unavailable after a `-NoFaces` setup.

- **Enhance** (`-Enhance`, `-EnhanceStrength 0..1`, normal is 0.5): eases colour casts, lifts shadows, adds local
  contrast, colour and sharpening. Output names get `_enhanced`.
- **Smoothing** (`-Denoise 0..1`, default 1): how much of the AI's smoothing to keep. Lower values look more natural
  and less "painted" by mixing in brightness detail from a lightly cleaned plain upscale. Colour stays the AI's.
- **Texture** (`-Texture 0..1`, default 0): adds the original's fine grain back on top, brightness only.
- **Tiles** (`-Tile`, default automatic): images that come out blank after a GPU error are retried with 128 px
  tiles and reported as failed if still blank.

## Setup (fresh copy)

The tools and models are not in git. This one command downloads and checks them, installs the
Python packages and runs a test upscale:

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1
```

Options: `-Shortcuts` (desktop and Start menu), `-Menu` (right-click and Send to), `-NoFaces`
(upscaling only, about 43 MB instead of about 450 MB). Face restoration needs Python 3.12 or newer.

Sources: [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN/releases/tag/v0.2.5.0) and
[facefusion-assets](https://github.com/facefusion/facefusion-assets/releases) (GFPGAN 1.4, YuNet).

## Android app

`android/` is a phone version. It upscales 2x or 4x on the phone itself, has a before/after slider, accepts photos
shared from a gallery, and saves to `Pictures/PhotoUpscaler`. It requests no network access.

- **Install:** copy `android/PhotoUpscaler-1.0.apk` to the phone, open it, and allow installing from that source.
  Needs Android 11 or newer on a 64-bit ARM phone.
- **Original names:** use **Browse files** instead of **Add photos** to keep a photo's file name.
- **Speed:** with **Use graphics/AI chip** on, the first upscale times the graphics chip (WebGPU) and AI chip (NNAPI)
  against the processor, checks they produce the same picture, and remembers the fastest. Turn it off and on to retest.
- **Long batches:** they keep running with the screen off, in another app, or after closing this one, with progress, time remaining and
  Cancel in a notification. This is why the app asks to send notifications; it works without them too. Photos added while a batch runs join the end of it.
- **Differences from the PC version:** uses the smaller Real-ESRGAN General x4v3 model, has no face restoration or
  folder processing, and shrinks very large photos first so the result stays within 48 megapixels.
- **Photo details:** date and camera details are copied. Android's photo picker hides original file names (and
  usually location), so photos added that way get numbered names; photos shared from a gallery may keep theirs.
- **Build:** `cd android`, set `JAVA_HOME` to a JDK 21, run `.\gradlew.bat assembleRelease`
  (add `-Pabi=x86_64` for an emulator). The APK is signed with the local debug key, for sideloading only.
- **Model:** `android/app/src/main/assets/` holds Qualcomm's ONNX export of Real-ESRGAN General x4v3
  (BSD-3-Clause, from [xinntao/Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN)).
- ONNX Runtime adds telemetry and network permission by default; the manifest removes both. Keep that in place
  when updating the library.
