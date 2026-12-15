# Photo Upscaler window. Runs upscale.ps1 in the background; everything stays on this PC.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace Win -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
[void][Win.Dpi]::SetProcessDPIAware()
[System.Windows.Forms.Application]::EnableVisualStyles()
if (-not ('CompareView' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'compare-view.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing }

$root      = $PSScriptRoot
$upscale   = Join-Path $root 'upscale.ps1'
$settingsF = Join-Path $root 'gui-settings.json'
$facesOk   = Test-Path (Join-Path $root 'faces\.venv\Scripts\python.exe')
$postOk    = $facesOk -and (Test-Path (Join-Path $root 'post\postprocess.py'))    # enhance / smoothing / texture
$imageExt  = '.jpg', '.jpeg', '.png', '.webp', '.bmp', '.tif', '.tiff'

# ---------- helpers ----------
$probe = New-Object System.Windows.Forms.Form
$k = $probe.CreateGraphics().DpiX / 96.0; $probe.Dispose()
function S([double]$v) { [int]($v * $k) }

function New-Ctl($type, [hashtable]$props) {
    $c = New-Object "System.Windows.Forms.$type"
    foreach ($p in $props.Keys) { $c.$p = $props[$p] }
    $c
}

# ---------- settings ----------
$cfg = @{ Scale = 4; Format = 'png'; Model = 'photo'; Faces = $false; Strength = 80; Enhance = $false; EnhStrength = 50; Denoise = 100; Texture = 0; Recurse = $true; Force = $false; OutMode = 'next'; OutDir = ''; Notify = $true }
if (Test-Path $settingsF) {
    try { $saved = Get-Content $settingsF -Raw | ConvertFrom-Json; foreach ($p in $saved.PSObject.Properties) { $cfg[$p.Name] = $p.Value } } catch { }
}

# ---------- window ----------
$form = New-Ctl Form @{ Text = 'Photo Upscaler'; Size = (New-Object System.Drawing.Size (S 1180), (S 780)); StartPosition = 'CenterScreen'
    MinimumSize = (New-Object System.Drawing.Size (S 900), (S 600)); AllowDrop = $true; Font = (New-Object System.Drawing.Font 'Segoe UI', 9) }
try { $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon("$root\realesrgan\realesrgan-ncnn-vulkan.exe") } catch { }

$split = New-Ctl SplitContainer @{ Dock = 'Fill'; SplitterWidth = (S 6); Padding = (New-Object System.Windows.Forms.Padding (S 8)) }
$form.Controls.Add($split)

# ===== left: inputs + options =====
$left = New-Ctl TableLayoutPanel @{ Dock = 'Fill'; ColumnCount = 1; RowCount = 6 }
$left.RowStyles.Add((New-Object System.Windows.Forms.RowStyle 'AutoSize')) | Out-Null
$left.RowStyles.Add((New-Object System.Windows.Forms.RowStyle 'Percent', 100)) | Out-Null
foreach ($i in 1..4) { $left.RowStyles.Add((New-Object System.Windows.Forms.RowStyle 'AutoSize')) | Out-Null }
$split.Panel1.Controls.Add($left)

$left.Controls.Add((New-Ctl Label @{ Text = 'Photos and folders  (drag them here)'; AutoSize = $true; Font = (New-Object System.Drawing.Font 'Segoe UI', 10, ([System.Drawing.FontStyle]::Bold)); Margin = (New-Object System.Windows.Forms.Padding 0, 0, 0, (S 4)) }))
$list = New-Ctl ListBox @{ Dock = 'Fill'; SelectionMode = 'MultiExtended'; HorizontalScrollbar = $true; AllowDrop = $true; IntegralHeight = $false }
$left.Controls.Add($list)

$btns = New-Ctl FlowLayoutPanel @{ AutoSize = $true; Dock = 'Fill'; WrapContents = $true }
$bAddF = New-Ctl Button @{ Text = 'Add photos...'; AutoSize = $true }
$bAddD = New-Ctl Button @{ Text = 'Add folder...'; AutoSize = $true }
$bRem  = New-Ctl Button @{ Text = 'Remove'; AutoSize = $true }
$bClr  = New-Ctl Button @{ Text = 'Clear'; AutoSize = $true }
$btns.Controls.AddRange(@($bAddF, $bAddD, $bRem, $bClr))
$left.Controls.Add($btns)

# options
$grp = New-Ctl GroupBox @{ Text = 'Options'; Dock = 'Fill'; AutoSize = $true; Padding = (New-Object System.Windows.Forms.Padding (S 8)) }
$opt = New-Ctl TableLayoutPanel @{ Dock = 'Fill'; AutoSize = $true; ColumnCount = 3 }
$opt.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle 'AutoSize')) | Out-Null
$opt.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle 'Percent', 100)) | Out-Null
$opt.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle 'AutoSize')) | Out-Null
$grp.Controls.Add($opt)
$left.Controls.Add($grp)

