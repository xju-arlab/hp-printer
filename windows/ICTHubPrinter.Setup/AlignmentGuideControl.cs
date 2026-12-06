using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace ICTHubPrinter.Setup;

internal sealed class AlignmentGuideStage : FrameworkElement
{
    private static readonly Color CyanColor = Color.FromRgb(46, 212, 245);
    private static readonly Color MagentaColor = Color.FromRgb(242, 97, 173);
    private static readonly Color YellowColor = Color.FromRgb(250, 204, 56);
    private static readonly Color MintColor = Color.FromRgb(64, 222, 168);
    private static readonly Color BlueColor = Color.FromRgb(92, 143, 255);
    private static readonly Color StageDarkColor = Color.FromRgb(11, 16, 24);
    private static readonly Color StageLightColor = Color.FromRgb(19, 27, 40);
    private static readonly Typeface SemiBoldFace = new(
        new FontFamily("Segoe UI Variable Text, Microsoft YaHei UI, Segoe UI"),
        FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
    private static readonly Typeface BoldFace = new(
        new FontFamily("Segoe UI Variable Text, Microsoft YaHei UI, Segoe UI"),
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
            var t = seconds % 6.9;
            ActiveBeat = Math.Min(2, (int)(t / 2.3));
            BeatProgress = (t - ActiveBeat * 2.3) / 2.3;
        }
        else
        {
            var t = seconds % 6.0;
            ActiveBeat = Math.Min(2, (int)(t / 2.0));
            BeatProgress = (t - ActiveBeat * 2.0) / 2.0;
        }
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext dc)
    {
        var w = ActualWidth;
        var h = ActualHeight;
        if (w <= 4 || h <= 4) return;

        var clip = new RectangleGeometry(new Rect(0, 0, w, h), 10, 10);
        dc.PushClip(clip);
        try
        {
            var bg = new SolidColorBrush(isDark ? StageDarkColor : StageLightColor);
            dc.DrawRoundedRectangle(bg, null, new Rect(0, 0, w, h), 10, 10);
            if (mode == 0) RenderAlignment(dc, w, h);
            else RenderQuality(dc, w, h);
        }
        finally
        {
            dc.Pop();
        }
    }

