using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace ICTHubPrinter.Setup;

internal sealed class AlignmentGuideStage : FrameworkElement
{
    private static readonly Color HpBlue = Color.FromRgb(0, 150, 214);
    private static readonly Color HpBlueDeep = Color.FromRgb(0, 108, 176);
    private static readonly Color InkBlack = Color.FromRgb(30, 35, 44);
    private static readonly Color EmeraldDark = Color.FromRgb(54, 214, 156);
    private static readonly Color EmeraldLight = Color.FromRgb(15, 148, 99);
    private static readonly Color AmberDark = Color.FromRgb(250, 184, 82);
    private static readonly Color AmberLight = Color.FromRgb(184, 110, 10);
    private static readonly Color CoralMark = Color.FromRgb(227, 82, 71);
    private static readonly Color MagentaColor = Color.FromRgb(219, 61, 138);
    private static readonly Color CopyYellow = Color.FromRgb(242, 196, 41);

    private static readonly Typeface SemiBoldFace = new(
        new FontFamily("Segoe UI Variable Text, Microsoft YaHei UI, Segoe UI"),
        FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
    private static readonly Typeface BoldFace = new(
        new FontFamily("Segoe UI Variable Text, Microsoft YaHei UI, Segoe UI"),
        FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);
    private static readonly Typeface ItalicBoldFace = new(
        new FontFamily("Segoe UI Variable Text, Segoe UI"),
        FontStyles.Italic, FontWeights.Bold, FontStretches.Normal);
    private static readonly Typeface MonoBoldFace = new(
        new FontFamily("Cascadia Mono, Consolas, Segoe UI"),
        FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);

    private double elapsedSeconds;
    private int mode; // 0 = alignment, 1 = quality
    private bool isDark;

    public int Mode
    {
        get => mode;
        set { if (mode != value) { mode = value; InvalidateVisual(); } }
    }

    public bool IsDarkTheme
    {
        get => isDark;
        set { if (isDark != value) { isDark = value; InvalidateVisual(); } }
    }

    public int ActiveBeat { get; private set; }
    public double BeatProgress { get; private set; }

    public void Advance(double seconds)
    {
        elapsedSeconds = seconds;
        if (mode == 0)
        {
            var t = ((seconds % 9.0) + 9.0) % 9.0;
            ActiveBeat = Math.Min(2, (int)(t / 3.0));
            BeatProgress = (t - ActiveBeat * 3.0) / 3.0;
        }
        else
        {
            var t = ((seconds % 7.5) + 7.5) % 7.5;
            ActiveBeat = Math.Min(2, (int)(t / 2.5));
            BeatProgress = (t - ActiveBeat * 2.5) / 2.5;
        }
        InvalidateVisual();
    }

    private readonly record struct AlignmentPose(
        double CycleTime,
        int Beat,
        double BeatProgress,
        double LidAngle,
        double ChassisDrop,
        bool SheetVisible,
        double SheetX,
        double SheetY,
        double SheetRotation,
        double SheetScaleX,
        double SheetScaleY,
        bool SheetFaceDown,
        double SheetLift,
        double SheetAlpha,
        bool SheetClipSlot,
        double CornerLock,
        double CopyPress,
        double CopyRipple,
        double ScanProgress,
        double AlignedGlow,
        double BadgeLift);

    private static AlignmentPose EvaluateAlignment(double rawTime)
    {
        const double cycle = 9.0;
        var t = ((rawTime % cycle) + cycle) % cycle;
        var beat = Math.Min(2, (int)(t / 3.0));
        var p = (t - beat * 3.0) / 3.0;

        double lidAngle = 0;
        if (t >= 2.86 && t < 3.62)
            lidAngle = EaseOutBack((t - 2.86) / 0.76, 0.72);
        else if (t >= 3.62 && t < 5.08)
            lidAngle = 1.0 + Math.Sin((t - 3.62) * 3.0) * 0.006;
        else if (t >= 5.08 && t < 5.66)
            lidAngle = Math.Max(0.0, 1.0 - EaseInCubic((t - 5.08) / 0.58));

        double chassisDrop = 0;
        var dtClose = t - 5.66;
        if (dtClose >= 0 && dtClose < 0.34)
            chassisDrop = Math.Sin(dtClose * 32.0) * Math.Exp(-dtClose * 14.0) * 1.8;

        var sheetVisible = false;
        var sheetX = 8.0;
        var sheetY = 26.0;
        var sheetRot = 0.0;
        var sheetSX = 1.0;
        var sheetSY = 0.72;
        var sheetFaceDown = false;
        var sheetLift = 0.0;
        var sheetAlpha = 1.0;
        var sheetClipSlot = false;

        if (t < 1.55)
        {
            sheetVisible = true;
            sheetClipSlot = t < 1.02;
            var eject = EaseOutQuint(Clamp((t - 0.16) / 0.86, 0, 1));
            var settle = t > 0.92 ? Math.Exp(-(t - 0.92) * 11.0) * Math.Sin((t - 0.92) * 24.0) * 1.3 : 0.0;
            sheetX = 10.0;
            sheetY = 12.0 + eject * 21.0 + settle;
            sheetSX = 0.94 + eject * 0.08;
            sheetSY = 0.42 + eject * 0.40;
            sheetLift = 0.06;
            sheetFaceDown = false;
        }
        else if (t < 2.95)
        {
            sheetVisible = true;
            var u = (t - 1.55) / 1.40;
            var dip = u < 0.14 ? Math.Sin((u / 0.14) * Math.PI) * 3.6 : 0.0;
            var arc = EaseInOutCubic(Clamp((u - 0.10) / 0.90, 0, 1));
            var flipU = EaseInOutQuart(Clamp((u - 0.26) / 0.56, 0, 1));
            var theta = flipU * Math.PI;
            sheetFaceDown = theta > Math.PI * 0.5;

            var apexLift = Math.Sin(arc * Math.PI) * 14.0;
            sheetX = 10.0 + arc * 28.0;
            sheetY = 33.0 + dip - arc * 48.0 - apexLift;
            sheetRot = -Math.Sin(arc * Math.PI) * 6.0;
            sheetSX = Math.Max(0.08, Math.Abs(Math.Cos(theta)) * 1.02);
            sheetSY = 0.82 - arc * 0.22 + Math.Sin(theta) * 0.08;
            sheetLift = 0.06 + arc * 0.72 + Math.Sin(arc * Math.PI) * 0.22;
        }
        else if (t < 5.55)
        {
            sheetVisible = true;
            var travelU = EaseInOutCubic(Clamp((t - 3.35) / 1.15, 0, 1));
            var arcH = Math.Sin(travelU * Math.PI) * 9.0;
            sheetX = 38.0 + travelU * 4.5;
            sheetY = -15.0 + travelU * 9.0 - arcH;
            sheetRot = (1.0 - travelU) * -2.8;
            sheetSX = 1.02 - travelU * 0.12;
            sheetSY = 0.60 - travelU * 0.25;
            sheetFaceDown = true;
            sheetLift = Math.Max(0.0, (1.0 - travelU) * 0.78);
            if (t > 5.28)
                sheetAlpha = Math.Max(0.0, 1.0 - (t - 5.28) / 0.24);
        }

        double cornerLock = 0;
        if (t >= 3.40 && t <= 5.38)
        {
            if (t < 4.46)
                cornerLock = 0.28 + 0.14 * Math.Sin((t - 3.40) * 6.0);
            else if (t < 5.15)
                cornerLock = 0.42 + 0.58 * EaseOutBack(Clamp((t - 4.46) / 0.18, 0, 1), 0.6);
            else
                cornerLock = Math.Max(0.0, 1.0 - (t - 5.15) / 0.23);
        }

        double copyPress = 0;
        if (t >= 6.32 && t <= 6.90)
        {
            copyPress = t < 6.52
                ? EaseInQuad((t - 6.32) / 0.20)
                : Math.Max(0.0, 1.0 - EaseOutBack((t - 6.52) / 0.38, 0.45));
        }

        double copyRipple = (t >= 6.48 && t < 7.42) ? EaseOutCubic((t - 6.48) / 0.94) : 0.0;
        double scanProgress = (t >= 6.84 && t <= 8.06) ? EaseInOutSine((t - 6.84) / 1.22) : -1.0;

        double alignedGlow = 0;
        if (t >= 7.98 && t < 8.95)
        {
            if (t < 8.26) alignedGlow = EaseOutCubic((t - 7.98) / 0.28);
            else if (t < 8.72) alignedGlow = 1.0;
            else alignedGlow = Math.Max(0.0, 1.0 - (t - 8.72) / 0.23);
        }

        double badgeLift = (t >= 8.02 && t < 8.95)
            ? EaseOutBack(Clamp((t - 8.02) / 0.32, 0, 1), 0.8)
            : 0.0;

        return new AlignmentPose(
            t, beat, p, lidAngle, chassisDrop,
            sheetVisible, sheetX, sheetY, sheetRot, sheetSX, sheetSY,
            sheetFaceDown, sheetLift, sheetAlpha, sheetClipSlot,
            cornerLock, copyPress, copyRipple, scanProgress, alignedGlow, badgeLift);
    }

    protected override void OnRender(DrawingContext dc)
    {
        var w = ActualWidth;
        var h = ActualHeight;
        if (w <= 4 || h <= 4) return;

        var clip = new RectangleGeometry(new Rect(0, 0, w, h), 11, 11);
        dc.PushClip(clip);
        try
        {
            var topCol = isDark ? Color.FromRgb(21, 25, 33) : Color.FromRgb(245, 244, 241);
            var botCol = isDark ? Color.FromRgb(13, 16, 22) : Color.FromRgb(232, 229, 224);
            dc.DrawRoundedRectangle(new LinearGradientBrush(topCol, botCol, 90), null, new Rect(0, 0, w, h), 11, 11);

            DrawStudioBackdrop(dc, w, h);

            if (mode == 0) RenderAlignment(dc, w, h);
            else RenderQuality(dc, w, h);

            var borderPen = new Pen(new SolidColorBrush(isDark ? Color.FromArgb(22, 255, 255, 255) : Color.FromArgb(22, 0, 0, 0)), 0.8);
            dc.DrawRoundedRectangle(null, borderPen, new Rect(0.4, 0.4, w - 0.8, h - 0.8), 11, 11);
        }
        finally
        {
            dc.Pop();
        }
    }

    private void DrawStudioBackdrop(DrawingContext dc, double w, double h)
    {
        var gridPen = new Pen(new SolidColorBrush(isDark ? Color.FromArgb(10, 255, 255, 255) : Color.FromArgb(13, 64, 56, 46)), 0.5);
        for (double x = 18; x < w; x += 18) dc.DrawLine(gridPen, new Point(x, 0), new Point(x, h));
        for (double y = 18; y < h; y += 18) dc.DrawLine(gridPen, new Point(0, y), new Point(w, y));

        var horizonY = h * 0.72;
        var deskBrush = new SolidColorBrush(isDark ? Color.FromArgb(135, 29, 34, 43) : Color.FromArgb(185, 221, 218, 213));
        dc.DrawRectangle(deskBrush, null, new Rect(0, horizonY, w, h - horizonY));
        dc.DrawLine(new Pen(new SolidColorBrush(isDark ? Color.FromArgb(16, 255, 255, 255) : Color.FromArgb(20, 0, 0, 0)), 0.7),
            new Point(0, horizonY), new Point(w, horizonY));
    }

    private void RenderAlignment(DrawingContext dc, double w, double h)
    {
        var pose = EvaluateAlignment(elapsedSeconds);
        var emerald = isDark ? EmeraldDark : EmeraldLight;

        var lightOrigin = new Point(w * (pose.Beat == 0 ? 0.52 : pose.Beat == 1 ? 0.60 : 0.30), h * 0.26);
        var accentHalo = (pose.Beat == 2 && pose.AlignedGlow > 0.1)
            ? Color.FromArgb((byte)(30 * pose.AlignedGlow), emerald.R, emerald.G, emerald.B)
            : Color.FromArgb((byte)(isDark ? 22 : 12), HpBlue.R, HpBlue.G, HpBlue.B);
        var keylight = new RadialGradientBrush
        {
            GradientOrigin = lightOrigin,
            Center = lightOrigin,
            MappingMode = BrushMappingMode.Absolute,
            RadiusX = 165,
            RadiusY = 110,
            GradientStops =
            {
                new GradientStop(isDark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(165, 255, 255, 255), 0),
                new GradientStop(accentHalo, 0.55),
                new GradientStop(Colors.Transparent, 1),
            },
        };
        dc.DrawRectangle(keylight, null, new Rect(0, 0, w, h));

        var cx = w * 0.50;
        var cy = h * 0.58 + pose.ChassisDrop;

        DrawPrinter4926Chassis(dc, cx, cy, pose, emerald);

        if (pose.SheetVisible && pose.Beat >= 1)
            DrawAlignmentSheet(dc, new Point(cx + pose.SheetX, cy + pose.SheetY), pose);

        DrawScannerLid(dc, cx, cy, pose.LidAngle);

        if (pose.ScanProgress >= 0)
            DrawOpticalScanBeam(dc, cx, cy, pose.ScanProgress);

        if (pose.SheetVisible && pose.Beat == 0)
        {
            if (pose.SheetClipSlot)
            {
                dc.PushClip(new RectangleGeometry(new Rect(0, cy + 16, w, h)));
                DrawAlignmentSheet(dc, new Point(cx + pose.SheetX, cy + pose.SheetY), pose);
                dc.Pop();
            }
            else
            {
                DrawAlignmentSheet(dc, new Point(cx + pose.SheetX, cy + pose.SheetY), pose);
            }
        }

        if (pose.Beat == 2 && pose.CycleTime >= 6.08 && pose.CycleTime <= 7.05)
            DrawCopyTouchCue(dc, cx, cy, pose);

        // Top-left editorial beat pill
        var stepNum = pose.Beat == 0 ? "01" : pose.Beat == 1 ? "02" : "03";
        var stepCopy = pose.Beat == 0 ? "取出蓝黑校准页 · 翻转朝下"
            : pose.Beat == 1 ? "紧贴扫描玻璃右前角 ◢"
            : "合盖按左侧复印键 · 光学扫描";
        var numFt = MakeText(stepNum, 9.5, MonoBoldFace, new SolidColorBrush(pose.Beat == 2 && pose.AlignedGlow > 0.3 ? emerald : HpBlue));
        var copyFt = MakeText(stepCopy, 9.8, SemiBoldFace, new SolidColorBrush(isDark ? Color.FromArgb(230, 255, 255, 255) : Color.FromArgb(224, InkBlack.R, InkBlack.G, InkBlack.B)));
        var pillRect = new Rect(8, 8, numFt.Width + copyFt.Width + 22, 21);
        dc.DrawRoundedRectangle(
            new SolidColorBrush(isDark ? Color.FromArgb(110, 0, 0, 0) : Color.FromArgb(215, 255, 255, 255)),
            new Pen(new SolidColorBrush(isDark ? Color.FromArgb(26, 255, 255, 255) : Color.FromArgb(22, 0, 0, 0)), 0.7),
            pillRect, 10.5, 10.5);
        dc.DrawText(numFt, new Point(pillRect.Left + 8.5, pillRect.Top + (pillRect.Height - numFt.Height) / 2));
        dc.DrawText(copyFt, new Point(pillRect.Left + 13.5 + numFt.Width, pillRect.Top + (pillRect.Height - copyFt.Height) / 2));

        // Contextual editorial micro-badge
        if (pose.Beat == 0 && pose.CycleTime > 0.85 && pose.CycleTime < 1.80)
        {
            var show = Math.Min(1.0, (pose.CycleTime - 0.85) / 0.22) * Math.Min(1.0, (1.80 - pose.CycleTime) / 0.22);
            DrawEditorialBadge(dc, "蓝黑校准块", HpBlue, w - 76, h * 0.50 + 34 + (1 - show) * 6, show);
        }
        else if (pose.Beat == 1 && pose.CornerLock > 0.55)
        {
            var show = Clamp((pose.CornerLock - 0.55) / 0.45, 0, 1);
            DrawEditorialBadge(dc, "对齐右前角 ◢", HpBlue, w - 82, h * 0.50 - 50 + (1 - show) * 6, show);
        }
        else if (pose.Beat == 2 && pose.CopyPress > 0.15 && pose.AlignedGlow < 0.05)
        {
            var show = Clamp(pose.CopyPress / 0.6, 0, 1);
            DrawEditorialBadge(dc, "按左侧复印键", HpBlue, 22, h * 0.50 + 34 + (1 - show) * 6, show);
        }
        else if (pose.Beat == 2 && pose.AlignedGlow > 0.02)
        {
            DrawEditorialBadge(dc, "✓ 喷头已光学对齐", emerald, w - 98, h * 0.50 - 42 + (1 - pose.BadgeLift) * 10, pose.AlignedGlow);
        }
    }

    private void DrawEditorialBadge(DrawingContext dc, string text, Color tint, double left, double centerY, double opacity)
    {
        if (opacity <= 0.01) return;
        dc.PushOpacity(opacity);
        var ft = MakeText(text, 9.5, SemiBoldFace, new SolidColorBrush(tint));
        var rect = new Rect(left - 10, centerY - 10.5, ft.Width + 16, 21);
        dc.DrawRoundedRectangle(
            new SolidColorBrush(isDark ? Color.FromArgb(236, 18, 23, 33) : Color.FromArgb(244, 255, 255, 255)),
            new Pen(new SolidColorBrush(Color.FromArgb(115, tint.R, tint.G, tint.B)), 0.85),
            rect, 10.5, 10.5);
        dc.DrawText(ft, new Point(rect.Left + 8, rect.Top + (rect.Height - ft.Height) / 2));
        dc.Pop();
    }

    private void DrawPrinter4926Chassis(DrawingContext dc, double cx, double cy, AlignmentPose pose, Color emerald)
    {
        // 1. Soft grounded contact shadow
        dc.DrawEllipse(new SolidColorBrush(Color.FromArgb((byte)(isDark ? 118 : 38), 0, 0, 0)), null,
            new Point(cx, cy + 35.5), 84, 6.5);

        // 2. Angled rear paper input tray + standing white A4 paper stack
        var rearSupport = MakePolygon(
            new Point(cx - 32, cy - 17),
            new Point(cx + 52, cy - 17),
            new Point(cx + 48, cy - 35),
            new Point(cx - 28, cy - 35));
        dc.DrawGeometry(new LinearGradientBrush(Color.FromRgb(184, 189, 196), Color.FromRgb(158, 163, 173), 90), null, rearSupport);

        var paperStack = MakePolygon(
            new Point(cx - 24, cy - 17),
            new Point(cx + 44, cy - 17),
            new Point(cx + 41, cy - 41),
            new Point(cx - 21, cy - 41));
        dc.DrawGeometry(
            new LinearGradientBrush(Color.FromRgb(252, 252, 251), Color.FromRgb(232, 235, 237), 90),
            new Pen(new SolidColorBrush(Color.FromArgb((byte)(isDark ? 72 : 30), 0, 0, 0)), 0.7),
            paperStack);

        // 3. Soft-white tapered rounded bathtub lower shell (HP DeskJet 4926 silhouette)
        var tub = new StreamGeometry();
        using (var g = tub.Open())
        {
            g.BeginFigure(new Point(cx - 93, cy + 5), true, true);
            g.LineTo(new Point(cx + 93, cy + 5), true, true);
            g.QuadraticBezierTo(new Point(cx + 91, cy + 28), new Point(cx + 80, cy + 33), true, true);
            g.QuadraticBezierTo(new Point(cx + 75, cy + 36), new Point(cx + 66, cy + 36), true, true);
            g.LineTo(new Point(cx - 66, cy + 36), true, true);
            g.QuadraticBezierTo(new Point(cx - 75, cy + 36), new Point(cx - 80, cy + 33), true, true);
            g.QuadraticBezierTo(new Point(cx - 91, cy + 28), new Point(cx - 93, cy + 5), true, true);
        }
        tub.Freeze();
        var tubBrush = new LinearGradientBrush
        {
            StartPoint = new Point(0.5, 0),
            EndPoint = new Point(0.5, 1),
            GradientStops =
            {
                new GradientStop(Color.FromRgb(241, 242, 244), 0),
                new GradientStop(Color.FromRgb(223, 225, 228), 0.55),
                new GradientStop(Color.FromRgb(205, 208, 211), 1),
            },
        };
        dc.DrawGeometry(tubBrush, new Pen(new SolidColorBrush(Color.FromArgb((byte)(isDark ? 86 : 40), 0, 0, 0)), 0.85), tub);

        // Subtle front-left model label pill
        dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromRgb(184, 189, 196)), null,
            new Rect(cx - 83, cy + 10.5, 22, 3.5), 1.4, 1.4);