function Add-Row($label, $ctl, $extra) {
    $l = New-Ctl Label @{ Text = $label; AutoSize = $true; Anchor = 'Top, Left'; Margin = (New-Object System.Windows.Forms.Padding 0, (S 6), (S 8), 0) }
    $opt.Controls.Add($l)
    $opt.Controls.Add($ctl)
    if ($extra) { $opt.Controls.Add($extra) } else { $opt.Controls.Add((New-Ctl Label @{ AutoSize = $true })) }
}

$cScale = New-Ctl ComboBox @{ DropDownStyle = 'DropDownList'; Width = (S 160) }
$cScale.Items.AddRange(@('2x', '3x', '4x')); $cScale.SelectedItem = "$($cfg.Scale)x"
Add-Row 'Enlarge' $cScale $null

$cFmt = New-Ctl ComboBox @{ DropDownStyle = 'DropDownList'; Width = (S 160) }
$cFmt.Items.AddRange(@('PNG (best quality)', 'JPG (smaller, keeps photo details)'))
$cFmt.SelectedIndex = if ($cfg.Format -eq 'jpg') { 1 } else { 0 }
$cFmt.Width = (S 240)
Add-Row 'Save as' $cFmt $null

$cModel = New-Ctl ComboBox @{ DropDownStyle = 'DropDownList'; Width = (S 240) }
$cModel.Items.AddRange(@('Photo', 'Drawing / anime / artwork'))
$cModel.SelectedIndex = if ($cfg.Model -eq 'anime') { 1 } else { 0 }
Add-Row 'Image type' $cModel $null

$chkFaces = New-Ctl CheckBox @{ Text = 'Restore faces (old or blurry portraits)'; AutoSize = $true; Checked = [bool]$cfg.Faces; Enabled = $facesOk }
if (-not $facesOk) { $chkFaces.Text += ' - not installed' }
Add-Row 'Faces' $chkFaces $null

$strPanel = New-Ctl FlowLayoutPanel @{ AutoSize = $true; WrapContents = $false; Margin = (New-Object System.Windows.Forms.Padding 0) }
$trk = New-Ctl TrackBar @{ Minimum = 0; Maximum = 100; TickFrequency = 10; SmallChange = 5; LargeChange = 10; Value = [int]$cfg.Strength; Width = (S 200); AutoSize = $false; Height = (S 30) }
$lblStr = New-Ctl Label @{ AutoSize = $true; Margin = (New-Object System.Windows.Forms.Padding 0, (S 6), 0, 0) }
$strPanel.Controls.AddRange(@($trk, $lblStr))
Add-Row 'Face strength' $strPanel $null

