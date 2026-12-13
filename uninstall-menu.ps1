# Removes everything install-menu.ps1 and install-shortcuts.ps1 added.
foreach ($k in 'HKCU:\Software\Classes\SystemFileAssociations\image\shell\PhotoUpscaler',
               'HKCU:\Software\Classes\Directory\shell\PhotoUpscaler') {
    if (Test-Path $k) { Remove-Item $k -Recurse -Force; Write-Host "Removed $k" }
}
Get-ChildItem ([Environment]::GetFolderPath('SendTo')) -Filter 'Upscale with AI - *.lnk' -ErrorAction SilentlyContinue |
    ForEach-Object { Remove-Item $_.FullName -Force; Write-Host "Removed $($_.FullName)" }
foreach ($f in (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Photo Upscaler.lnk'),
               (Join-Path ([Environment]::GetFolderPath('Programs')) 'Photo Upscaler.lnk')) {
    if (Test-Path $f) { Remove-Item $f -Force; Write-Host "Removed $f" }
}
Write-Host 'Done.' -ForegroundColor Green
