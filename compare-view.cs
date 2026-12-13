// Before/after comparison control used by gui.ps1: one image with a draggable divider,
// mouse-wheel zoom and drag-to-pan. Compiled by PowerShell's Add-Type (C# 5 syntax only).
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Threading;
using System.Windows.Forms;

public class CompareView : Control
{
    const double MaxPixels = 220e6;   // bigger images are held reduced, to keep memory sane
    const int PreviewSide = 2000;     // cached small copy, so dragging stays smooth when zoomed out

    class Pair
    {
        public Bitmap Full, Small;
        public int W, H;              // true pixel size (upright)
        public void Dispose() { if (Small != null && Small != Full) Small.Dispose(); if (Full != null) Full.Dispose(); }
    }

    Pair before, after;
    string message = "Upscale something, then pick it in the results list to compare.";
    int generation;
    readonly object loadLock = new object();

    double scale = 1.0;               // screen pixels per "after" pixel
    bool fit = true;
    double cx, cy;                    // "after" pixel shown at the centre of the view
    double split = 0.5;               // divider position, fraction of the view width
    bool dragSplit, dragPan;
    Point last;
    readonly float ui;
    // Each side rendered once at view size. Moving the divider then only copies these, so it stays
    // smooth at full quality however big the photo is.
    Bitmap beforeLayer, afterLayer;
    double layerScale, layerCx, layerCy;

    public event EventHandler ViewChanged;
    public bool Loading { get; private set; }
    public Size BeforeSize { get { return before == null ? Size.Empty : new Size(before.W, before.H); } }
    public Size AfterSize { get { return after == null ? Size.Empty : new Size(after.W, after.H); } }
    public int ZoomPercent { get { return (int)Math.Round(scale * 100); } }
    public bool IsFit { get { return fit; } }
    public double Split { get { return split; } set { split = Math.Max(0, Math.Min(1, value)); Invalidate(); } }