        // 4. Front recessed output cavity + fold-down white tray + central paper catcher tongue
        dc.DrawRoundedRectangle(
            new LinearGradientBrush(Color.FromRgb(107, 112, 122), Color.FromRgb(61, 66, 76), 90),
            null, new Rect(cx - 44, cy + 14, 98, 17), 3.5, 3.5);
        dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromRgb(33, 36, 43)), null,
            new Rect(cx - 39, cy + 16, 88, 4.5), 2, 2);

        var tray = MakePolygon(
            new Point(cx - 43, cy + 28),
            new Point(cx + 53, cy + 28),
            new Point(cx + 57, cy + 36),
            new Point(cx - 47, cy + 36));
        dc.DrawGeometry(
            new LinearGradientBrush(Color.FromRgb(247, 249, 250), Color.FromRgb(227, 230, 233), 90),
            new Pen(new SolidColorBrush(Color.FromArgb(36, 0, 0, 0)), 0.65),
            tray);

        var extender = MakePolygon(
            new Point(cx + 2, cy + 34.5),
            new Point(cx + 18, cy + 34.5),
            new Point(cx + 21, cy + 42.5),
            new Point(cx + 4, cy + 42.5));
        dc.DrawGeometry(new SolidColorBrush(Color.FromRgb(242, 245, 247)),
            new Pen(new SolidColorBrush(Color.FromArgb(38, 0, 0, 0)), 0.6), extender);

        // 5. Cool dove-grey top deck with crisp white outer rim lip
        var topDeck = new StreamGeometry();
        using (var g = topDeck.Open())
        {
            g.BeginFigure(new Point(cx - 80, cy - 18), true, true);
            g.LineTo(new Point(cx + 80, cy - 18), true, true);
            g.QuadraticBezierTo(new Point(cx + 86, cy - 17), new Point(cx + 88, cy - 11), true, true);
            g.LineTo(new Point(cx + 93, cy + 6), true, true);
            g.QuadraticBezierTo(new Point(cx + 92, cy + 9), new Point(cx + 86, cy + 9), true, true);
            g.LineTo(new Point(cx - 86, cy + 9), true, true);
            g.QuadraticBezierTo(new Point(cx - 92, cy + 9), new Point(cx - 93, cy + 6), true, true);
            g.LineTo(new Point(cx - 88, cy - 11), true, true);
            g.QuadraticBezierTo(new Point(cx - 86, cy - 17), new Point(cx - 80, cy - 18), true, true);
        }
        topDeck.Freeze();
        dc.DrawGeometry(
            new LinearGradientBrush(Color.FromRgb(163, 168, 176), Color.FromRgb(143, 148, 158), 90),
            new Pen(new SolidColorBrush(Color.FromRgb(242, 245, 247)), 1.5),
            topDeck);

        // 6. Left-side vertical control column (Power, mini LCD, Cancel, Wi-Fi blue LED, CMY Color Copy, Black Copy)
        DrawLeftControlColumn(dc, cx, cy, pose, emerald);

        // 7. Right-side recessed smoked flatbed glass
        var glassPoly = MakePolygon(
            new Point(cx - 50, cy - 15),
            new Point(cx + 74, cy - 15),
            new Point(cx + 78, cy + 4),
            new Point(cx - 52, cy + 4));
        dc.DrawGeometry(
            new LinearGradientBrush(Color.FromRgb(26, 36, 51), Color.FromRgb(41, 56, 74), 35),
            new Pen(new SolidColorBrush(Color.FromArgb(56, 255, 255, 255)), 0.7),
            glassPoly);

        var sheen = MakePolygon(
            new Point(cx - 18, cy - 15),
            new Point(cx + 8, cy - 15),
            new Point(cx - 6, cy + 4),
            new Point(cx - 30, cy + 4));
        dc.DrawGeometry(new SolidColorBrush(Color.FromArgb(20, 255, 255, 255)), null, sheen);

        // 8. Front-right corner alignment L-bracket + triangle mark
        var cornerX = cx + 76.5;
        var cornerY = cy + 3.2;
        var lGeo = new StreamGeometry();
        using (var gctx = lGeo.Open())
        {
            gctx.BeginFigure(new Point(cornerX - 13, cornerY), false, false);
            gctx.LineTo(new Point(cornerX, cornerY), true, true);
            gctx.LineTo(new Point(cornerX - 2.2, cornerY - 10), true, true);
        }
        lGeo.Freeze();
        var guideColor = pose.CornerLock > 0.05
            ? Color.FromArgb((byte)(255 * (0.45 + 0.55 * pose.CornerLock)), HpBlue.R, HpBlue.G, HpBlue.B)
            : Color.FromArgb(82, 255, 255, 255);
        dc.DrawGeometry(null, new Pen(new SolidColorBrush(guideColor), pose.CornerLock > 0.5 ? 2.2 : 1.3)
        {
            StartLineCap = PenLineCap.Round,
            EndLineCap = PenLineCap.Round,
            LineJoin = PenLineJoin.Round,
        }, lGeo);

        var tri = MakePolygon(
            new Point(cornerX + 2.5, cornerY + 2.5),
            new Point(cornerX - 3.5, cornerY + 2.5),
            new Point(cornerX + 2.0, cornerY - 3.0));
        dc.DrawGeometry(new SolidColorBrush(pose.CornerLock > 0.4 ? CoralMark : Color.FromArgb(190, HpBlue.R, HpBlue.G, HpBlue.B)), null, tri);

        if (pose.CornerLock > 0.45)
        {
            var r = 5.0 + pose.CornerLock * 7.0;
            dc.DrawEllipse(new SolidColorBrush(Color.FromArgb((byte)(62 * pose.CornerLock), HpBlue.R, HpBlue.G, HpBlue.B)),
                null, new Point(cornerX, cornerY), r, r);
        }
    }

    private static void DrawLeftControlColumn(DrawingContext dc, double cx, double cy, AlignmentPose pose, Color emerald)
    {
        var panel = MakePolygon(
            new Point(cx - 79, cy - 15.5),
            new Point(cx - 64, cy - 15.5),
            new Point(cx - 69.5, cy + 6.0),
            new Point(cx - 85.5, cy + 6.0));
        dc.DrawGeometry(new SolidColorBrush(Color.FromRgb(173, 178, 186)),
            new Pen(new SolidColorBrush(Color.FromArgb(66, 0, 0, 0)), 0.65), panel);

        Point ColPt(double u) => new((cx - 71.5) - u * 6.0, (cy - 14.0) + u * 18.2);

        // 1. Power button (top/rear)
        var pwr = ColPt(0.04);
        dc.DrawEllipse(new SolidColorBrush(Color.FromArgb(242, 255, 255, 255)), null, pwr, 2.3, 1.5);

        // 2. Mini monochrome LCD window
        var lcdC = ColPt(0.23);
        var lcd = MakePolygon(
            new Point(lcdC.X - 4.2, lcdC.Y - 2.4),
            new Point(lcdC.X + 4.4, lcdC.Y - 2.4),
            new Point(lcdC.X + 3.4, lcdC.Y + 2.6),
            new Point(lcdC.X - 5.2, lcdC.Y + 2.6));
        dc.DrawGeometry(
            new SolidColorBrush(pose.AlignedGlow > 0.3 ? Color.FromRgb(41, 97, 76) : Color.FromRgb(84, 92, 89)),
            new Pen(new SolidColorBrush(Color.FromArgb(90, 0, 0, 0)), 0.5), lcd);

        // 3. Cancel (red ×) & Wi-Fi (with blue LED)
        var xPt = ColPt(0.45);
        dc.DrawEllipse(new SolidColorBrush(Color.FromRgb(156, 161, 168)), null, xPt, 2.3, 1.5);
        dc.DrawEllipse(null, new Pen(new SolidColorBrush(CoralMark), 0.9), xPt, 1.0, 0.7);

        var wifiPt = ColPt(0.60);
        dc.DrawEllipse(new SolidColorBrush(Color.FromRgb(156, 161, 168)), null, wifiPt, 2.3, 1.5);
        dc.DrawEllipse(new SolidColorBrush(Color.FromRgb(38, 148, 255)), null, new Point(wifiPt.X - 4.2, wifiPt.Y), 1.0, 1.0);

        // 4. Color Copy button (authentic CMY tri-color ring!)
        var cBase = ColPt(0.77);
        var cPt = new Point(cBase.X, cBase.Y + (pose.Beat == 2 ? pose.CopyPress * 1.4 : 0.0));
        if (pose.CopyRipple > 0.01 && pose.CopyRipple < 0.98)
        {
            var r = 5.5 + pose.CopyRipple * 18.0;
            dc.DrawEllipse(null,
                new Pen(new SolidColorBrush(Color.FromArgb((byte)(198 * (1.0 - pose.CopyRipple)), HpBlue.R, HpBlue.G, HpBlue.B)), 1.5),
                cPt, r, r * 0.72);
        }
        dc.DrawEllipse(new SolidColorBrush(pose.Beat == 2 && pose.AlignedGlow > 0.3 ? emerald : Color.FromRgb(204, 209, 217)),
            null, cPt, 4.4, 2.7);
        DrawArc(dc, cPt, 3.6, 140, 260, HpBlue, 1.25);
        DrawArc(dc, cPt, 3.6, 260, 380, MagentaColor, 1.25);
        DrawArc(dc, cPt, 3.6, 20, 140, CopyYellow, 1.25);

        // 5. Black Copy button (very front-left, bold charcoal ring)
        var blkPt = ColPt(0.95);
        dc.DrawEllipse(new SolidColorBrush(Color.FromRgb(194, 199, 207)),
            new Pen(new SolidColorBrush(Color.FromRgb(51, 56, 66)), 1.3), blkPt, 4.2, 2.5);
    }

    private static void DrawArc(DrawingContext dc, Point center, double radius, double startDeg, double endDeg, Color color, double thickness)
    {
        var startRad = startDeg * Math.PI / 180.0;
        var endRad = endDeg * Math.PI / 180.0;
        var start = new Point(center.X + Math.Cos(startRad) * radius, center.Y + Math.Sin(startRad) * radius);
        var end = new Point(center.X + Math.Cos(endRad) * radius, center.Y + Math.Sin(endRad) * radius);
        var geo = new StreamGeometry();
        using (var g = geo.Open())
        {
            g.BeginFigure(start, false, false);
            g.ArcTo(end, new Size(radius, radius), 0, (endDeg - startDeg) > 180, SweepDirection.Clockwise, true, false);
        }
        geo.Freeze();
        dc.DrawGeometry(null, new Pen(new SolidColorBrush(color), thickness), geo);
    }

    private void DrawScannerLid(DrawingContext dc, double cx, double cy, double lidOpen)
    {
        var hingeY = cy - 16.5;
        var leftX = cx - 55.0;
        var rightX = cx + 78.0;
        var openHeight = lidOpen * 35.0;
        var closedDepth = (1.0 - lidOpen) * 21.5;
        var frontY = lidOpen > 0.02 ? (hingeY - openHeight) : (hingeY + closedDepth);
        var topTaper = lidOpen * 6.5;

        if (lidOpen > 0.04 && lidOpen < 0.98)
        {
            var lidShadow = MakePolygon(
                new Point(leftX + 4, hingeY + 2),
                new Point(rightX - 2, hingeY + 2),
                new Point(rightX - 6, hingeY + 2 + (1 - lidOpen) * 16),
                new Point(leftX + 8, hingeY + 2 + (1 - lidOpen) * 16));
            dc.DrawGeometry(new SolidColorBrush(Color.FromArgb((byte)(46 * (1.0 - lidOpen)), 0, 0, 0)), null, lidShadow);
        }

        if (lidOpen > 0.02)
        {
            var lid = MakePolygon(
                new Point(leftX, hingeY),
                new Point(rightX, hingeY),
                new Point(rightX - topTaper, frontY),
                new Point(leftX + topTaper, frontY));
            dc.DrawGeometry(
                new LinearGradientBrush(Color.FromRgb(235, 236, 238), Color.FromRgb(251, 252, 253), 90),
                new Pen(new SolidColorBrush(Color.FromArgb((byte)(isDark ? 86 : 42), 0, 0, 0)), 0.85),
                lid);

            if (openHeight > 14)
            {
                var pad = MakePolygon(
                    new Point(leftX + 12, hingeY - 4),
                    new Point(rightX - 10, hingeY - 4),
                    new Point(rightX - topTaper - 8, frontY + 5),
                    new Point(leftX + topTaper + 10, frontY + 5));
                dc.DrawGeometry(new SolidColorBrush(Color.FromArgb(220, 255, 255, 255)),
                    new Pen(new SolidColorBrush(Color.FromArgb(22, 0, 0, 0)), 0.6), pad);
            }
        }
        else
        {
            var lid = new StreamGeometry();
            using (var g = lid.Open())
            {
                g.BeginFigure(new Point(leftX + 4, hingeY), true, true);
                g.LineTo(new Point(rightX - 4, hingeY), true, true);
                g.QuadraticBezierTo(new Point(rightX + 2, hingeY + 4), new Point(rightX + 3, hingeY + closedDepth - 4), true, true);
                g.QuadraticBezierTo(new Point(rightX + 2, hingeY + closedDepth), new Point(rightX - 3, hingeY + closedDepth), true, true);
                g.LineTo(new Point(leftX + 1, hingeY + closedDepth), true, true);
                g.QuadraticBezierTo(new Point(leftX - 4, hingeY + closedDepth), new Point(leftX - 4, hingeY + closedDepth - 4), true, true);
                g.QuadraticBezierTo(new Point(leftX - 1, hingeY + 3), new Point(leftX + 4, hingeY), true, true);
            }
            lid.Freeze();
            dc.DrawGeometry(
                new LinearGradientBrush(Color.FromRgb(251, 252, 253), Color.FromRgb(233, 235, 238), 90),
                new Pen(new SolidColorBrush(Color.FromArgb((byte)(isDark ? 76 : 40), 0, 0, 0)), 0.85),
                lid);

            var logoCx = (leftX + rightX) * 0.5;
            var logoCy = hingeY + closedDepth * 0.48;
            dc.DrawEllipse(new SolidColorBrush(Color.FromRgb(158, 163, 173)), null, new Point(logoCx, logoCy), 6.5, 3.8);
            var hpFt = MakeText("hp", 6.5, ItalicBoldFace, Brushes.White);
            dc.DrawText(hpFt, new Point(logoCx - hpFt.Width / 2, logoCy - hpFt.Height / 2));
        }
    }

    private static void DrawOpticalScanBeam(DrawingContext dc, double cx, double cy, double progress)
    {
        var minX = cx - 53.0;
        var maxX = cx + 75.0;
        var beamX = minX + progress * (maxX - minX);
        var seamTrailW = Math.Min(38.0, beamX - minX);
        if (seamTrailW > 1)
        {
            var seamBrush = new LinearGradientBrush
            {
                StartPoint = new Point(0, 0.5),
                EndPoint = new Point(1, 0.5),
                GradientStops =
                {
                    new GradientStop(Colors.Transparent, 0),
                    new GradientStop(Color.FromArgb(166, HpBlue.R, HpBlue.G, HpBlue.B), 0.65),
                    new GradientStop(Color.FromRgb(184, 245, 255), 1),
                },
            };
            dc.DrawRoundedRectangle(seamBrush, null, new Rect(beamX - seamTrailW, cy + 2.5, seamTrailW, 4.2), 2, 2);

            var washW = seamTrailW * 0.85;
            var washBrush = new LinearGradientBrush
            {
                StartPoint = new Point(0, 0.5),
                EndPoint = new Point(1, 0.5),
                GradientStops =
                {
                    new GradientStop(Colors.Transparent, 0),
                    new GradientStop(Color.FromArgb(46, HpBlue.R, HpBlue.G, HpBlue.B), 0.6),
                    new GradientStop(Color.FromArgb(92, HpBlue.R, HpBlue.G, HpBlue.B), 1),
                },
            };
            dc.DrawRoundedRectangle(washBrush, null, new Rect(beamX - washW, cy - 15.5, washW, 19.5), 2, 2);
        }
        dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromArgb(230, HpBlue.R, HpBlue.G, HpBlue.B)), null,
            new Rect(beamX - 1.4, cy - 15.5, 2.8, 22.0), 1.4, 1.4);
        dc.DrawEllipse(new SolidColorBrush(Color.FromArgb(242, 191, 247, 255)), null,
            new Point(beamX, cy + 4.5), 5.5, 2.5);
    }

    private static void DrawCopyTouchCue(DrawingContext dc, double cx, double cy, AlignmentPose pose)
    {
        var target = new Point((cx - 71.5) - 0.77 * 6.0, (cy - 14.0) + 0.77 * 18.2 + pose.CopyPress * 1.4);
        var entry = EaseOutCubic(Clamp((pose.CycleTime - 6.08) / 0.24, 0, 1));
        var exit = Clamp((7.05 - pose.CycleTime) / 0.22, 0, 1);
        var alpha = Math.Min(entry, exit);
        if (alpha <= 0.01) return;

        var lift = (1.0 - entry) * 14.0 + (1.0 - pose.CopyPress) * 4.5;
        var ringCenter = new Point(target.X, target.Y - lift);
        var r = 8.0 - pose.CopyPress * 1.6;

        dc.PushOpacity(alpha);
        dc.DrawEllipse(
            new SolidColorBrush(Color.FromArgb((byte)(255 * (0.20 + 0.24 * pose.CopyPress)), HpBlue.R, HpBlue.G, HpBlue.B)),
            new Pen(new SolidColorBrush(Color.FromArgb(235, HpBlue.R, HpBlue.G, HpBlue.B)), 1.5),
            ringCenter, r, r);
        dc.Pop();
    }

    private void DrawAlignmentSheet(DrawingContext dc, Point center, AlignmentPose pose)
    {
        var w = Math.Max(4.0, 72.0 * pose.SheetScaleX);
        var h = Math.Max(10.0, 50.0 * pose.SheetScaleY);

        dc.PushOpacity(pose.SheetAlpha);
        try
        {
            if (pose.SheetLift > 0.02)
            {
                var shadowOffY = 3.0 + pose.SheetLift * 14.0;
                var shadowScale = 1.0 - pose.SheetLift * 0.08;
                var sw = w * shadowScale;
                var sh = h * shadowScale * 0.72;
                var alpha = (byte)(255 * (isDark ? 0.36 : 0.16) * (1.0 - pose.SheetLift * 0.45));
                dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromArgb(alpha, 0, 0, 0)), null,
                    new Rect(center.X - sw / 2, center.Y + shadowOffY - sh / 2, sw, sh), 3, 3);
            }

            dc.PushTransform(new TranslateTransform(center.X, center.Y));
            dc.PushTransform(new RotateTransform(pose.SheetRotation));
            try
            {
                var rect = new Rect(-w / 2, -h / 2, w, h);
                var paperFill = pose.SheetFaceDown
                    ? Color.FromRgb(246, 245, 241)
                    : Color.FromRgb(254, 253, 252);
                dc.DrawRoundedRectangle(new SolidColorBrush(paperFill),
                    new Pen(new SolidColorBrush(Color.FromArgb(56, 0, 0, 0)), 0.7), rect, 2.2, 2.2);

                if (w <= 12) return;

                dc.PushOpacity(pose.SheetFaceDown ? 0.11 : 0.95);
                var padX = w * 0.08;
                var padY = h * 0.10;
                var innerW = w - padX * 2;
                var innerH = h - padY * 2;
                var regW = Math.Max(1.6, innerW * 0.045);

                var blackBrush = new SolidColorBrush(InkBlack);
                var blueBrush = new SolidColorBrush(HpBlue);
                var deepBlueBrush = new SolidColorBrush(HpBlueDeep);

                for (var row = 0; row < 4; row++)
                {
                    var ry = rect.Top + padY + row * (innerH / 3.7);
                    var rh = Math.Max(1.8, innerH * 0.13);
                    dc.DrawRectangle(blackBrush, null, new Rect(rect.Left + padX, ry, regW, rh));
                    dc.DrawRectangle(blackBrush, null, new Rect(rect.Right - padX - regW, ry, regW, rh));
                }

                var contentX = rect.Left + padX + regW + w * 0.045;
                var contentW = innerW - (regW + w * 0.045) * 2;
                var topBarY = rect.Top + padY;
                var topBarH = Math.Max(2.2, innerH * 0.14);
                for (var i = 0; i < 5; i++)
                {
                    var bx = contentX + i * (contentW / 5.0);
                    var bw = (contentW / 5.0) * 0.78;
                    dc.DrawRectangle(i % 2 == 0 ? blueBrush : blackBrush, null, new Rect(bx, topBarY, bw, topBarH));
                }

                var rowY1 = topBarY + topBarH + innerH * 0.11;
                var rowY2 = rowY1 + innerH * 0.25;
                var blockH = Math.Max(2.4, innerH * 0.17);
                var colStep = contentW / 5.0;
                for (var c = 0; c < 5; c++)
                {
                    var bx = contentX + c * colStep;
                    var bw = colStep * 0.74;
                    dc.DrawRectangle(new SolidColorBrush(Color.FromArgb(224, HpBlue.R, HpBlue.G, HpBlue.B)), null,
                        new Rect(bx, rowY1, bw, blockH));
                    dc.DrawRectangle(deepBlueBrush, null,
                        new Rect(bx + bw * 0.42, rowY1, Math.Max(0.8, bw * 0.18), blockH));
                    dc.DrawRectangle(new SolidColorBrush(Color.FromArgb(230, InkBlack.R, InkBlack.G, InkBlack.B)), null,
                        new Rect(bx, rowY2, bw, blockH));
                    dc.DrawRectangle(new SolidColorBrush(Color.FromArgb(216, 255, 255, 255)), null,
                        new Rect(bx + bw * 0.2, rowY2 + blockH * 0.44, bw * 0.6, Math.Max(0.7, blockH * 0.14)));
                }

                var footY = rect.Bottom - padY - Math.Max(1.8, innerH * 0.10);
                dc.DrawRectangle(new SolidColorBrush(Color.FromArgb(184, HpBlueDeep.R, HpBlueDeep.G, HpBlueDeep.B)), null,
                    new Rect(contentX, footY, contentW * 0.62, Math.Max(1.3, innerH * 0.06)));
                dc.Pop();

                var ax = rect.Right - padX - regW - 1;
                var ay = rect.Bottom - padY;
                var arrow = MakePolygon(new Point(ax, ay), new Point(ax - 4.5, ay), new Point(ax, ay - 4.5));
                dc.DrawGeometry(new SolidColorBrush(pose.SheetFaceDown
                    ? Color.FromArgb(210, HpBlue.R, HpBlue.G, HpBlue.B)
                    : Color.FromArgb(235, CoralMark.R, CoralMark.G, CoralMark.B)), null, arrow);
            }
            finally
            {
                dc.Pop();
                dc.Pop();
            }
        }
        finally
        {
            dc.Pop();
        }
    }

    private void RenderQuality(DrawingContext dc, double w, double h)
    {
        const double cycle = 7.5;
        var t = ((elapsedSeconds % cycle) + cycle) % cycle;
        var tier = Math.Min(2, (int)(t / 2.5));
        var seg = t / 2.5;
        var idx = Math.Min(2, (int)seg);
        var local = seg - idx;
        double loupePos;
        if (local < 0.72) loupePos = idx;
        else
        {
            var glide = EaseInOutCubic((local - 0.72) / 0.28);
            loupePos = idx < 2 ? idx + glide : 2.0 * (1.0 - glide);
        }

        var emerald = isDark ? EmeraldDark : EmeraldLight;
        var amber = isDark ? AmberDark : AmberLight;
        var accents = new[] { HpBlue, emerald, MagentaColor };
        var names = new[] { "草稿 · 300 dpi", "正常 · 600 dpi (默认)", "最佳 · 1200 dpi" };
        var notes = new[] { "极速省墨 -30% · 适合讲义草稿", "默认彩打 · 4× 清晰度 · 论文/PPT", "物理喷头极限 · 细线彩图/照片" };

        const double marginX = 14;
        const double gap = 8;
        var cardW = (w - marginX * 2 - gap * 2) / 3.0;
        const double cardY = 34;
        const double cardH = 78;

        for (var i = 0; i < 3; i++)
        {
            var dist = Math.Abs(loupePos - i);
            var focus = Math.Max(0.0, 1.0 - Math.Min(1.0, dist));
            var rect = new Rect(marginX + i * (cardW + gap), cardY - focus * 3.0, cardW, cardH + focus * 4.0);

            dc.DrawRoundedRectangle(
                new SolidColorBrush(isDark ? Color.FromRgb(33, 41, 54) : Color.FromRgb(254, 253, 251)),
                new Pen(new SolidColorBrush(focus > 0.4
                    ? Color.FromArgb(210, accents[i].R, accents[i].G, accents[i].B)
                    : (isDark ? Color.FromArgb(26, 255, 255, 255) : Color.FromArgb(26, 0, 0, 0))),
                    focus > 0.4 ? 1.4 : 0.8),
                rect, 8, 8);

            var swatch = new Rect(rect.Left + 8, rect.Top + 10, rect.Width - 16, 24);
            dc.DrawRoundedRectangle(
                new SolidColorBrush(isDark ? Color.FromArgb(72, 0, 0, 0) : Color.FromRgb(240, 237, 232)),
                null, swatch, 4, 4);

            var cols = i == 0 ? 7 : i == 1 ? 11 : 16;
            var rows = i == 0 ? 2 : i == 1 ? 3 : 4;
            var dotR = i == 0 ? 1.55 : i == 1 ? 1.15 : 0.82;
            const double padS = 4;
            for (var r = 0; r < rows; r++)
            {
                for (var c = 0; c < cols; c++)
                {
                    var dx = swatch.Left + padS + (swatch.Width - padS * 2) * (c / (double)Math.Max(1, cols - 1));
                    var dy = swatch.Top + padS + (swatch.Height - padS * 2) * (r / (double)Math.Max(1, rows - 1));
                    var baseCol = (c + r) % 4 == 0 ? HpBlue
                        : (c + r) % 4 == 1 ? MagentaColor
                        : (c + r) % 4 == 2 ? amber
                        : (isDark ? Color.FromRgb(218, 224, 232) : InkBlack);
                    var alpha = (byte)(255 * (0.55 + 0.45 * focus));
                    dc.DrawEllipse(new SolidColorBrush(Color.FromArgb(alpha, baseCol.R, baseCol.G, baseCol.B)),
                        null, new Point(dx, dy), dotR, dotR);
                }
            }

            dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromArgb(218, accents[i].R, accents[i].G, accents[i].B)), null,
                new Rect(rect.Left + 8, swatch.Bottom + 8, rect.Width * 0.44, 3.5), 1.5, 1.5);
            dc.DrawRoundedRectangle(new SolidColorBrush(isDark ? Color.FromArgb(72, 255, 255, 255) : Color.FromArgb(66, InkBlack.R, InkBlack.G, InkBlack.B)), null,
                new Rect(rect.Left + 8, swatch.Bottom + 15, rect.Width * 0.52, 2.5), 1.2, 1.2);
            dc.DrawRoundedRectangle(new SolidColorBrush(isDark ? Color.FromArgb(42, 255, 255, 255) : Color.FromArgb(42, InkBlack.R, InkBlack.G, InkBlack.B)), null,
                new Rect(rect.Left + 8, swatch.Bottom + 21, rect.Width * 0.36, 2.5), 1.2, 1.2);

            var dpiTag = i == 0 ? "300" : (i == 1 ? "600" : "1200");
            var dpiBrush = new SolidColorBrush(focus > 0.4
                ? accents[i]
                : (isDark ? Color.FromArgb(145, 166, 181, 201) : Color.FromArgb(150, 87, 97, 112)));
            var dpiFt = MakeText(dpiTag, 11, MonoBoldFace, dpiBrush);
            dc.DrawText(dpiFt, new Point(rect.Right - 8 - dpiFt.Width, rect.Bottom - 19));
        }

        var loupeX = marginX + cardW * 0.5 + loupePos * (cardW + gap);
        var loupeCenter = new Point(loupeX, cardY + 22);
        dc.DrawEllipse(
            new SolidColorBrush(Color.FromArgb(26, accents[tier].R, accents[tier].G, accents[tier].B)),
            new Pen(new SolidColorBrush(Color.FromArgb(235, accents[tier].R, accents[tier].G, accents[tier].B)), 1.8),
            loupeCenter, 15.5, 15.5);

        dc.DrawEllipse(new SolidColorBrush(accents[tier]), null, new Point(14, 15), 3, 3);
        var titleFt = MakeText(names[tier], 10, SemiBoldFace,
            new SolidColorBrush(isDark ? Color.FromArgb(235, 255, 255, 255) : InkBlack));
        dc.DrawText(titleFt, new Point(22, 8.5));

        var kgrayFt = MakeText("KGray 纯黑省彩墨", 9, SemiBoldFace,
            new SolidColorBrush(isDark ? Color.FromRgb(166, 181, 201) : Color.FromRgb(87, 97, 112)));
        dc.DrawText(kgrayFt, new Point(w - kgrayFt.Width - 10, 9.5));

        var noteFt = MakeText(notes[tier], 9.8, SemiBoldFace,
            new SolidColorBrush(isDark ? Color.FromArgb(210, 255, 255, 255) : Color.FromArgb(200, InkBlack.R, InkBlack.G, InkBlack.B)));
        var noteRect = new Rect((w - noteFt.Width - 18) / 2, h - 27, noteFt.Width + 18, 20);
        dc.DrawRoundedRectangle(
            new SolidColorBrush(isDark ? Color.FromArgb(92, 0, 0, 0) : Color.FromArgb(212, 255, 255, 255)),
            null, noteRect, 10, 10);
        dc.DrawText(noteFt, new Point(noteRect.Left + 9, noteRect.Top + (noteRect.Height - noteFt.Height) / 2));
    }

    private static StreamGeometry MakePolygon(params Point[] pts)
    {
        var geo = new StreamGeometry();
        using (var ctx = geo.Open())
        {
            ctx.BeginFigure(pts[0], true, true);
            for (var i = 1; i < pts.Length; i++) ctx.LineTo(pts[i], true, true);
        }
        geo.Freeze();
        return geo;
    }

    private FormattedText MakeText(string text, double size, Typeface face, Brush brush) =>
        new(text, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, face, size, brush,
            VisualTreeHelper.GetDpi(this).PixelsPerDip);

    private static double Clamp(double v, double lo, double hi) => Math.Max(lo, Math.Min(hi, v));
    private static double EaseInQuad(double x) { var c = Clamp(x, 0, 1); return c * c; }
    private static double EaseInCubic(double x) { var c = Clamp(x, 0, 1); return c * c * c; }
    private static double EaseOutCubic(double x) { var c = Clamp(x, 0, 1); return 1 - Math.Pow(1 - c, 3); }
    private static double EaseOutQuint(double x) { var c = Clamp(x, 0, 1); return 1 - Math.Pow(1 - c, 5); }
    private static double EaseInOutCubic(double x) { var c = Clamp(x, 0, 1); return c < 0.5 ? 4 * c * c * c : 1 - Math.Pow(-2 * c + 2, 3) / 2; }
    private static double EaseInOutQuart(double x) { var c = Clamp(x, 0, 1); return c < 0.5 ? 8 * c * c * c * c : 1 - Math.Pow(-2 * c + 2, 4) / 2; }
    private static double EaseInOutSine(double x) { var c = Clamp(x, 0, 1); return -(Math.Cos(Math.PI * c) - 1) / 2; }
    private static double EaseOutBack(double x, double overshoot = 1.2)
    {
        var c = Clamp(x, 0, 1);
        var c3 = overshoot + 1;
        return 1 + c3 * Math.Pow(c - 1, 3) + overshoot * Math.Pow(c - 1, 2);
    }
}