function New-SliderRow($label, [int]$value, $check) {
    $p = New-Ctl FlowLayoutPanel @{ AutoSize = $true; WrapContents = $false; Margin = (New-Object System.Windows.Forms.Padding 0) }
    $t = New-Ctl TrackBar @{ Minimum = 0; Maximum = 100; TickFrequency = 10; SmallChange = 5; LargeChange = 10; Value = [math]::Max(0, [math]::Min(100, $value)); Width = (S 200); AutoSize = $false; Height = (S 30) }
    $l = New-Ctl Label @{ AutoSize = $true; Margin = (New-Object System.Windows.Forms.Padding 0, (S 6), 0, 0) }
    if ($check) { $p.Controls.Add($check) }
    $p.Controls.AddRange(@($t, $l))
    Add-Row $label $p $null
    @{ Track = $t; Label = $l }
}
$chkEnh = New-Ctl CheckBox @{ Text = 'On'; AutoSize = $true; Checked = [bool]$cfg.Enhance; Enabled = $postOk; Margin = (New-Object System.Windows.Forms.Padding 0, (S 4), (S 6), 0) }
$rowEnh = New-SliderRow 'Enhance' ([int]$cfg.EnhStrength) $chkEnh
$rowDen = New-SliderRow 'Smoothing' ([int]$cfg.Denoise) $null
$rowTex = New-SliderRow 'Texture' ([int]$cfg.Texture) $null

$chkRec = New-Ctl CheckBox @{ Text = 'Include subfolders'; AutoSize = $true; Checked = [bool]$cfg.Recurse }
$chkForce = New-Ctl CheckBox @{ Text = 'Redo photos already upscaled'; AutoSize = $true; Checked = [bool]$cfg.Force }
$flags = New-Ctl FlowLayoutPanel @{ AutoSize = $true; Margin = (New-Object System.Windows.Forms.Padding 0) }
$flags.Controls.AddRange(@($chkRec, $chkForce))
Add-Row 'Folders' $flags $null

$outPanel = New-Ctl FlowLayoutPanel @{ AutoSize = $true; WrapContents = $true; Margin = (New-Object System.Windows.Forms.Padding 0) }
$rNext = New-Ctl RadioButton @{ Text = 'Next to originals ("upscaled" folder)'; AutoSize = $true; Checked = ($cfg.OutMode -ne 'dir') }
$rDir  = New-Ctl RadioButton @{ Text = 'This folder:'; AutoSize = $true; Checked = ($cfg.OutMode -eq 'dir') }
$tOut  = New-Ctl TextBox @{ Width = (S 190); Text = [string]$cfg.OutDir; BorderStyle = 'FixedSingle' }
$bOut  = New-Ctl Button @{ Text = '...'; Width = (S 32); Height = $tOut.Height + 2 }
$outPanel.Controls.AddRange(@($rNext, $rDir, $tOut, $bOut))
Add-Row 'Save to' $outPanel $null

$chkNotify = New-Ctl CheckBox @{ Text = 'Notify me when a long batch (30 s or more) finishes'; AutoSize = $true; Checked = [bool]$cfg.Notify }
Add-Row 'When done' $chkNotify $null

# run row
$run = New-Ctl TableLayoutPanel @{ Dock = 'Fill'; AutoSize = $true; ColumnCount = 4; Margin = (New-Object System.Windows.Forms.Padding 0, (S 8), 0, 0) }
$bGo     = New-Ctl Button @{ Text = 'Upscale'; Width = (S 140); Height = (S 36); Font = (New-Object System.Drawing.Font 'Segoe UI', 10, ([System.Drawing.FontStyle]::Bold)) }
$bCancel = New-Ctl Button @{ Text = 'Cancel'; Width = (S 90); Height = (S 36); Enabled = $false }
$bOpen   = New-Ctl Button @{ Text = 'Open output folder'; AutoSize = $true; Height = (S 36); Enabled = $false }
$run.Controls.AddRange(@($bGo, $bCancel, $bOpen))
$left.Controls.Add($run)