    public CompareView()
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.ResizeRedraw | ControlStyles.Selectable, true);
        BackColor = Color.FromArgb(40, 40, 40);
        using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) ui = g.DpiX / 96f;
    }

    // ---------- loading (off the UI thread) ----------
    public void LoadImages(string beforePath, string afterPath)
    {
        int mine = Interlocked.Increment(ref generation);
        Loading = true;
        message = "Loading...";
        Release();
        Invalidate();
        IntPtr unused = Handle;       // make sure BeginInvoke has a window to post to
        ThreadPool.QueueUserWorkItem(delegate
        {
            Pair b = null, a = null;
            string error = null;
            lock (loadLock)           // one big decode at a time
            {
                if (mine != generation) return;
                try { b = LoadPair(beforePath); a = LoadPair(afterPath); }
                catch (Exception e) { error = "Can't preview: " + e.Message; }
            }
            try
            {
                BeginInvoke((MethodInvoker)delegate
                {
                    if (mine != generation) { if (b != null) b.Dispose(); if (a != null) a.Dispose(); return; }
                    Loading = false;
                    if (error != null) { if (b != null) b.Dispose(); if (a != null) a.Dispose(); message = error; }
                    else { before = b; after = a; message = null; ZoomFit(); }
                    Invalidate();
                    Changed();
                });
            }
            catch (InvalidOperationException) { if (b != null) b.Dispose(); if (a != null) a.Dispose(); }
        });
    }

    static Pair LoadPair(string path)
    {
        using (FileStream fs = File.OpenRead(path))
        using (Image img = Image.FromStream(fs, false, false))
        {
            int orientation = 1;
            if (Array.IndexOf(img.PropertyIdList, 0x0112) >= 0)
                orientation = BitConverter.ToUInt16(img.GetPropertyItem(0x0112).Value, 0);
            double r = Math.Min(1.0, Math.Sqrt(MaxPixels / ((double)img.Width * img.Height)));
            Pair p = new Pair();
            p.Full = Scaled(img, Math.Max(1, (int)(img.Width * r)), Math.Max(1, (int)(img.Height * r)));
            p.W = img.Width; p.H = img.Height;
            RotateFlipType t = RotateFlipType.RotateNoneFlipNone;
            switch (orientation)
            {
                case 2: t = RotateFlipType.RotateNoneFlipX; break;
                case 3: t = RotateFlipType.Rotate180FlipNone; break;
                case 4: t = RotateFlipType.Rotate180FlipX; break;
                case 5: t = RotateFlipType.Rotate90FlipX; break;
                case 6: t = RotateFlipType.Rotate90FlipNone; break;
                case 7: t = RotateFlipType.Rotate270FlipX; break;
                case 8: t = RotateFlipType.Rotate270FlipNone; break;
            }
            if (t != RotateFlipType.RotateNoneFlipNone) p.Full.RotateFlip(t);
            if (orientation >= 5 && orientation <= 8) { p.W = img.Height; p.H = img.Width; }
            int side = Math.Max(p.Full.Width, p.Full.Height);
            p.Small = side > PreviewSide
                ? Scaled(p.Full, Math.Max(1, p.Full.Width * PreviewSide / side), Math.Max(1, p.Full.Height * PreviewSide / side))
                : p.Full;
            return p;
        }
    }

    static Bitmap Scaled(Image src, int w, int h)
    {
        Bitmap bmp = new Bitmap(w, h, PixelFormat.Format32bppPArgb);
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.InterpolationMode = InterpolationMode.HighQualityBilinear;
            g.PixelOffsetMode = PixelOffsetMode.Half;
            g.DrawImage(src, new Rectangle(0, 0, w, h), 0, 0, src.Width, src.Height, GraphicsUnit.Pixel);
        }
        return bmp;
    }

    void Release()
    {
        if (before != null) before.Dispose();
        if (after != null) after.Dispose();
        before = after = null;
        DropLayers();
    }

    void DropLayers()
    {
        if (beforeLayer != null) beforeLayer.Dispose();
        if (afterLayer != null) afterLayer.Dispose();
        beforeLayer = afterLayer = null;
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) { Interlocked.Increment(ref generation); Release(); }
        base.Dispose(disposing);
    }

    // ---------- zoom / pan ----------
    double FitScale()
    {
        if (after == null || ClientSize.Width < 1 || ClientSize.Height < 1) return 1;
        return Math.Min((double)ClientSize.Width / after.W, (double)ClientSize.Height / after.H);
    }

    public void ZoomFit()
    {
        fit = true;
        scale = FitScale();
        if (after != null) { cx = after.W / 2.0; cy = after.H / 2.0; }
        Invalidate(); Changed();
    }

    // Zoom to newScale keeping the image point under 'anchor' where it is.
    public void ZoomTo(double newScale, Point anchor)
    {
        if (after == null) return;
        double min = Math.Min(FitScale(), 1.0);
        newScale = Math.Max(min, Math.Min(16.0, newScale));
        double ix = cx + (anchor.X - ClientSize.Width / 2.0) / scale;
        double iy = cy + (anchor.Y - ClientSize.Height / 2.0) / scale;
        scale = newScale;
        cx = ix - (anchor.X - ClientSize.Width / 2.0) / scale;
        cy = iy - (anchor.Y - ClientSize.Height / 2.0) / scale;
        fit = Math.Abs(scale - FitScale()) < 1e-9;
        Clamp(); Invalidate(); Changed();
    }

    public void ZoomTo(double newScale) { ZoomTo(newScale, new Point(ClientSize.Width / 2, ClientSize.Height / 2)); }

    void Clamp()
    {
        if (after == null) return;
        double hw = ClientSize.Width / 2.0 / scale, hh = ClientSize.Height / 2.0 / scale;
        cx = after.W <= hw * 2 ? after.W / 2.0 : Math.Max(hw, Math.Min(after.W - hw, cx));
        cy = after.H <= hh * 2 ? after.H / 2.0 : Math.Max(hh, Math.Min(after.H - hh, cy));
    }

    void Changed() { if (ViewChanged != null) ViewChanged(this, EventArgs.Empty); }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        if (fit) ZoomFit(); else { Clamp(); Invalidate(); }
    }

    // ---------- mouse ----------
    int SplitX { get { return (int)Math.Round(split * ClientSize.Width); } }
    bool NearSplit(int x) { return Math.Abs(x - SplitX) <= (int)(12 * ui); }
    bool CanPan { get { return after != null && (after.W * scale > ClientSize.Width + 1 || after.H * scale > ClientSize.Height + 1); } }

    protected override void OnMouseDown(MouseEventArgs e)
    {
        Focus();
        if (e.Button == MouseButtons.Left && after != null)
        {
            if (NearSplit(e.X) || !CanPan) { dragSplit = true; Split = (double)e.X / ClientSize.Width; }
            else dragPan = true;
        }
        else if ((e.Button == MouseButtons.Right || e.Button == MouseButtons.Middle) && CanPan) dragPan = true;
        last = e.Location;
        base.OnMouseDown(e);
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (dragSplit) Split = (double)e.X / ClientSize.Width;
        else if (dragPan)
        {
            cx -= (e.X - last.X) / scale; cy -= (e.Y - last.Y) / scale;
            last = e.Location;
            Clamp(); Invalidate();
        }
        Cursor = dragSplit || (after != null && NearSplit(e.X)) ? Cursors.VSplit : (CanPan ? Cursors.SizeAll : Cursors.Default);
        base.OnMouseMove(e);
    }

    protected override void OnMouseUp(MouseEventArgs e)
    {
        bool wasPanning = dragPan;
        dragSplit = dragPan = false;
        if (wasPanning) Invalidate();   // redraw in full quality
        base.OnMouseUp(e);
    }

    protected override void OnMouseCaptureChanged(EventArgs e)
    {
        if (!Capture && dragPan) { dragPan = false; Invalidate(); }
        base.OnMouseCaptureChanged(e);
    }

    protected override void OnMouseEnter(EventArgs e)
    {
        Form f = FindForm();
        if (f != null && Form.ActiveForm == f) Focus();   // so the wheel reaches this control
        base.OnMouseEnter(e);
    }

    protected override void OnMouseWheel(MouseEventArgs e)
    {
        ZoomTo(scale * Math.Pow(1.25, e.Delta / 120.0), e.Location);
        base.OnMouseWheel(e);
    }

    protected override void OnMouseDoubleClick(MouseEventArgs e)
    {
        if (e.Button == MouseButtons.Left && !NearSplit(e.X)) { if (fit) ZoomTo(1.0, e.Location); else ZoomFit(); }
        base.OnMouseDoubleClick(e);
    }

    // ---------- painting ----------
    void DrawSide(Graphics g, Pair p, Rectangle clip, bool fast)
    {
        if (clip.Width <= 0 || clip.Height <= 0) return;
        // Both pictures occupy the same screen rectangle: the one the "after" image takes.
        double left = ClientSize.Width / 2.0 - cx * scale, top = ClientSize.Height / 2.0 - cy * scale;
        double w = after.W * scale, h = after.H * scale;
        double x0 = Math.Max(left, clip.Left - 2), y0 = Math.Max(top, clip.Top - 2);
        double x1 = Math.Min(left + w, clip.Right + 2), y1 = Math.Min(top + h, clip.Bottom + 2);
        if (x1 <= x0 || y1 <= y0) return;
        Bitmap bmp = (w <= p.Small.Width) ? p.Small : p.Full;
        double kx = bmp.Width / w, ky = bmp.Height / h;
        g.SetClip(clip);
        g.InterpolationMode = (bmp == p.Full && w / bmp.Width >= 3 && p == after) ? InterpolationMode.NearestNeighbor
            : (fast ? InterpolationMode.Bilinear : InterpolationMode.HighQualityBilinear);
        g.PixelOffsetMode = PixelOffsetMode.Half;
        g.DrawImage(bmp,
            new RectangleF((float)x0, (float)y0, (float)(x1 - x0), (float)(y1 - y0)),
            new RectangleF((float)((x0 - left) * kx), (float)((y0 - top) * ky), (float)((x1 - x0) * kx), (float)((y1 - y0) * ky)),
            GraphicsUnit.Pixel);
        g.ResetClip();
    }

    Bitmap RenderLayer(Pair p)
    {
        Bitmap layer = new Bitmap(ClientSize.Width, ClientSize.Height, PixelFormat.Format32bppPArgb);
        using (Graphics g = Graphics.FromImage(layer))
        {
            g.Clear(BackColor);
            DrawSide(g, p, new Rectangle(Point.Empty, ClientSize), false);
        }
        return layer;
    }

    void EnsureLayers()
    {
        if (beforeLayer != null && beforeLayer.Size == ClientSize && layerScale == scale && layerCx == cx && layerCy == cy) return;
        DropLayers();
        beforeLayer = RenderLayer(before);
        afterLayer = RenderLayer(after);
        layerScale = scale; layerCx = cx; layerCy = cy;
    }

    void Badge(Graphics g, string text, bool rightSide)
    {
        SizeF s = g.MeasureString(text, Font);
        float x = rightSide ? ClientSize.Width - s.Width - 14 * ui : 6 * ui, y = 6 * ui;
        using (SolidBrush back = new SolidBrush(Color.FromArgb(170, 0, 0, 0)))
            g.FillRectangle(back, x, y, s.Width + 8 * ui, s.Height + 4 * ui);
        g.DrawString(text, Font, Brushes.White, x + 4 * ui, y + 2 * ui);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        g.Clear(BackColor);
        if (after == null || before == null)
        {
            using (StringFormat f = new StringFormat())
            {
                f.Alignment = StringAlignment.Center; f.LineAlignment = StringAlignment.Center;
                g.DrawString(message ?? "", Font, Brushes.Gainsboro, ClientRectangle, f);
            }
            return;
        }
        int sx = SplitX;
        Rectangle leftPart = new Rectangle(0, 0, sx, ClientSize.Height);
        Rectangle rightPart = new Rectangle(sx, 0, ClientSize.Width - sx, ClientSize.Height);
        if (dragPan || ClientSize.Width < 1 || ClientSize.Height < 1)
        {
            // Panning changes the picture every frame: draw directly, at lower quality until released.
            DrawSide(g, before, leftPart, true);
            DrawSide(g, after, rightPart, true);
        }
        else
        {
            EnsureLayers();
            if (leftPart.Width > 0) g.DrawImage(beforeLayer, leftPart, leftPart, GraphicsUnit.Pixel);
            if (rightPart.Width > 0) g.DrawImage(afterLayer, rightPart, rightPart, GraphicsUnit.Pixel);
        }

        using (Pen shadow = new Pen(Color.FromArgb(140, 0, 0, 0), 4 * ui)) g.DrawLine(shadow, sx, 0, sx, ClientSize.Height);
        using (Pen line = new Pen(Color.White, 2 * ui)) g.DrawLine(line, sx, 0, sx, ClientSize.Height);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float r = 13 * ui, my = ClientSize.Height / 2f;
        g.FillEllipse(Brushes.White, sx - r, my - r, 2 * r, 2 * r);
        g.FillPolygon(Brushes.DimGray, new PointF[] { new PointF(sx - 9 * ui, my), new PointF(sx - 3 * ui, my - 5 * ui), new PointF(sx - 3 * ui, my + 5 * ui) });
        g.FillPolygon(Brushes.DimGray, new PointF[] { new PointF(sx + 9 * ui, my), new PointF(sx + 3 * ui, my - 5 * ui), new PointF(sx + 3 * ui, my + 5 * ui) });
        g.SmoothingMode = SmoothingMode.Default;
        Badge(g, "Before", false);
        Badge(g, "After", true);
    }
}
