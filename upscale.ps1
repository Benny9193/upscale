<#
.SYNOPSIS
  Local AI photo upscaler (Real-ESRGAN + optional GFPGAN face restore). Runs on your own GPU;
  nothing leaves this PC.

.EXAMPLE
  .\upscale.ps1 C:\Photos                       # every image in C:\Photos and its subfolders, 4x PNG
  .\upscale.ps1 C:\Photos\img.jpg -Scale 2 -Format jpg
  .\upscale.ps1 C:\Photos\old -Faces            # also restore faces (old / blurry portraits)
  .\upscale.ps1 a.png b.png -Model anime -Output D:\Upscaled
  .\upscale.ps1 C:\Photos\game.jpg -Enhance     # also fix tone, colour and sharpness
  .\upscale.ps1 C:\Photos\game.jpg -Denoise 0.6 -Texture 0.3   # less smoothing, some grain back

  Or drag files / folders onto upscale.bat, use right-click > "Upscale with AI", or Send to.

.NOTES
  - Output goes to an "upscaled" folder next to each source image (or under -Output, mirroring
    subfolders). Existing "upscaled" folders are never re-processed.
  - Images whose output already exists are skipped; use -Force to redo them.
  - Scale 2 and 3 = AI 4x, then high-quality bicubic downsize (looks better than a native 2x model).
  - Photo details (date taken, camera, GPS, ...) are copied from JPEG/PNG/WebP sources, the file
    dates are copied too, and rotated phone photos are turned upright.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]]$Path,

    # Text file with one path per line (used by the right-click menu for big selections)
    [string]$ListFile,

    [ValidateSet(2, 3, 4)]
    [int]$Scale = 4,

    # photo = realesrgan-x4plus (real photos), anime = realesrgan-x4plus-anime (drawings/art)
    [ValidateSet('photo', 'anime')]
    [string]$Model = 'photo',

    [ValidateSet('png', 'jpg')]
    [string]$Format = 'png',

    [ValidateRange(1, 100)]
    [int]$JpgQuality = 95,

    # Restore faces with GFPGAN after upscaling
    [switch]$Faces,

    # 0..1: how much of the restored face to use (lower = more natural, keeps more of the original)
    [ValidateRange(0.0, 1.0)]
    [double]$FaceStrength = 0.8,

    # 0..1: how much of the AI's smoothing to keep. 1 = full (cleanest). Lower = more natural and
    # less "painted": brightness detail from a lightly cleaned plain upscale is mixed back in.
    [ValidateRange(0.0, 1.0)]
    [double]$Denoise = 1.0,

    # 0..1: add the original's fine grain back on top (brightness only, no colour noise). 0 = none.
    [ValidateRange(0.0, 1.0)]
    [double]$Texture = 0.0,

    # Tone / colour / sharpness pass: eases colour casts, lifts shadows, adds contrast and sharpening
    [switch]$Enhance,

    # 0..1: how strong the -Enhance pass is (0.5 = normal)
    [ValidateRange(0.0, 1.0)]
    [double]$EnhanceStrength = 0.5,

    # Output folder. Default: "<source folder>\upscaled"
    [string]$Output,

    # Only images directly inside dropped folders, not their subfolders
    [switch]$NoRecurse,

    # Redo images whose output already exists
    [switch]$Force,

    # Wait for Enter before closing (used by the launchers so you can read the result)
    [switch]$Pause,

    # For the GUI: append "source<TAB>output" lines here as images finish
    [string]$ResultFile,

    # Vulkan GPU index. -1 = auto (prefers the NVIDIA GPU; detected once and saved in gpu.txt)
    [int]$Gpu = -1,

    # Tile size in pixels. 0 = let the tool choose. Smaller tiles (e.g. 128) use less GPU memory;
    # images that come out blank are retried with small tiles automatically.
    [ValidateRange(0, 2048)]
    [int]$Tile = 0
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$root      = $PSScriptRoot
$exe       = Join-Path $root 'realesrgan\realesrgan-ncnn-vulkan.exe'
$gpuFile   = Join-Path $root 'gpu.txt'
$facePy    = Join-Path $root 'faces\.venv\Scripts\python.exe'
$faceScript= Join-Path $root 'faces\restore_faces.py'
$postScript= Join-Path $root 'post\postprocess.py'      # runs on the same Python as face restore
$modelName = @{ photo = 'realesrgan-x4plus'; anime = 'realesrgan-x4plus-anime' }[$Model]
$imageExt  = '.jpg', '.jpeg', '.png', '.webp', '.bmp', '.tif', '.tiff'

