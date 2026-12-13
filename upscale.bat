@echo off
rem Drag image files or folders onto this file to upscale them 4x (PNG). Subfolders included.
rem For other options run upscale.ps1 directly, e.g.:  upscale.ps1 photo.jpg -Scale 2 -Format jpg
if "%~1"=="" (
  echo Drag image files or folders onto upscale.bat to upscale them.
  pause
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0upscale.ps1" -Pause %*