$statusPanel = New-Ctl TableLayoutPanel @{ Dock = 'Fill'; AutoSize = $true; ColumnCount = 1 }
$prog = New-Ctl ProgressBar @{ Dock = 'Fill'; Height = (S 14); Style = 'Continuous' }
$lblStatus = New-Ctl Label @{ Text = 'Ready.'; AutoSize = $true }
$statusPanel.Controls.AddRange(@($prog, $lblStatus))
$left.Controls.Add($statusPanel)

# ===== right: results, before/after, log =====
$right = New-Ctl TableLayoutPanel @{ Dock = 'Fill'; ColumnCount = 1; RowCount = 5 }
$right.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle 'Percent', 100)) | Out-Null
$right.RowStyles.Add((New-Object System.Windows.Forms.RowStyle 'AutoSize')) | Out-Null
$right.RowStyles.Add((New-Object System.Windows.Forms.RowStyle 'Absolute', (S 110))) | Out-Null
$right.RowStyles.Add((New-Object System.Windows.Forms.RowStyle 'AutoSize')) | Out-Null
$right.RowStyles.Add((New-Object System.Windows.Forms.RowStyle 'Percent', 100)) | Out-Null
$right.RowStyles.Add((New-Object System.Windows.Forms.RowStyle 'Absolute', (S 100))) | Out-Null
$split.Panel2.Controls.Add($right)

$hdr = New-Ctl Label @{ Text = 'Results  (click one to compare; double-click to open)'; AutoSize = $true; Font = (New-Object System.Drawing.Font 'Segoe UI', 10, ([System.Drawing.FontStyle]::Bold)); Margin = (New-Object System.Windows.Forms.Padding 0, 0, 0, (S 4)) }
$right.Controls.Add($hdr, 0, 0)
$results = New-Ctl ListBox @{ Dock = 'Fill'; HorizontalScrollbar = $true; IntegralHeight = $false }
$right.Controls.Add($results, 0, 1)

$zoomBar = New-Ctl FlowLayoutPanel @{ Dock = 'Fill'; AutoSize = $true; WrapContents = $true; Margin = (New-Object System.Windows.Forms.Padding 0, (S 6), 0, (S 2)) }
$bFit = New-Ctl Button @{ Text = 'Fit'; AutoSize = $true }
$b100 = New-Ctl Button @{ Text = '100%'; AutoSize = $true }
$b200 = New-Ctl Button @{ Text = '200%'; AutoSize = $true }
$lblZoom = New-Ctl Label @{ AutoSize = $true; Margin = (New-Object System.Windows.Forms.Padding (S 8), (S 7), 0, 0) }
$zoomBar.Controls.AddRange(@($bFit, $b100, $b200, $lblZoom))
$right.Controls.Add($zoomBar, 0, 2)

$view = New-Object CompareView
$view.Dock = 'Fill'
$right.Controls.Add($view, 0, 3)

$log = New-Ctl TextBox @{ Dock = 'Fill'; Multiline = $true; ReadOnly = $true; ScrollBars = 'Vertical'; Font = (New-Object System.Drawing.Font 'Consolas', 8.5); BackColor = [System.Drawing.SystemColors]::Window }
$right.Controls.Add($log, 0, 4)

$tip = New-Object System.Windows.Forms.ToolTip
$tip.SetToolTip($view, "Drag the divider to compare. Mouse wheel zooms, drag to move around when zoomed, double-click switches Fit / 100%.")
$tip.AutoPopDelay = 6000
$tip.SetToolTip($trk, 'Lower = more natural, keeps more of the original face. Higher = sharper, more "retouched".')
$tip.SetToolTip($chkEnh, 'Improves tone, colour and sharpness after upscaling: eases colour casts, lifts shadows, adds contrast.')
$tip.SetToolTip($rowEnh.Track, 'How strong the enhance pass is. 50% is a normal amount.')
$tip.SetToolTip($rowDen.Track, '100% = the AI''s full smoothing (cleanest). Lower = more natural, less "painted" grass, skin and fabric.')
$tip.SetToolTip($rowTex.Track, 'Adds the original photo''s fine grain back on top. 0% = none.')
$tip.SetToolTip($cScale, '2x and 3x are made by AI-upscaling 4x and shrinking smoothly.')
$tip.SetToolTip($chkForce, 'Without this, photos that already have an upscaled copy are skipped.')