public sealed class AlignmentGuideControl : Border
{
    private readonly AlignmentGuideStage stage = new() { Height = 148 };
    private readonly Border urgentBadge;
    private readonly TextBlock titleText;
    private readonly TextBlock subtitleText;
    private readonly Button alignTabBtn;
    private readonly Button qualityTabBtn;
    private readonly Button collapseBtn;
    private readonly Border[] stepCircles = new Border[3];
    private readonly TextBlock[] stepLabels = new TextBlock[3];
    private readonly Border[] stepTracks = new Border[3];
    private readonly Border[] stepFills = new Border[3];
    private readonly DispatcherTimer timer;
    private DateTimeOffset timelineOrigin = DateTimeOffset.UtcNow;
    private double phaseOffset;

    private bool calibrationNeeded;
    private bool isDark;
    private Brush secondaryBrush = Brushes.Gray;
    private Brush primaryBrush = Brushes.Black;
    private readonly Brush hpBlueBrush = Frozen(Color.FromRgb(0, 150, 214));
    private readonly Brush emeraldDarkBrush = Frozen(Color.FromRgb(54, 214, 156));
    private readonly Brush emeraldLightBrush = Frozen(Color.FromRgb(15, 148, 99));
    private readonly Brush amberBrush = Frozen(Color.FromRgb(250, 184, 82));