# ---------- EXIF helpers (raw EXIF block transplant: JPEG/PNG/WebP in, JPEG/PNG out) ----------
if (-not ('PhotoMeta' -as [type])) {
Add-Type -TypeDefinition @'
using System; using System.IO; using System.Text;
public static class PhotoMeta {
    static void ReadFull(Stream s, byte[] b, int n) { int o = 0; while (o < n) { int r = s.Read(b, o, n - o); if (r <= 0) throw new EndOfStreamException(); o += r; } }
    static byte[] Bytes(Stream s, int n) { byte[] b = new byte[n]; ReadFull(s, b, n); return b; }
    static int BE16(Stream s) { byte[] b = Bytes(s, 2); return (b[0] << 8) | b[1]; }
    static long BE32(Stream s) { byte[] b = Bytes(s, 4); return ((long)b[0] << 24) | ((long)b[1] << 16) | ((long)b[2] << 8) | b[3]; }
    static long LE32(Stream s) { byte[] b = Bytes(s, 4); return (long)b[0] | ((long)b[1] << 8) | ((long)b[2] << 16) | ((long)b[3] << 24); }
    static bool IsExifHdr(byte[] d) { return d.Length > 6 && d[0] == 'E' && d[1] == 'x' && d[2] == 'i' && d[3] == 'f' && d[4] == 0 && d[5] == 0; }
    static byte[] Skip6(byte[] d) { byte[] t = new byte[d.Length - 6]; Buffer.BlockCopy(d, 6, t, 0, t.Length); return t; }

    // Returns the raw TIFF-format EXIF block of a JPEG, PNG or WebP file, or null.
    public static byte[] ReadExif(string path) {
        try {
            using (var s = File.OpenRead(path)) {
                byte[] h = Bytes(s, 12);
                if (h[0] == 0xFF && h[1] == 0xD8) {
                    s.Position = 2;
                    while (true) {
                        if (s.ReadByte() != 0xFF) return null;
                        int t = s.ReadByte(); while (t == 0xFF) t = s.ReadByte();
                        if (t < 0 || t == 0xDA || t == 0xD9) return null;
                        if (t == 0x01 || (t >= 0xD0 && t <= 0xD7)) continue;
                        int len = BE16(s); if (len < 2) return null;
                        byte[] d = Bytes(s, len - 2);
                        if (t == 0xE1 && IsExifHdr(d)) return Skip6(d);
                    }
                }
                if (h[0] == 0x89 && h[1] == 'P' && h[2] == 'N' && h[3] == 'G') {
                    s.Position = 8;
                    while (s.Position + 12 <= s.Length) {
                        long len = BE32(s); string type = Encoding.ASCII.GetString(Bytes(s, 4));
                        if (type == "eXIf") return Bytes(s, (int)len);
                        if (type == "IEND") return null;
                        s.Position += len + 4;
                    }
                    return null;
                }
                if (Encoding.ASCII.GetString(h, 0, 4) == "RIFF" && Encoding.ASCII.GetString(h, 8, 4) == "WEBP") {
                    while (s.Position + 8 <= s.Length) {
                        string cc = Encoding.ASCII.GetString(Bytes(s, 4)); long len = LE32(s);
                        if (cc == "EXIF") { byte[] d = Bytes(s, (int)len); return IsExifHdr(d) ? Skip6(d) : d; }
                        s.Position += len + (len & 1);
                    }
                }
            }
        } catch { }
        return null;
    }

    // ---- TIFF/EXIF tag access ----
    static bool Valid(byte[] t) { return t != null && t.Length >= 8 && ((t[0] == 'I' && t[1] == 'I') || (t[0] == 'M' && t[1] == 'M')); }
    static bool LE(byte[] t) { return t[0] == 'I'; }
    static int U16(byte[] t, long o) { return LE(t) ? t[o] | (t[o + 1] << 8) : (t[o] << 8) | t[o + 1]; }
    static long U32(byte[] t, long o) { return LE(t) ? ((long)t[o] | ((long)t[o + 1] << 8) | ((long)t[o + 2] << 16) | ((long)t[o + 3] << 24)) : (((long)t[o] << 24) | ((long)t[o + 1] << 16) | ((long)t[o + 2] << 8) | (long)t[o + 3]); }
    static void W16(byte[] t, long o, int v) { if (LE(t)) { t[o] = (byte)v; t[o + 1] = (byte)(v >> 8); } else { t[o] = (byte)(v >> 8); t[o + 1] = (byte)v; } }
    static void W32(byte[] t, long o, long v) { if (LE(t)) { t[o] = (byte)v; t[o + 1] = (byte)(v >> 8); t[o + 2] = (byte)(v >> 16); t[o + 3] = (byte)(v >> 24); } else { t[o] = (byte)(v >> 24); t[o + 1] = (byte)(v >> 16); t[o + 2] = (byte)(v >> 8); t[o + 3] = (byte)v; } }
    static long Entry(byte[] t, long ifd, int tag) {
        if (ifd < 8 || ifd + 2 > t.Length) return -1;
        int n = U16(t, ifd);
        for (int i = 0; i < n; i++) { long e = ifd + 2 + i * 12; if (e + 12 > t.Length) return -1; if (U16(t, e) == tag) return e; }
        return -1;
    }
    public static int GetOrientation(byte[] t) {
        if (!Valid(t)) return 1;
        long e = Entry(t, U32(t, 4), 0x0112); if (e < 0) return 1;
        int v = U16(t, e + 8); return (v >= 1 && v <= 8) ? v : 1;
    }
    static void SetDim(byte[] t, long ifd, int tag, int v) {
        long e = Entry(t, ifd, tag); if (e < 0) return;
        int type = U16(t, e + 2);
        if (type == 3) W16(t, e + 8, Math.Min(v, 65535)); else if (type == 4) W32(t, e + 8, v);
    }
    // Copy of the EXIF block with Orientation = 1 (pixels are already upright) and new pixel size.
    public static byte[] Prepare(byte[] src, int w, int h) {
        if (!Valid(src)) return null;
        byte[] t = (byte[])src.Clone();
        try {
            long ifd0 = U32(t, 4);
            long e = Entry(t, ifd0, 0x0112); if (e >= 0 && U16(t, e + 2) == 3) W16(t, e + 8, 1);
            long ex = Entry(t, ifd0, 0x8769);
            if (ex >= 0) { long sub = U32(t, ex + 8); SetDim(t, sub, 0xA002, w); SetDim(t, sub, 0xA003, h); }
        } catch { }
        return t;
    }

    public static int[] PngSize(string path) {
        using (var s = File.OpenRead(path)) { s.Position = 16; return new int[] { (int)BE32(s), (int)BE32(s) }; }
    }

    static uint[] crcTable;
    static uint Crc(byte[] a, byte[] b) {
        if (crcTable == null) { crcTable = new uint[256]; for (uint n = 0; n < 256; n++) { uint c = n; for (int k = 0; k < 8; k++) c = (c & 1) != 0 ? 0xEDB88320u ^ (c >> 1) : c >> 1; crcTable[n] = c; } }
        uint crc = 0xFFFFFFFFu;
        foreach (byte x in a) crc = crcTable[(crc ^ x) & 0xFF] ^ (crc >> 8);
        foreach (byte x in b) crc = crcTable[(crc ^ x) & 0xFF] ^ (crc >> 8);
        return crc ^ 0xFFFFFFFFu;
    }
    static void PutBE(Stream s, long v, int n) { for (int i = n - 1; i >= 0; i--) s.WriteByte((byte)(v >> (8 * i))); }

    // Inserts the EXIF block into a JPEG (APP1) or PNG (eXIf chunk). Returns null on success, else why not.
    public static string WriteExif(string path, byte[] tiff) {
        if (tiff == null || tiff.Length == 0) return "no EXIF";
        string tmp = path + ".exiftmp";
        using (var src = File.OpenRead(path)) using (var dst = File.Create(tmp)) {
            byte[] h = Bytes(src, 8);
            if (h[0] == 0xFF && h[1] == 0xD8) {
                if (tiff.Length + 8 > 65535) { dst.Close(); File.Delete(tmp); return "EXIF block too large for JPEG"; }
                dst.WriteByte(0xFF); dst.WriteByte(0xD8);
                src.Position = 2;
                if (h[2] == 0xFF && h[3] == 0xE0) { int len = (h[4] << 8) | h[5]; byte[] app0 = Bytes(src, len + 2); dst.Write(app0, 0, app0.Length); }
                dst.WriteByte(0xFF); dst.WriteByte(0xE1); PutBE(dst, tiff.Length + 8, 2);
                byte[] hdr = Encoding.ASCII.GetBytes("Exif\0\0"); dst.Write(hdr, 0, 6); dst.Write(tiff, 0, tiff.Length);
            } else if (h[0] == 0x89 && h[1] == 'P') {
                dst.Write(h, 0, 8);
                byte[] ihdr = Bytes(src, 25); dst.Write(ihdr, 0, 25);
                byte[] type = Encoding.ASCII.GetBytes("eXIf");
                PutBE(dst, tiff.Length, 4); dst.Write(type, 0, 4); dst.Write(tiff, 0, tiff.Length); PutBE(dst, Crc(type, tiff), 4);
            } else { dst.Close(); File.Delete(tmp); return "unsupported output format"; }
            src.CopyTo(dst);
        }
        File.Delete(path); File.Move(tmp, path);
        return null;
    }
}
'@
}