    private void RenderAlignment(DrawingContext dc, double w, double h)
    {
        var beat = ActiveBeat;
        var p = BeatProgress;
        var auraColor = beat == 0 ? CyanColor : (beat == 1 ? BlueColor : MintColor);
        var auraOrigin = new Point(w * (beat == 0 ? 0.28 : beat == 1 ? 0.50 : 0.74), h * 0.48);
        var aura = new RadialGradientBrush
        {
            GradientOrigin = auraOrigin,
            Center = auraOrigin,
            MappingMode = BrushMappingMode.Absolute,
            RadiusX = 140,
            RadiusY = 90,
            GradientStops =
            {
                new GradientStop(Color.FromArgb(72, auraColor.R, auraColor.G, auraColor.B), 0),
                new GradientStop(Color.FromArgb(6, auraColor.R, auraColor.G, auraColor.B), 0.7),
                new GradientStop(Colors.Transparent, 1),
            },
        };
        dc.DrawRectangle(aura, null, new Rect(0, 0, w, h));

        var cx = w * 0.5;
        var cy = h * 0.54;

        // Printer chassis.
        var bodyRect = new Rect(cx - 78, cy - 10, 156, 42);
        dc.DrawRoundedRectangle(
            new SolidColorBrush(Color.FromArgb(28, 255, 255, 255)),
            new Pen(new SolidColorBrush(Color.FromArgb(62, 255, 255, 255)), 1),
            bodyRect, 10, 10);

        // Flatbed glass surface.
        var glassRect = new Rect(cx - 64, cy - 13, 102, 5);
        dc.DrawRoundedRectangle(
            new SolidColorBrush(Color.FromArgb((byte)(beat == 1 ? 140 : 56), CyanColor.R, CyanColor.G, CyanColor.B)),
            null, glassRect, 2, 2);

        // Hinged scanner lid.
        double lidOpen = 0;
        if (beat == 1)
        {
            if (p < 0.30) lidOpen = EaseInOut(p / 0.30);
            else if (p < 0.58) lidOpen = 1.0;
            else if (p < 0.76) lidOpen = 1.0 - EaseInOut((p - 0.58) / 0.18);
        }
        dc.PushTransform(new TranslateTransform(cx - 68, cy - 14));
        dc.PushTransform(new RotateTransform(-26 * lidOpen));
        dc.DrawRoundedRectangle(
            new SolidColorBrush(Color.FromArgb(56, 255, 255, 255)),
            new Pen(new SolidColorBrush(Color.FromArgb(98, 255, 255, 255)), 0.8),
            new Rect(0, -6, 112, 6), 3, 3);
        dc.Pop();
        dc.Pop();

        // Output paper slot.
        dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromArgb(140, 0, 0, 0)), null,
            new Rect(cx - 54, cy + 12, 84, 5), 2.5, 2.5);

        // Copy button + Beat 2 sonar ripples.
        var copyCenter = new Point(cx + 56, cy + 10);
        if (beat == 2)
        {
            for (var ring = 0; ring < 2; ring++)
            {
                var phase = (p * 1.6 + ring * 0.45) % 1.0;
                var r = 7.0 + phase * 18.0;
                var alpha = (byte)Math.Clamp((1.0 - phase) * 190, 0, 255);
                dc.DrawEllipse(null, new Pen(new SolidColorBrush(Color.FromArgb(alpha, MintColor.R, MintColor.G, MintColor.B)), 1.5),
                    copyCenter, r, r);
            }
        }
        dc.DrawEllipse(
            new SolidColorBrush(beat == 2 ? MintColor : Color.FromArgb(56, 255, 255, 255)),
            new Pen(new SolidColorBrush(Color.FromArgb(140, 255, 255, 255)), 0.9),
            copyCenter, 7, 7);

        // Beat 0: Alignment sheet ejects and flips face-down.
        if (beat == 0)
        {
            var eject = EaseInOut(Math.Min(1.0, p / 0.55));
            var lift = p > 0.55 ? EaseInOut((p - 0.55) / 0.45) : 0.0;
            var sheetX = cx - 44 + eject * 4 + 26;
            var sheetY = cy + 14 + eject * 14 - lift * 36;
            DrawAlignmentSheet(dc, new Point(sheetX, sheetY), 1.0 - lift * 0.35, faceDown: lift > 0.55, opacity: 1.0);
        }

        // Beat 1: Sheet slides onto glass and cyan optical beam sweeps across.
        if (beat == 1)
        {
            var place = p < 0.55 ? EaseInOut(Math.Max(0.0, (p - 0.15) / 0.40)) : 1.0;
            var sheetAlpha = p < 0.72 ? 1.0 : Math.Max(0.0, 1.0 - (p - 0.72) / 0.12);
            if (sheetAlpha > 0.02)
            {
                var sheetX = cx - 12 - (1.0 - place) * 40;
                var sheetY = cy - 28 + place * 12;
                DrawAlignmentSheet(dc, new Point(sheetX, sheetY), 0.52, faceDown: true, opacity: sheetAlpha);
            }
            if (p >= 0.72)
            {
                var scan = EaseInOut((p - 0.72) / 0.28);
                var beamX = cx - 60 + scan * 94;
                var trailLeft = Math.Max(cx - 62, beamX - 24);
                var trail = new Rect(trailLeft, cy - 15, Math.Max(2, beamX - trailLeft), 8);
                var trailBrush = new LinearGradientBrush(Colors.Transparent, Color.FromArgb(145, CyanColor.R, CyanColor.G, CyanColor.B), 0);
                dc.DrawRoundedRectangle(trailBrush, null, trail, 3, 3);
                dc.DrawRoundedRectangle(new SolidColorBrush(CyanColor), null,
                    new Rect(beamX - 1.5, cy - 17, 3, 12), 1.5, 1.5);
            }
        }

        // Beat 2 floating completion pill.
        if (beat == 2 && p > 0.35)
        {
            var show = EaseInOut(Math.Min(1.0, (p - 0.35) / 0.25));
            var pillY = 18 + (1.0 - show) * 8;
            var pillRect = new Rect(w - 104, pillY, 92, 22);
            dc.PushOpacity(show);
            dc.DrawRoundedRectangle(
                new SolidColorBrush(Color.FromArgb(42, MintColor.R, MintColor.G, MintColor.B)),
                new Pen(new SolidColorBrush(Color.FromArgb(120, MintColor.R, MintColor.G, MintColor.B)), 0.9),
                pillRect, 11, 11);
            var ft = MakeText("✓ 自动光学对齐", 10, BoldFace, new SolidColorBrush(MintColor));
            dc.DrawText(ft, new Point(pillRect.Left + (pillRect.Width - ft.Width) / 2, pillRect.Top + (pillRect.Height - ft.Height) / 2));
            dc.Pop();
        }

        // Top-left kinetic step pill.
        var tagText = beat == 0 ? "01 取出校准页" : beat == 1 ? "02 正面朝下放玻璃" : "03 按机身复印键";
        var tagFt = MakeText(tagText, 9.5, SemiBoldFace, new SolidColorBrush(Color.FromArgb(228, 255, 255, 255)));
        var tagRect = new Rect(8, 8, tagFt.Width + 16, 20);
        dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromArgb(26, 255, 255, 255)), null, tagRect, 10, 10);
        dc.DrawText(tagFt, new Point(tagRect.Left + 8, tagRect.Top + (tagRect.Height - tagFt.Height) / 2));
    }

    private void RenderQuality(DrawingContext dc, double w, double h)
    {
        var tier = ActiveBeat;
        var tiers = new (string Title, string Dpi, string Desc, Color Accent)[]
        {
            ("草稿", "300 dpi", "省墨 -30% 极速", CyanColor),
            ("正常", "600 dpi", "默认彩打 · 4×锐度", MintColor),
            ("最佳", "1200 dpi", "细线彩图物理极限", MagentaColor),
        };
        var activeColor = tiers[tier].Accent;
        var auraCenter = new Point(w * (0.22 + tier * 0.28), h * 0.5);
        var aura = new RadialGradientBrush
        {
            GradientOrigin = auraCenter,
            Center = auraCenter,
            MappingMode = BrushMappingMode.Absolute,
            RadiusX = 125,
            RadiusY = 85,
            GradientStops =
            {
                new GradientStop(Color.FromArgb(62, activeColor.R, activeColor.G, activeColor.B), 0),
                new GradientStop(Colors.Transparent, 1),
            },
        };
        dc.DrawRectangle(aura, null, new Rect(0, 0, w, h));

        const double padX = 10;
        const double gap = 8;
        var cardW = (w - padX * 2 - gap * 2) / 3.0;
        var cardH = 74.0;
        var top = (h - cardH) / 2.0;

        for (var i = 0; i < 3; i++)
        {
            var item = tiers[i];
            var active = i == tier;
            var rect = new Rect(padX + i * (cardW + gap), active ? top - 2 : top + 1, cardW, active ? cardH + 4 : cardH - 2);
            dc.DrawRoundedRectangle(
                new SolidColorBrush(Color.FromArgb((byte)(active ? 36 : 14), 255, 255, 255)),
                new Pen(new SolidColorBrush(active ? Color.FromArgb(190, item.Accent.R, item.Accent.G, item.Accent.B) : Color.FromArgb(24, 255, 255, 255)), 1),
                rect, 8, 8);
            dc.DrawEllipse(new SolidColorBrush(item.Accent), null, new Point(rect.Left + 12, rect.Top + 16), 3, 3);
            var titleFt = MakeText(item.Title, 11, BoldFace, Brushes.White);
            dc.DrawText(titleFt, new Point(rect.Left + 20, rect.Top + 9));
            var dpiFt = MakeText(item.Dpi, 10, SemiBoldFace, new SolidColorBrush(item.Accent));
            dc.DrawText(dpiFt, new Point(rect.Left + 10, rect.Top + 29));
            var descFt = MakeText(item.Desc, 9, SemiBoldFace, new SolidColorBrush(Color.FromArgb(180, 255, 255, 255)));
            dc.DrawText(descFt, new Point(rect.Left + 10, rect.Top + 48));
        }
    }

    private static void DrawAlignmentSheet(DrawingContext dc, Point center, double scaleY, bool faceDown, double opacity)
    {
        var w = 48.0;
        var h = Math.Max(8.0, 28.0 * scaleY);
        var rect = new Rect(center.X - w / 2, center.Y - h / 2, w, h);
        dc.PushOpacity(opacity);
        dc.DrawRoundedRectangle(
            new SolidColorBrush(faceDown ? Color.FromArgb(212, 255, 255, 255) : Colors.White),
            new Pen(new SolidColorBrush(Color.FromArgb(46, 0, 0, 0)), 0.7),
            rect, 3, 3);
        if (!faceDown && h > 14)
        {
            var colors = new[] { CyanColor, MagentaColor, YellowColor, Color.FromRgb(30, 41, 56) };
            for (var i = 0; i < colors.Length; i++)
            {
                dc.DrawRoundedRectangle(new SolidColorBrush(colors[i]), null,
                    new Rect(rect.Left + 6 + i * 9.5, rect.Top + 6, 6.5, h - 12), 1.5, 1.5);
            }
        }
        dc.Pop();
    }

    private FormattedText MakeText(string text, double size, Typeface face, Brush brush) =>
        new(text, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, face, size, brush,
            VisualTreeHelper.GetDpi(this).PixelsPerDip);

    private static double EaseInOut(double x)
    {
        var c = Math.Clamp(x, 0, 1);
        return c < 0.5 ? 2 * c * c : 1 - Math.Pow(-2 * c + 2, 2) / 2;
    }
}