# ---------- behaviour ----------
function Update-Strength { $lblStr.Text = "$($trk.Value)%"; $on = $chkFaces.Checked -and $chkFaces.Enabled; $trk.Enabled = $on; $lblStr.Enabled = $on }
$trk.Add_ValueChanged({ Update-Strength }); $chkFaces.Add_CheckedChanged({ Update-Strength }); Update-Strength
function Update-Post {
    $rowEnh.Label.Text = "$($rowEnh.Track.Value)%"; $rowDen.Label.Text = "$($rowDen.Track.Value)%"; $rowTex.Label.Text = "$($rowTex.Track.Value)%"
    $on = $chkEnh.Checked -and $postOk; $rowEnh.Track.Enabled = $on; $rowEnh.Label.Enabled = $on
    $rowDen.Track.Enabled = $postOk; $rowDen.Label.Enabled = $postOk; $rowTex.Track.Enabled = $postOk; $rowTex.Label.Enabled = $postOk
}
$chkEnh.Add_CheckedChanged({ Update-Post }); foreach ($r in $rowEnh, $rowDen, $rowTex) { $r.Track.Add_ValueChanged({ Update-Post }) }; Update-Post
function Update-Out { $tOut.Enabled = $rDir.Checked; $bOut.Enabled = $rDir.Checked }
$rDir.Add_CheckedChanged({ Update-Out }); Update-Out

function Add-Paths([string[]]$paths) {
    foreach ($p in $paths) {
        $isDir = Test-Path -LiteralPath $p -PathType Container
        if (-not $isDir -and ($imageExt -notcontains [IO.Path]::GetExtension($p).ToLower())) { continue }
        if (-not $list.Items.Contains($p)) { [void]$list.Items.Add($p) }
    }
    $lblStatus.Text = "{0} item(s) ready." -f $list.Items.Count
}
$dragEnter = { param($s, $e) if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = 'Copy' } }
$dragDrop  = { param($s, $e) Add-Paths ([string[]]$e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)) }
foreach ($c in $form, $list) { $c.Add_DragEnter($dragEnter); $c.Add_DragDrop($dragDrop) }

$bAddF.Add_Click({
    $d = New-Ctl OpenFileDialog @{ Multiselect = $true; Title = 'Choose photos'; Filter = 'Images|*.jpg;*.jpeg;*.png;*.webp;*.bmp;*.tif;*.tiff|All files|*.*' }
    if ($d.ShowDialog($form) -eq 'OK') { Add-Paths $d.FileNames }
})
$bAddD.Add_Click({
    $d = New-Ctl FolderBrowserDialog @{ Description = 'Choose a folder of photos' }
    if ($d.ShowDialog($form) -eq 'OK') { Add-Paths @($d.SelectedPath) }
})
$bRem.Add_Click({ @($list.SelectedItems) | ForEach-Object { $list.Items.Remove($_) }; $lblStatus.Text = "{0} item(s) ready." -f $list.Items.Count })
$bClr.Add_Click({ $list.Items.Clear(); $lblStatus.Text = 'Ready.' })
$list.Add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Delete') { $bRem.PerformClick() } })
$bOut.Add_Click({
    $d = New-Ctl FolderBrowserDialog @{ Description = 'Save upscaled photos to' }
    if ($tOut.Text -and (Test-Path $tOut.Text)) { $d.SelectedPath = $tOut.Text }
    if ($d.ShowDialog($form) -eq 'OK') { $tOut.Text = $d.SelectedPath }
})