$rotateFor = @{
    2 = 'RotateNoneFlipX'; 3 = 'Rotate180FlipNone'; 4 = 'Rotate180FlipX'; 5 = 'Rotate90FlipX'
    6 = 'Rotate90FlipNone'; 7 = 'Rotate270FlipX'; 8 = 'Rotate270FlipNone'
}

# ---------- GPU selection ----------
function Find-PreferredGpu {
    if (Test-Path $gpuFile) {
        $saved = (Get-Content $gpuFile -Raw).Trim()
        if ($saved -match '^\d+$') { return [int]$saved }
    }
    # Probe: run a tiny upscale and read the GPU list the tool prints.
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("esr_probe_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $tmp | Out-Null
    try {
        $bmp = New-Object System.Drawing.Bitmap 8, 8
        $bmp.Save((Join-Path $tmp 'p.png'), [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
        $psi = New-Object System.Diagnostics.ProcessStartInfo $exe
        $psi.Arguments = "-i `"$tmp\p.png`" -o `"$tmp\o.png`" -n $modelName -g 0"
        $psi.UseShellExecute = $false; $psi.RedirectStandardError = $true; $psi.RedirectStandardOutput = $true
        $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        $err = $p.StandardError.ReadToEnd(); $null = $p.StandardOutput.ReadToEnd(); $p.WaitForExit()
        $gpus = @{}
        foreach ($m in [regex]::Matches($err, '^\[(\d+) ([^\]]+)\]', 'Multiline')) { $gpus[[int]$m.Groups[1].Value] = $m.Groups[2].Value }
        $pick = ($gpus.GetEnumerator() | Where-Object { $_.Value -match 'NVIDIA|GeForce|RTX|Radeon' } | Sort-Object Name | Select-Object -First 1)
        $idx = if ($pick) { $pick.Name } else { 0 }
        Set-Content -Path $gpuFile -Value $idx -Encoding ascii
        Write-Host ("GPUs found: " + (($gpus.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ', '))
        return [int]$idx
    } finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

# Brightest colour channel (0..255) of an image, sampled on a 16x16 thumbnail. -1 = unreadable.
function Get-PeakLevel([string]$file) {
    try { $img = [System.Drawing.Image]::FromFile($file) } catch { return -1 }
    try {
        $thumb = New-Object System.Drawing.Bitmap 16, 16
        $g = [System.Drawing.Graphics]::FromImage($thumb)
        $g.DrawImage($img, 0, 0, 16, 16); $g.Dispose()
        $peak = 0
        for ($y = 0; $y -lt 16; $y++) { for ($x = 0; $x -lt 16; $x++) {
            $c = $thumb.GetPixel($x, $y)
            $peak = [math]::Max($peak, [math]::Max($c.R, [math]::Max($c.G, $c.B)))
        } }
        $thumb.Dispose()
        return $peak
    } finally { $img.Dispose() }
}

# True when the upscale is missing, or black although its source is not (GPU dropped out mid-run).
function Test-BadUpscale([string]$raw, [string]$staged) {
    if (-not (Test-Path -LiteralPath $raw)) { return $true }
    if ((Get-PeakLevel $raw) -gt 4) { return $false }
    $srcPeak = if ($staged) { Get-PeakLevel $staged } else { -1 }
    return ($srcPeak -lt 0 -or $srcPeak -gt 16)      # unreadable source (WebP): assume it wasn't black
}

function Invoke-Upscale {
    if ($ListFile) {
        $script:Path = @($Path) + @(Get-Content -LiteralPath $ListFile -Encoding UTF8 | Where-Object { $_.Trim() })
        # the right-click launcher's temporary list is single-use
        if ((Split-Path $ListFile -Leaf) -like 'PhotoUpscaler-list-*.txt') { Remove-Item -LiteralPath $ListFile -Force -ErrorAction SilentlyContinue }
    }
    if (-not $Path) { throw 'No files or folders given.' }
    if (-not (Test-Path $exe)) { throw "Real-ESRGAN not found at $exe" }
    if ($Gpu -lt 0) { $script:Gpu = Find-PreferredGpu }
    $outRoot = if ($Output) { [IO.Path]::GetFullPath($Output) } else { $null }
    $suffix  = "_x$Scale" + $(if ($Faces) { '_faces' } else { '' }) + $(if ($Enhance) { '_enhanced' } else { '' })

    # ---------- Collect input images ----------
    $jobs = New-Object System.Collections.Generic.List[object]
    $taken = @{}
    $count = @{ skipped = 0 }
    function Add-Job($file, $destDir) {
        $name = $file.BaseName + $suffix + '.' + $Format
        $final = Join-Path $destDir $name
        if ($taken.ContainsKey($final.ToLower())) {          # e.g. photo.jpg + photo.png in one folder
            $final = Join-Path $destDir ($file.BaseName + '_' + $file.Extension.TrimStart('.') + $suffix + '.' + $Format)
        }
        $taken[$final.ToLower()] = $true
        if ((Test-Path -LiteralPath $final) -and -not $Force) { $count.skipped++; return }
        $jobs.Add([pscustomobject]@{ Source = $file; DestDir = $destDir; Final = $final; Stem = ('{0:D5}' -f ($jobs.Count + 1)); Exif = $null })
    }

    foreach ($p in $Path) {
        $p = $p.Trim().Trim('"')
        if (-not $p) { continue }
        if (Test-Path -LiteralPath $p -PathType Container) {
            $dirRoot = (Get-Item -LiteralPath $p).FullName.TrimEnd('\')
            $found = Get-ChildItem -LiteralPath $dirRoot -File -Recurse:(-not $NoRecurse) -ErrorAction SilentlyContinue |
                Where-Object { $imageExt -contains $_.Extension.ToLower() } | Sort-Object FullName
            foreach ($f in $found) {
                $rel = $f.DirectoryName.Substring($dirRoot.Length).TrimStart('\')
                if (($rel -split '\\') -contains 'upscaled') { continue }                 # our own output
                if ($outRoot -and $f.FullName.StartsWith($outRoot + '\', 'OrdinalIgnoreCase')) { continue }
                $dest = if ($outRoot) { Join-Path (Join-Path $outRoot (Split-Path $dirRoot -Leaf)) $rel } else { Join-Path $f.DirectoryName 'upscaled' }
                Add-Job $f $dest
            }
        } elseif (Test-Path -LiteralPath $p -PathType Leaf) {
            $f = Get-Item -LiteralPath $p
            if ($imageExt -contains $f.Extension.ToLower()) {
                Add-Job $f $(if ($outRoot) { $outRoot } else { Join-Path $f.DirectoryName 'upscaled' })
            } else { Write-Warning "Skipping non-image: $p" }
        } else { Write-Warning "Not found: $p" }
    }
    if ($count.skipped) { Write-Host "Skipping $($count.skipped) image(s) already upscaled (use -Force to redo)." -ForegroundColor DarkYellow }
    if ($jobs.Count -eq 0) { Write-Host 'Nothing to do.'; return }

    $useFaces = $false
    if ($Faces) {
        if ((Test-Path $facePy) -and (Test-Path $faceScript)) { $useFaces = $true }
        else { Write-Warning "Face restore isn't installed (missing $facePy); upscaling without it." }
    }

    # ---------- Stage inputs (model loads once for the whole batch) ----------
    $work  = Join-Path ([IO.Path]::GetTempPath()) ("esr_" + [guid]::NewGuid().ToString('N'))
    $inDir = Join-Path $work 'in'; $outDir = Join-Path $work 'out'
    New-Item -ItemType Directory $inDir, $outDir | Out-Null
    try {
        foreach ($j in $jobs) {
            $ext = $j.Source.Extension.ToLower()
            $j.Exif = [PhotoMeta]::ReadExif($j.Source.FullName)
            $orient = [PhotoMeta]::GetOrientation($j.Exif)
            $needsGdi = ('.tif', '.tiff', '.bmp' -contains $ext) -or ($orient -ne 1 -and $ext -ne '.webp')
            if ($needsGdi) {
                # TIFF/BMP aren't read by the AI tool; rotated photos are turned upright first.
                $img = [System.Drawing.Image]::FromFile($j.Source.FullName)
                try {
                    if ($orient -ne 1) { $img.RotateFlip([Enum]::Parse([System.Drawing.RotateFlipType], $rotateFor[$orient])) }
                    $img.Save((Join-Path $inDir "$($j.Stem).png"), [System.Drawing.Imaging.ImageFormat]::Png)
                } finally { $img.Dispose() }
            } else {
                Copy-Item -LiteralPath $j.Source.FullName -Destination (Join-Path $inDir ($j.Stem + $ext))
            }
        }

        $sw = [Diagnostics.Stopwatch]::StartNew()
        Write-Host ("Upscaling {0} image(s) x{1} with {2} on GPU {3}{4}..." -f $jobs.Count, $Scale, $modelName, $Gpu, $(if ($useFaces) { ' + face restore' } else { '' })) -ForegroundColor Cyan
        & $exe -i $inDir -o $outDir -n $modelName -s 4 -g $Gpu -f png -t $Tile -j 1:2:2
        if ($LASTEXITCODE -ne 0) { Write-Warning "Real-ESRGAN exited with code $LASTEXITCODE" }

        # ---------- Catch blank / missing results; retry them once with small tiles ----------
        $retryTile = 128
        $bad = @(foreach ($j in $jobs) {
            $staged = Get-ChildItem -LiteralPath $inDir -Filter "$($j.Stem).*" | Select-Object -First 1
            if (Test-BadUpscale (Join-Path $outDir "$($j.Stem).png") $(if ($staged) { $staged.FullName })) {
                [pscustomobject]@{ Job = $j; Staged = $staged }
            }
        })
        if ($bad.Count -and ($Tile -eq 0 -or $Tile -gt $retryTile)) {
            Write-Warning "$($bad.Count) image(s) came out blank or missing (GPU error). Retrying with ${retryTile}px tiles..."
            $in2 = Join-Path $work 'in2'; $out2 = Join-Path $work 'out2'
            New-Item -ItemType Directory $in2, $out2 | Out-Null
            foreach ($b in $bad) { if ($b.Staged) { Copy-Item -LiteralPath $b.Staged.FullName -Destination $in2 } }
            & $exe -i $in2 -o $out2 -n $modelName -s 4 -g $Gpu -f png -t $retryTile -j 1:2:2
            foreach ($b in $bad) {
                $redo = Join-Path $out2 "$($b.Job.Stem).png"
                if (Test-Path $redo) { Move-Item -LiteralPath $redo -Destination (Join-Path $outDir "$($b.Job.Stem).png") -Force }
            }
            $bad = @($bad | Where-Object { Test-BadUpscale (Join-Path $outDir "$($_.Job.Stem).png") $(if ($_.Staged) { $_.Staged.FullName }) })
        }
        foreach ($b in $bad) {          # still bad: drop it so it is reported as failed, not saved as a black image
            Remove-Item -LiteralPath (Join-Path $outDir "$($b.Job.Stem).png") -Force -ErrorAction SilentlyContinue
        }

        # ---------- Face restoration ----------
        if ($useFaces) {
            $lines = foreach ($j in $jobs) {
                $raw = Join-Path $outDir "$($j.Stem).png"
                $staged = Get-ChildItem -LiteralPath $inDir -Filter "$($j.Stem).*" | Select-Object -First 1
                if ((Test-Path $raw) -and $staged) { "$($staged.FullName)`t$raw" }
            }
            $listPath = Join-Path $work 'faces.tsv'
            [IO.File]::WriteAllLines($listPath, [string[]]$lines, (New-Object System.Text.UTF8Encoding $false))
            & $facePy $faceScript --list $listPath --strength $FaceStrength.ToString([Globalization.CultureInfo]::InvariantCulture)
            if ($LASTEXITCODE -ne 0) { Write-Warning "Face restore exited with code $LASTEXITCODE; keeping plain upscales." }
        }

        # ---------- Finishing pass: denoise strength, texture, enhance ----------
        $enh = if ($Enhance) { $EnhanceStrength } else { 0.0 }
        if ($Denoise -lt 1 -or $Texture -gt 0 -or $enh -gt 0) {
            if ((Test-Path $facePy) -and (Test-Path $postScript)) {
                $lines = foreach ($j in $jobs) {
                    $raw = Join-Path $outDir "$($j.Stem).png"
                    $staged = Get-ChildItem -LiteralPath $inDir -Filter "$($j.Stem).*" | Select-Object -First 1
                    if ((Test-Path $raw) -and $staged) { "$($staged.FullName)`t$raw" }
                }
                if ($lines) {
                    Write-Host 'Finishing (denoise / texture / enhance)...' -ForegroundColor Cyan
                    $listPath = Join-Path $work 'post.tsv'
                    [IO.File]::WriteAllLines($listPath, [string[]]@($lines), (New-Object System.Text.UTF8Encoding $false))
                    $inv = [Globalization.CultureInfo]::InvariantCulture
                    & $facePy $postScript --list $listPath --denoise $Denoise.ToString($inv) --texture $Texture.ToString($inv) --enhance $enh.ToString($inv)
                    if ($LASTEXITCODE -ne 0) { Write-Warning 'Finishing pass failed for some images; those keep the plain upscale.' }
                }
            } else { Write-Warning "Denoise / texture / enhance need the Python tools (missing $facePy); saving plain upscales. Run setup.ps1 to install them." }
        }

        # ---------- Resize / convert, copy photo details, move to final location ----------
        $jpgCodec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
        $ok = 0
        foreach ($j in $jobs) {
            $raw = Join-Path $outDir ($j.Stem + '.png')
            if (-not (Test-Path $raw)) { Write-Warning "Failed: $($j.Source.FullName)"; continue }
            New-Item -ItemType Directory -Force $j.DestDir | Out-Null
            $final = $j.Final

            if ($Scale -eq 4 -and $Format -eq 'png') {
                Move-Item -LiteralPath $raw -Destination $final -Force
                $size = [PhotoMeta]::PngSize($final); $w = $size[0]; $h = $size[1]
            } else {
                $src = [System.Drawing.Image]::FromFile($raw)
                try {
                    $w = [int][math]::Round($src.Width  * $Scale / 4)
                    $h = [int][math]::Round($src.Height * $Scale / 4)
                    $pf = if ($Format -eq 'jpg') { [System.Drawing.Imaging.PixelFormat]::Format24bppRgb } else { [System.Drawing.Imaging.PixelFormat]::Format32bppArgb }
                    $bmp = New-Object System.Drawing.Bitmap $w, $h, $pf
                    $g = [System.Drawing.Graphics]::FromImage($bmp)
                    if ($Format -eq 'jpg') { $g.Clear([System.Drawing.Color]::White) }
                    $g.InterpolationMode  = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                    $g.PixelOffsetMode    = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                    $g.SmoothingMode      = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                    $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
                    $attr = New-Object System.Drawing.Imaging.ImageAttributes
                    $attr.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)   # no dark edge halo
                    $g.DrawImage($src, (New-Object System.Drawing.Rectangle 0, 0, $w, $h), 0, 0, $src.Width, $src.Height, [System.Drawing.GraphicsUnit]::Pixel, $attr)
                    $g.Dispose()
                    if ($Format -eq 'jpg') {
                        $ep = New-Object System.Drawing.Imaging.EncoderParameters 1
                        $ep.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), ([long]$JpgQuality)
                        $bmp.Save($final, $jpgCodec, $ep)
                    } else {
                        $bmp.Save($final, [System.Drawing.Imaging.ImageFormat]::Png)
                    }
                    $bmp.Dispose()
                } finally { $src.Dispose() }
            }

            # Photo details: EXIF (date taken, camera, GPS, ...) and the file's own dates
            $note = ''
            if ($j.Exif) {
                $why = [PhotoMeta]::WriteExif($final, [PhotoMeta]::Prepare($j.Exif, $w, $h))
                $note = if ($why) { "  (photo details not copied: $why)" } else { '  +details' }
            }
            $fi = Get-Item -LiteralPath $final
            $fi.CreationTime = $j.Source.CreationTime
            $fi.LastWriteTime = $j.Source.LastWriteTime
            $ok++
            Write-Host "  -> $final$note"
            if ($ResultFile) { [IO.File]::AppendAllText($ResultFile, "$($j.Source.FullName)`t$final`r`n", (New-Object System.Text.UTF8Encoding $false)) }
        }
        $sw.Stop()
        Write-Host ("Done: {0}/{1} image(s) in {2:N1}s" -f $ok, $jobs.Count, $sw.Elapsed.TotalSeconds) -ForegroundColor Green
    } finally {
        Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

try {
    Invoke-Upscale
} catch {
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    if (-not $Pause) { throw }
} finally {
    if ($Pause) { Read-Host 'Press Enter to close' | Out-Null }
}