    public event Action? DismissRequested;

    public AlignmentGuideControl()
    {
        CornerRadius = new CornerRadius(14);
        BorderThickness = new Thickness(1);
        Padding = new Thickness(11);

        var root = new StackPanel();

        var header = new Grid { Margin = new Thickness(0, 0, 0, 9) };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var urgentStack = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        urgentStack.Children.Add(new System.Windows.Shapes.Ellipse { Width = 6, Height = 6, Fill = amberBrush, Margin = new Thickness(0, 0, 4, 0) });
        urgentStack.Children.Add(new TextBlock { Text = "需对齐", FontSize = 9.5, FontWeight = FontWeights.Bold, Foreground = amberBrush, TextWrapping = TextWrapping.NoWrap });
        urgentBadge = new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(6.5, 2, 6.5, 2),
            Margin = new Thickness(0, 0, 6, 0),
            Background = Frozen(Color.FromArgb(40, 250, 184, 82)),
            Child = urgentStack,
            Visibility = Visibility.Collapsed,
        };
        Grid.SetColumn(urgentBadge, 0);
        header.Children.Add(urgentBadge);

        titleText = new TextBlock
        {
            Text = "HP 4926 校准与画质指南",
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
            TextWrapping = TextWrapping.NoWrap,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        Grid.SetColumn(titleText, 1);
        header.Children.Add(titleText);

        var tabHost = new Border
        {
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(2),
            Background = Frozen(Color.FromArgb(18, 128, 128, 128)),
            Margin = new Thickness(6, 0, 0, 0),
        };
        var tabRow = new StackPanel { Orientation = Orientation.Horizontal };
        alignTabBtn = MakeTabButton("喷头对齐", 0);
        qualityTabBtn = MakeTabButton("彩打与画质", 1);
        tabRow.Children.Add(alignTabBtn);
        tabRow.Children.Add(qualityTabBtn);
        tabHost.Child = tabRow;
        Grid.SetColumn(tabHost, 2);
        header.Children.Add(tabHost);

        collapseBtn = new Button
        {
            Content = "▴",
            Width = 20,
            Height = 20,
            Padding = new Thickness(0),
            FontSize = 11,
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            Cursor = Cursors.Hand,
            Margin = new Thickness(4, 0, 0, 0),
            ToolTip = "收起引导",
        };
        collapseBtn.Click += (_, _) => DismissRequested?.Invoke();
        Grid.SetColumn(collapseBtn, 3);
        header.Children.Add(collapseBtn);

        root.Children.Add(header);

        stage.Margin = new Thickness(0, 0, 0, 8);
        root.Children.Add(stage);

        var stepsGrid = new Grid { Margin = new Thickness(0, 0, 0, 7) };
        for (var i = 0; i < 3; i++)
        {
            if (i > 0) stepsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(6) });
            stepsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var stepIdx = i;
            var colIndex = i * 2;
            var sp = new StackPanel { Cursor = Cursors.Hand, Background = Brushes.Transparent };
            sp.MouseLeftButtonUp += (_, _) => JumpToStep(stepIdx);

