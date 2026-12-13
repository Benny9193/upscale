# Puts a "Photo Upscaler" shortcut on the desktop and in the Start menu. Undo with uninstall-menu.ps1.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$targets = @(
    (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Photo Upscaler.lnk'),
    (Join-Path ([Environment]::GetFolderPath('Programs')) 'Photo Upscaler.lnk')
)
$wsh = New-Object -ComObject WScript.Shell
foreach ($path in $targets) {
    $l = $wsh.CreateShortcut($path)
    $l.TargetPath       = "$env:SystemRoot\System32\conhost.exe"
    $l.Arguments        = "--headless `"$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile -STA -ExecutionPolicy Bypass -File `"$root\gui.ps1`""
    $l.WorkingDirectory = $root
    $l.IconLocation     = "$env:SystemRoot\System32\imageres.dll,-5356"
    $l.Description      = 'Photo Upscaler (local AI)'
    $l.Save()
    Write-Host "Added: $path"
}
Write-Host 'Done.' -ForegroundColor Green
