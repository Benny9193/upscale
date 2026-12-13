# Photo Upscaler

Local AI photo upscaling on Windows (Real-ESRGAN, optional GFPGAN face restore). Nothing is uploaded.

## Use

- **Window:** run `install-shortcuts.ps1` once, then open "Photo Upscaler" (or run `gui.ps1`).
- **Drag and drop:** drop photos or folders onto `upscale.bat` or `upscale-faces.bat`.
- **Command line:** `.\upscale.ps1 C:\Photos -Scale 2 -Format jpg` (see `Get-Help .\upscale.ps1 -Full`).
- **Right-click / Send to:** run `install-menu.ps1`. `uninstall-menu.ps1` removes the menu and shortcuts.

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