public sealed class AlignmentGuideControl : Border
{
    private readonly AlignmentGuideStage stage = new() { Height = 112 };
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
    private readonly DateTimeOffset start = DateTimeOffset.UtcNow;

    private bool calibrationNeeded;
    private bool isDark;
    private Brush secondaryBrush = Brushes.Gray;
    private Brush primaryBrush = Brushes.Black;
    private readonly Brush cyanBrush = Frozen(Color.FromRgb(46, 212, 245));
    private readonly Brush mintBrush = Frozen(Color.FromRgb(64, 222, 168));
    private readonly Brush amberBrush = Frozen(Color.FromRgb(255, 186, 87));

    public event Action? DismissRequested;

    public AlignmentGuideControl()
    {
        CornerRadius = new CornerRadius(13);
        BorderThickness = new Thickness(1);
        Padding = new Thickness(11);

        var root = new StackPanel();

        // Top Header Row
        var header = new Grid { Margin = new Thickness(0, 0, 0, 9) };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var urgentStack = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        urgentStack.Children.Add(new System.Windows.Shapes.Ellipse { Width = 6, Height = 6, Fill = amberBrush, Margin = new Thickness(0, 0, 4, 0) });
        urgentStack.Children.Add(new TextBlock { Text = "需要操作", FontSize = 10, FontWeight = FontWeights.Bold, Foreground = amberBrush, TextWrapping = TextWrapping.NoWrap });
        urgentBadge = new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(7, 2, 7, 2),
            Margin = new Thickness(0, 0, 6, 0),
            Background = Frozen(Color.FromArgb(40, 255, 186, 87)),
            Child = urgentStack,
            Visibility = Visibility.Collapsed,
        };
        Grid.SetColumn(urgentBadge, 0);
        header.Children.Add(urgentBadge);

