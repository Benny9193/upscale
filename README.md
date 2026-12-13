# Photo Upscaler

Local AI photo upscaling on Windows (Real-ESRGAN, optional GFPGAN face restore). Nothing is uploaded.

## Use

- **Window:** run `install-shortcuts.ps1` once, then open "Photo Upscaler" (or run `gui.ps1`).
- **Drag and drop:** drop photos or folders onto `upscale.bat` or `upscale-faces.bat`.
- **Command line:** `.\upscale.ps1 C:\Photos -Scale 2 -Format jpg` (see `Get-Help .\upscale.ps1 -Full`).
- **Right-click / Send to:** run `install-menu.ps1`. `uninstall-menu.ps1` removes the menu and shortcuts.

## Downloads (not in git)

1. **Real-ESRGAN:** extract `realesrgan-ncnn-vulkan-20220424-windows.zip` from
   <https://github.com/xinntao/Real-ESRGAN/releases/tag/v0.2.5.0> into `realesrgan\`.
2. **Face restore (optional):** put these in `faces\models\`, from
   <https://github.com/facefusion/facefusion-assets/releases>:
   - `gfpgan_1.4.onnx` (release `models-3.0.0`)
   - `yunet_2023_mar.onnx` (release `models-3.4.0`)
3. **Face restore Python packages** (tested with Python 3.14):

   ```powershell
   python -m venv faces\.venv
   faces\.venv\Scripts\python.exe -m pip install numpy opencv-python-headless onnxruntime-directml
   ```