# results + preview
$script:resultMap = New-Object System.Collections.ArrayList   # @{Source; Output}
function Show-Compare($r) {
    $view.Tag = [IO.Path]::GetFileName($r.Output)
    $view.LoadImages($r.Source, $r.Output)
    $lblZoom.Text = 'Loading...'
}
$view.Add_ViewChanged({
    if ($view.AfterSize.IsEmpty) { $lblZoom.Text = ''; return }
    $b = $view.BeforeSize; $a = $view.AfterSize
    $lblZoom.Text = "{0}%{1}   |   {2} x {3}  ->  {4} x {5}   |   {6}" -f $view.ZoomPercent, $(if ($view.IsFit) { ' (fit)' } else { '' }), $b.Width, $b.Height, $a.Width, $a.Height, $view.Tag
})
$bFit.Add_Click({ $view.ZoomFit() })
$b100.Add_Click({ $view.ZoomTo(1.0) })
$b200.Add_Click({ $view.ZoomTo(2.0) })
$results.Add_SelectedIndexChanged({ if ($results.SelectedIndex -ge 0) { Show-Compare $script:resultMap[$results.SelectedIndex] } })
$results.Add_DoubleClick({ if ($results.SelectedIndex -ge 0) { Start-Process $script:resultMap[$results.SelectedIndex].Output } })
$bOpen.Add_Click({
    if ($script:resultMap.Count) {
        $last = $script:resultMap[$script:resultMap.Count - 1].Output
        Start-Process explorer.exe "/select,`"$last`""
    }
})

# ---------- notification ----------
$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Icon = if ($form.Icon) { $form.Icon } else { [System.Drawing.SystemIcons]::Information }
$notify.Text = 'Photo Upscaler'
$showWindow = {
    if ($form.WindowState -eq 'Minimized') { $form.WindowState = 'Normal' }
    $form.Activate(); $notify.Visible = $false
}
$notify.Add_BalloonTipClicked($showWindow)
$notify.Add_Click($showWindow)
$notify.Add_BalloonTipClosed({ $notify.Visible = $false })
function Show-Notification([string]$text) {
    $notify.Visible = $true
    $notify.ShowBalloonTip(10000, 'Photo Upscaler', $text, [System.Windows.Forms.ToolTipIcon]::Info)
}

# ---------- running the upscaler ----------
$script:proc = $null
$script:readers = @()
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 300

function Save-Settings {
    $cfg.Scale = [int]$cScale.SelectedItem.ToString().TrimEnd('x')
    $cfg.Format = if ($cFmt.SelectedIndex -eq 1) { 'jpg' } else { 'png' }
    $cfg.Model = if ($cModel.SelectedIndex -eq 1) { 'anime' } else { 'photo' }
    $cfg.Faces = $chkFaces.Checked; $cfg.Strength = $trk.Value
    $cfg.Enhance = $chkEnh.Checked; $cfg.EnhStrength = $rowEnh.Track.Value; $cfg.Denoise = $rowDen.Track.Value; $cfg.Texture = $rowTex.Track.Value
    $cfg.Recurse = $chkRec.Checked; $cfg.Force = $chkForce.Checked
    $cfg.OutMode = if ($rDir.Checked) { 'dir' } else { 'next' }; $cfg.OutDir = $tOut.Text
    $cfg.Notify = $chkNotify.Checked
    try { $cfg | ConvertTo-Json | Set-Content $settingsF -Encoding UTF8 } catch { }
}

function Set-Running([bool]$on) {
    $bGo.Enabled = -not $on; $bCancel.Enabled = $on
    foreach ($c in $bAddF, $bAddD, $bRem, $bClr, $grp) { $c.Enabled = -not $on }
    $form.UseWaitCursor = $false
}

function New-Tail($path) {
    $fs = New-Object IO.FileStream $path, 'Open', 'Read', 'ReadWrite'
    @{ Stream = $fs; Reader = (New-Object IO.StreamReader $fs, ([Text.Encoding]::Default)); Partial = '' }
}

function Read-Tails {
    foreach ($t in $script:readers) {
        $chunk = $t.Reader.ReadToEnd()
        if (-not $chunk) { continue }
        $text = $t.Partial + $chunk
        $lines = $text -split "`r?`n"
        $t.Partial = $lines[-1]
        if ($lines.Count -gt 1) { foreach ($ln in $lines[0..($lines.Count - 2)]) { Handle-Line $ln } }
    }
    # results file
    if ($script:resultFile -and (Test-Path $script:resultFile)) {
        $all = @(Get-Content -LiteralPath $script:resultFile -Encoding UTF8)
        for ($i = $script:resultsSeen; $i -lt $all.Count; $i++) {
            $p = $all[$i] -split "`t"
            if ($p.Count -lt 2) { continue }
            [void]$script:resultMap.Add(@{ Source = $p[0]; Output = $p[1] })
            [void]$results.Items.Add(("{0}   ->   {1}" -f [IO.Path]::GetFileName($p[0]), $p[1]))
            $prog.Style = 'Continuous'
            if ($script:total) { $prog.Value = [math]::Min(100, [int](100 * $script:resultMap.Count / $script:total)) }
            $lblStatus.Text = "Saving... {0}/{1}" -f $script:resultMap.Count, $script:total
            if ($results.Items.Count -eq 1) { $results.SelectedIndex = 0 }
        }
        $script:resultsSeen = $all.Count
    }
}

