# Adds "Upscale with AI" to the File Explorer right-click menu (images and folders) and to Send to.
# Per-user only (HKCU + your SendTo folder); no admin needed. Undo with uninstall-menu.ps1.
# Windows 11: the entry is under "Show more options" (or Shift+right-click).
$ErrorActionPreference = 'Stop'
$root     = $PSScriptRoot
$launcher = Join-Path $root 'menu-launch.ps1'
$ps       = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$conhost  = "$env:SystemRoot\System32\conhost.exe"
$icon     = "$env:SystemRoot\System32\imageres.dll,-5356"

$presets = @(
    @{ Key = '1x4';    Preset = 'x4';    Label = 'Upscale 4x (PNG)';            Args = '' },
    @{ Key = '2x2jpg'; Preset = 'x2jpg'; Label = 'Upscale 2x (JPG)';            Args = '-Scale 2 -Format jpg' },
    @{ Key = '3faces'; Preset = 'faces'; Label = 'Upscale 4x + restore faces';  Args = '-Faces' }
)

# --- right-click menu (classic context menu), for image files and folders ---
$bases = 'HKCU:\Software\Classes\SystemFileAssociations\image\shell\PhotoUpscaler',
         'HKCU:\Software\Classes\Directory\shell\PhotoUpscaler'
foreach ($base in $bases) {
    if (Test-Path $base) { Remove-Item $base -Recurse -Force }
    New-Item $base -Force | Out-Null
    New-ItemProperty $base -Name MUIVerb     -Value 'Upscale with AI' | Out-Null
    New-ItemProperty $base -Name SubCommands -Value ''                | Out-Null
    New-ItemProperty $base -Name Icon        -Value $icon             | Out-Null
    foreach ($p in $presets) {
        $k = "$base\shell\$($p.Key)"
        New-Item "$k\command" -Force | Out-Null
        New-ItemProperty $k -Name MUIVerb          -Value $p.Label  | Out-Null
        New-ItemProperty $k -Name MultiSelectModel -Value 'Player'  | Out-Null   # no 15-item limit
        $cmd = "`"$conhost`" --headless `"$ps`" -NoProfile -ExecutionPolicy Bypass -File `"$launcher`" -Preset $($p.Preset) -Item `"%1`""
        Set-ItemProperty "$k\command" -Name '(default)' -Value $cmd
    }
    Write-Host "Added right-click menu: $base"
}

# --- Send to ---
$sendTo = [Environment]::GetFolderPath('SendTo')
$wsh = New-Object -ComObject WScript.Shell
foreach ($p in $presets) {
    $lnkPath = Join-Path $sendTo ("Upscale with AI - " + $p.Label.Replace('Upscale ', '') + '.lnk')
    $lnk = $wsh.CreateShortcut($lnkPath)
    $lnk.TargetPath       = $ps
    $lnk.Arguments        = "-NoProfile -ExecutionPolicy Bypass -File `"$root\upscale.ps1`" -Pause $($p.Args)".TrimEnd()
    $lnk.WorkingDirectory = $root
    $lnk.IconLocation     = $icon
    $lnk.Save()
    Write-Host "Added Send to: $lnkPath"
}
Write-Host 'Done.' -ForegroundColor Green