        titleText = new TextBlock
        {
            Text = "打印与校准动画引导",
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

        // Stage Canvas
        stage.Margin = new Thickness(0, 0, 0, 8);
        root.Children.Add(stage);

        // 3-Step Kinetic Progress Strip
        var stepsGrid = new Grid { Margin = new Thickness(0, 0, 0, 7) };
        for (var i = 0; i < 3; i++)
        {
            if (i > 0) stepsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(6) });
            stepsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var colIndex = i * 2;
            var sp = new StackPanel();
            var labelRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 3) };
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
                Width = 13,
                Height = 13,
                CornerRadius = new CornerRadius(6.5),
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
            FontSize = 10,
            TextWrapping = TextWrapping.NoWrap,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        root.Children.Add(subtitleText);

        Child = root;

        timer = new DispatcherTimer(DispatcherPriority.Render)
        {
            Interval = TimeSpan.FromMilliseconds(33),
        };
        timer.Tick += (_, _) => TickAnimation();
        IsVisibleChanged += (_, _) =>
        {
            if (IsVisible) { TickAnimation(); timer.Start(); }
            else timer.Stop();
        };

        UpdateTabStyles();
    }

    public void ApplyTheme(bool dark, Brush primary, Brush secondary)
    {
        isDark = dark;
        primaryBrush = primary;
        secondaryBrush = secondary;
        stage.IsDarkTheme = dark;
        Background = Frozen(dark ? Color.FromRgb(21, 29, 40) : Color.FromRgb(236, 242, 251));
        BorderBrush = Frozen(calibrationNeeded
            ? Color.FromArgb(120, 255, 186, 87)
            : Color.FromArgb(65, 46, 212, 245));
        titleText.Foreground = primary;
        subtitleText.Foreground = secondary;
        collapseBtn.Foreground = secondary;
        var track = Frozen(dark ? Color.FromArgb(30, 255, 255, 255) : Color.FromArgb(26, 0, 0, 0));
        for (var i = 0; i < 3; i++) stepTracks[i].Background = track;
        UpdateTabStyles();
    }

    public void UpdateState(bool needed, string title, string subtitle)
    {
        var becameNeeded = needed && !calibrationNeeded;
        calibrationNeeded = needed;
        if (becameNeeded) stage.Mode = 0;

        urgentBadge.Visibility = needed ? Visibility.Visible : Visibility.Collapsed;
        collapseBtn.Visibility = needed ? Visibility.Collapsed : Visibility.Visible;
        titleText.Text = needed
            ? (string.IsNullOrWhiteSpace(title) ? "新墨盒喷头对齐引导" : title)
            : "打印与校准动画引导";
        BorderBrush = Frozen(needed
            ? Color.FromArgb(120, 255, 186, 87)
            : Color.FromArgb(65, 46, 212, 245));
        UpdateStepCopy(subtitle);
        UpdateTabStyles();
    }

    private Button MakeTabButton(string label, int targetMode)
    {
        var btn = new Button
        {
            Content = label,
            Padding = new Thickness(7, 2, 7, 2),
            FontSize = 9.5,
            BorderThickness = new Thickness(0),
            Cursor = Cursors.Hand,
        };
        btn.Template = CreatePillTemplate();
        btn.Click += (_, _) =>
        {
            stage.Mode = targetMode;
            UpdateTabStyles();
            UpdateStepCopy("");
            TickAnimation();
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
        var activeBg = Frozen(isDark ? Color.FromArgb(90, 46, 212, 245) : Color.FromRgb(15, 140, 180));
        alignTabBtn.Background = stage.Mode == 0 ? activeBg : Brushes.Transparent;
        alignTabBtn.Foreground = stage.Mode == 0 ? Brushes.White : secondaryBrush;
        qualityTabBtn.Background = stage.Mode == 1 ? activeBg : Brushes.Transparent;
        qualityTabBtn.Foreground = stage.Mode == 1 ? Brushes.White : secondaryBrush;
    }

    private void UpdateStepCopy(string customSubtitle)
    {
        if (stage.Mode == 0)
        {
            stepLabels[0].Text = "取校准页";
            stepLabels[1].Text = "正面朝下放玻璃";
            stepLabels[2].Text = "按机身复印键";
            subtitleText.Text = calibrationNeeded && !string.IsNullOrWhiteSpace(customSubtitle)
                ? customSubtitle
                : "换新墨盒后放上校准页按复印键即可对齐 · 也可按机身 × 键跳过";
        }
        else
        {
            stepLabels[0].Text = "默认彩打 600dpi";
            stepLabels[1].Text = "黑白纯黑省彩墨";
            stepLabels[2].Text = "1200dpi 极限";
            subtitleText.Text = "在 Ctrl+P 打印首选项选择草稿/正常/最佳 · 黑白自动走纯黑墨盒";
        }
    }

    private void TickAnimation()
    {
        stage.Advance((DateTimeOffset.UtcNow - start).TotalSeconds);
        var beat = stage.ActiveBeat;
        var p = stage.BeatProgress;
        for (var i = 0; i < 3; i++)
        {
            var isDone = stage.Mode == 0 && beat > i;
            var isActive = stage.Mode == 0 ? beat == i : (i == 0 ? beat == 1 : i == 1 ? beat == 0 : beat == 2);
            var prog = isDone ? 1.0 : (isActive ? p : 0.0);
            stepCircles[i].Background = isDone ? mintBrush : (isActive ? cyanBrush : Frozen(Color.FromArgb(40, 128, 128, 128)));
            stepLabels[i].Foreground = isActive ? primaryBrush : secondaryBrush;
            stepLabels[i].FontWeight = isActive ? FontWeights.SemiBold : FontWeights.Medium;
            stepFills[i].Background = isDone ? mintBrush : cyanBrush;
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