function Handle-Line([string]$ln) {
    $t = $ln.Trim()
    if (-not $t) { return }
    if ($t -match '^\d+(\.\d+)?%$') {
        # Real-ESRGAN tile progress: show a heartbeat but don't spam the log
        $lblStatus.Text = "Upscaling with AI... ($t of current image)"
        return
    }
    if ($t -match '^\[\d+ ' -or $t -match '^\[ WARN') { return }
    if ($t -match '^Upscaling (\d+) image') { $script:total = [int]$Matches[1]; $prog.Style = 'Marquee'; $lblStatus.Text = $t }
    elseif ($t -match '^Face restore:') { $lblStatus.Text = 'Restoring faces...' }
    elseif ($t -match '^Skipping (\d+)') { }
    $log.AppendText($t + "`r`n")
}

function Stop-Tails { foreach ($t in $script:readers) { try { $t.Reader.Dispose() } catch { } }; $script:readers = @() }

$timer.Add_Tick({
    try { Read-Tails } catch { }
    if ($script:proc -and $script:proc.HasExited) {
        $timer.Stop()
        try { Read-Tails } catch { }
        foreach ($t in $script:readers) { if ($t.Partial) { Handle-Line $t.Partial } }
        Stop-Tails
        $prog.Style = 'Continuous'
        $n = $script:resultMap.Count - $script:startCount
        if ($script:cancelled) { $lblStatus.Text = "Cancelled. $n photo(s) finished before stopping."; $prog.Value = 0 }
        elseif ($n -gt 0) { $prog.Value = 100; $lblStatus.Text = "Done: $n photo(s) upscaled." }
        else { $prog.Value = 0; $lblStatus.Text = 'Finished - nothing new to upscale (see log).' }
        $bOpen.Enabled = $script:resultMap.Count -gt 0
        Remove-Item $script:workDir -Recurse -Force -ErrorAction SilentlyContinue
        $script:proc = $null
        Set-Running $false
        if ($chkNotify.Checked -and -not $script:cancelled -and $script:clock.Elapsed.TotalSeconds -ge 30) {
            Show-Notification ("{0}  Took {1:mm\:ss}." -f $lblStatus.Text, $script:clock.Elapsed)
        } else {
            [System.Media.SystemSounds]::Asterisk.Play()
        }
    }
})

