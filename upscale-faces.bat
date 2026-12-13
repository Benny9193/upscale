@echo off
rem Drag image files or folders onto this file to upscale them 4x AND restore faces (old/blurry portraits).
if "%~1"=="" (
  echo Drag image files or folders onto upscale-faces.bat to upscale them with face restoration.
  pause
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0upscale.ps1" -Faces -Pause %*