            var labelRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 3.5) };
            var numText = new TextBlock
            {
                Text = (i + 1).ToString(),
                FontSize = 8.5,
                FontWeight = FontWeights.Bold,
                Foreground = Brushes.White,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                TextWrapping = TextWrapping.NoWrap,
            };
            stepCircles[i] = new Border
            {
                Width = 13.5,
                Height = 13.5,
                CornerRadius = new CornerRadius(6.75),
                Margin = new Thickness(0, 0, 4, 0),
                Child = numText,
            };
            stepLabels[i] = new TextBlock
            {
                FontSize = 9.5,
                VerticalAlignment = VerticalAlignment.Center,
                TextWrapping = TextWrapping.NoWrap,
                TextTrimming = TextTrimming.CharacterEllipsis,
            };
            labelRow.Children.Add(stepCircles[i]);
            labelRow.Children.Add(stepLabels[i]);
            sp.Children.Add(labelRow);

            stepFills[i] = new Border { Height = 2.5, CornerRadius = new CornerRadius(1.25), HorizontalAlignment = HorizontalAlignment.Left, Width = 0 };
            stepTracks[i] = new Border { Height = 2.5, CornerRadius = new CornerRadius(1.25), Child = stepFills[i] };
            sp.Children.Add(stepTracks[i]);

            Grid.SetColumn(sp, colIndex);
            stepsGrid.Children.Add(sp);
        }
        root.Children.Add(stepsGrid);

        subtitleText = new TextBlock
        {
            FontSize = 9.8,
            TextWrapping = TextWrapping.NoWrap,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        root.Children.Add(subtitleText);

        Child = root;

        timer = new DispatcherTimer(DispatcherPriority.Render)
        {
            Interval = TimeSpan.FromMilliseconds(16),
        };
        timer.Tick += (_, _) => TickAnimation();
        IsVisibleChanged += (_, _) =>
        {
            if (IsVisible) { TickAnimation(); timer.Start(); }
            else timer.Stop();
        };

        UpdateStepCopy("");
        UpdateTabStyles();
    }

    public void ApplyTheme(bool dark, Brush primary, Brush secondary)
    {
        isDark = dark;
        primaryBrush = primary;
        secondaryBrush = secondary;
        stage.IsDarkTheme = dark;
        Background = Frozen(dark ? Color.FromRgb(22, 27, 36) : Color.FromRgb(244, 245, 249));
        BorderBrush = Frozen(calibrationNeeded
            ? Color.FromArgb(115, 250, 184, 82)
            : (dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(24, 0, 0, 0)));
        titleText.Foreground = primary;
        subtitleText.Foreground = secondary;
        collapseBtn.Foreground = secondary;
        var track = Frozen(dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(26, 0, 0, 0));
        for (var i = 0; i < 3; i++) stepTracks[i].Background = track;
        UpdateTabStyles();
    }

    public void UpdateState(bool needed, string title, string subtitle)
    {
        var becameNeeded = needed && !calibrationNeeded;
        calibrationNeeded = needed;
        if (becameNeeded)
        {
            stage.Mode = 0;
            JumpToStep(0);
        }

        urgentBadge.Visibility = needed ? Visibility.Visible : Visibility.Collapsed;
        collapseBtn.Visibility = needed ? Visibility.Collapsed : Visibility.Visible;
        titleText.Text = needed
            ? (string.IsNullOrWhiteSpace(title) ? "HP 4926 喷头光学对齐" : title)
            : "HP 4926 校准与画质指南";
        BorderBrush = Frozen(needed
            ? Color.FromArgb(115, 250, 184, 82)
            : (isDark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(24, 0, 0, 0)));
        UpdateStepCopy(subtitle);
        UpdateTabStyles();
    }

    private void JumpToStep(int stepIndex)
    {
        timelineOrigin = DateTimeOffset.UtcNow;
        phaseOffset = stepIndex * (stage.Mode == 0 ? 3.0 : 2.5) + 0.02;
        TickAnimation();
    }

    private Button MakeTabButton(string label, int targetMode)
    {
        var btn = new Button
        {
            Content = label,
            Padding = new Thickness(7, 2.5, 7, 2.5),
            FontSize = 9.5,
            BorderThickness = new Thickness(0),
            Cursor = Cursors.Hand,
        };
        btn.Template = CreatePillTemplate();
        btn.Click += (_, _) =>
        {
            stage.Mode = targetMode;
            JumpToStep(0);
            UpdateTabStyles();
            UpdateStepCopy("");
        };
        return btn;
    }

    private static ControlTemplate CreatePillTemplate()
    {
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.CornerRadiusProperty, new CornerRadius(8));
        border.SetBinding(Border.BackgroundProperty, new System.Windows.Data.Binding("Background") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        border.SetBinding(Border.PaddingProperty, new System.Windows.Data.Binding("Padding") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        var presenter = new FrameworkElementFactory(typeof(ContentPresenter));
        presenter.SetValue(HorizontalAlignmentProperty, HorizontalAlignment.Center);
        presenter.SetValue(VerticalAlignmentProperty, VerticalAlignment.Center);
        border.AppendChild(presenter);
        return new ControlTemplate(typeof(Button)) { VisualTree = border };
    }

    private void UpdateTabStyles()
    {
        var activeBg = Frozen(isDark ? Color.FromArgb(210, 0, 150, 214) : Color.FromRgb(0, 142, 204));
        alignTabBtn.Background = stage.Mode == 0 ? activeBg : Brushes.Transparent;
        alignTabBtn.Foreground = stage.Mode == 0 ? Brushes.White : secondaryBrush;
        qualityTabBtn.Background = stage.Mode == 1 ? activeBg : Brushes.Transparent;
        qualityTabBtn.Foreground = stage.Mode == 1 ? Brushes.White : secondaryBrush;
    }

    private void UpdateStepCopy(string customSubtitle)
    {
        if (stage.Mode == 0)
        {
            stepLabels[0].Text = "取下校准页";
            stepLabels[1].Text = "正面朝下靠右前角";
            stepLabels[2].Text = "按左侧复印键";
            subtitleText.Text = calibrationNeeded && !string.IsNullOrWhiteSpace(customSubtitle)
                ? customSubtitle
                : "点击步骤可定位 · 蓝黑校准块朝下贴紧右前角 ◢ 按左侧竖排复印键对齐";
        }
        else
        {
            stepLabels[0].Text = "草稿 300 dpi";
            stepLabels[1].Text = "默认彩打 600";
            stepLabels[2].Text = "最佳 1200 dpi";
            subtitleText.Text = "默认彩色 600 dpi · 打印首选项选「黑白」自动走纯黑墨盒 (KGray) 零耗彩墨";
        }
    }

    private void TickAnimation()
    {
        var elapsed = (DateTimeOffset.UtcNow - timelineOrigin).TotalSeconds + phaseOffset;
        stage.Advance(elapsed);
        var beat = stage.ActiveBeat;
        var p = stage.BeatProgress;
        var doneBrush = isDark ? emeraldDarkBrush : emeraldLightBrush;

        for (var i = 0; i < 3; i++)
        {
            var isDone = stage.Mode == 0 && beat > i;
            var isActive = beat == i;
            var prog = isDone ? 1.0 : (isActive ? p : 0.0);
            stepCircles[i].Background = isDone ? doneBrush : (isActive ? hpBlueBrush : Frozen(Color.FromArgb(36, 128, 128, 128)));
            stepLabels[i].Foreground = isActive ? primaryBrush : secondaryBrush;
            stepLabels[i].FontWeight = isActive ? FontWeights.SemiBold : FontWeights.Medium;
            stepFills[i].Background = isDone ? doneBrush : hpBlueBrush;
            var trackW = stepTracks[i].ActualWidth > 8 ? stepTracks[i].ActualWidth : 104.0;
            stepFills[i].Width = trackW * Math.Clamp(prog, 0, 1);
        }
    }

    private static SolidColorBrush Frozen(Color c)
    {
        var b = new SolidColorBrush(c);
        b.Freeze();
        return b;
    }
}