$bGo.Add_Click({
    if ($list.Items.Count -eq 0) { [void][System.Windows.Forms.MessageBox]::Show($form, 'Add some photos or folders first (drag them onto the window).', 'Photo Upscaler'); return }
    if ($rDir.Checked -and -not $tOut.Text.Trim()) { [void][System.Windows.Forms.MessageBox]::Show($form, 'Choose the folder to save to, or pick "Next to originals".', 'Photo Upscaler'); return }
    Save-Settings

    $script:workDir = Join-Path $env:TEMP ('PhotoUpscalerGui-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $script:workDir | Out-Null
    $listF = Join-Path $script:workDir 'list.txt'
    [IO.File]::WriteAllLines($listF, [string[]]@($list.Items), (New-Object Text.UTF8Encoding $false))
    $script:resultFile = Join-Path $script:workDir 'results.tsv'
    $outF = Join-Path $script:workDir 'out.log'; $errF = Join-Path $script:workDir 'err.log'
    New-Item -ItemType File $outF, $errF | Out-Null

    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$upscale`"", '-ListFile', "`"$listF`"", '-ResultFile', "`"$($script:resultFile)`"",
           '-Scale', $cfg.Scale, '-Format', $cfg.Format, '-Model', $cfg.Model)
    if ($cfg.Faces -and $facesOk) { $a += '-Faces'; $a += '-FaceStrength'; $a += ($cfg.Strength / 100.0).ToString([Globalization.CultureInfo]::InvariantCulture) }
    if ($postOk) {
        $inv = [Globalization.CultureInfo]::InvariantCulture
        if ($cfg.Enhance) { $a += '-Enhance'; $a += '-EnhanceStrength'; $a += ($cfg.EnhStrength / 100.0).ToString($inv) }
        if ($cfg.Denoise -lt 100) { $a += '-Denoise'; $a += ($cfg.Denoise / 100.0).ToString($inv) }
        if ($cfg.Texture -gt 0) { $a += '-Texture'; $a += ($cfg.Texture / 100.0).ToString($inv) }
    }
    if (-not $cfg.Recurse) { $a += '-NoRecurse' }
    if ($cfg.Force) { $a += '-Force' }
    if ($cfg.OutMode -eq 'dir') { $a += '-Output'; $a += "`"$($cfg.OutDir)`"" }

    $log.AppendText(("---- {0} ----`r`n" -f (Get-Date -Format 'HH:mm:ss')))
    $script:total = 0; $script:resultsSeen = 0; $script:cancelled = $false; $script:startCount = $script:resultMap.Count
    $prog.Style = 'Marquee'; $prog.Value = 0; $lblStatus.Text = 'Starting...'
    $script:proc = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $a `
        -RedirectStandardOutput $outF -RedirectStandardError $errF -WindowStyle Hidden -PassThru
    $script:readers = @((New-Tail $outF), (New-Tail $errF))
    Set-Running $true
    $notify.Visible = $false
    $script:clock = [Diagnostics.Stopwatch]::StartNew()
    $timer.Start()
})

$bCancel.Add_Click({
    if ($script:proc -and -not $script:proc.HasExited) {
        $script:cancelled = $true
        $lblStatus.Text = 'Cancelling...'
        & taskkill.exe /T /F /PID $script:proc.Id | Out-Null
    }
})

$form.Add_FormClosing({
    param($s, $e)
    if ($script:proc -and -not $script:proc.HasExited) {
        $r = [System.Windows.Forms.MessageBox]::Show($form, 'Upscaling is still running. Stop it and close?', 'Photo Upscaler', 'YesNo', 'Question')
        if ($r -ne 'Yes') { $e.Cancel = $true; return }
        & taskkill.exe /T /F /PID $script:proc.Id | Out-Null
    }
    Save-Settings
})

$form.Add_Shown({ $split.SplitterDistance = [int]($split.Width * 0.46) })

# files passed on the command line (e.g. dropped onto the shortcut)
if ($args) { Add-Paths $args }

[void]$form.ShowDialog()
$notify.Dispose()
$view.Dispose()
