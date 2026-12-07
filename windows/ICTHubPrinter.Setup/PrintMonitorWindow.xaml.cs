using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;
using System.Windows.Threading;
using Microsoft.Win32;

namespace ICTHubPrinter.Setup;

public partial class PrintMonitorWindow : Window
{
    private static readonly TimeZoneInfo BeijingZone = ResolveBeijingTimeZone();

    private readonly PrintMonitorController controller;
    private readonly DoubleAnimation spinAnimation;
    private readonly DispatcherTimer paperAlertTimer;
    private readonly DateTimeOffset paperAlertStart = DateTimeOffset.UtcNow;
    private bool spinning;
    private int? currentJobId;
    private bool allowClose;
    private bool hasBeenPositioned;
    private bool isDark;
    private PrintMonitorViewState? lastState;

    // Theme palette matching macOS PrintMonitorView.swift.
    private Brush cardBg = Brushes.White;
    private Brush cardBorder = Brushes.LightGray;
    private Brush surfaceBg = Brushes.WhiteSmoke;
    private Brush primaryText = Brushes.Black;
    private Brush secondaryText = Brushes.Gray;
    private Brush accentBrush = Brushes.DodgerBlue;
    private Brush mintBrush = Brushes.MediumSeaGreen;
    private Brush amberBrush = Brushes.DarkOrange;
    private Brush trackBrush = Brushes.LightGray;
    private Brush inkBlackBrush = Brushes.DimGray;
    private Brush inkCyanBrush = Brushes.DeepSkyBlue;
    private Brush inkMagentaBrush = Brushes.DeepPink;
    private Brush inkYellowBrush = Brushes.Goldenrod;

    internal PrintMonitorWindow(PrintMonitorController owner)
    {
        controller = owner;
        InitializeComponent();

        spinAnimation = new DoubleAnimation(0, 360, new Duration(TimeSpan.FromSeconds(1.7)))
        {
            RepeatBehavior = RepeatBehavior.Forever,
        };

        paperAlertTimer = new DispatcherTimer(DispatcherPriority.Render)
        {
            Interval = TimeSpan.FromMilliseconds(16),
        };
        paperAlertTimer.Tick += (_, _) => TickPaperAlertOverlay();

        GuideCard.DismissRequested += () => controller.DismissGuide();
        ApplyTheme();
        SystemEvents.UserPreferenceChanged += OnUserPreferenceChanged;
        SizeChanged += (_, _) =>
        {
            if (IsVisible) AnchorBottomRight();
        };
        Closing += (_, e) =>
        {
            if (!allowClose)
            {
                e.Cancel = true;
                controller.ClosePanel();
            }
        };
        Closed += (_, _) =>
        {
            paperAlertTimer.Stop();
            SystemEvents.UserPreferenceChanged -= OnUserPreferenceChanged;
        };
    }

    public void ShowWithoutStealingFocus()
    {
        ApplyTheme();
        Show();
        AnchorBottomRight(force: !hasBeenPositioned);
        hasBeenPositioned = true;
    }

    public void ForceClose()
    {
        allowClose = true;
        Close();
    }

    internal void Render(PrintMonitorViewState state)
    {
        lastState = state;
        currentJobId = state.CurrentJob?.JobId;

        RenderTaskCard(state);
        RenderGuide(state);
        RenderRecoveryAndCamera(state);
        RenderTelemetry(state.Telemetry);
        RenderQueue(state);

        if (!string.IsNullOrWhiteSpace(state.QueueMessage))
        {
            QueueMessageText.Text = state.QueueMessage;
            QueueMessageText.Foreground = amberBrush;
            QueueMessageText.Visibility = Visibility.Visible;
        }
        else
        {
            QueueMessageText.Visibility = Visibility.Collapsed;
        }
    }

    private void RenderTaskCard(PrintMonitorViewState state)
    {
        var job = state.CurrentJob;
        if (job is null)
        {
            TaskCard.Visibility = Visibility.Collapsed;
            StopSpinner();
            return;
        }

        TaskCard.Visibility = Visibility.Visible;
        var paused = state.QueuePaused && job.Outstanding;
        var running = job.InProgress && !paused;
        var tint = job.State == 9 ? mintBrush : running ? accentBrush : amberBrush;

        TaskCircleBg.Fill = WithOpacity(tint, 0.14);
        SpinnerArc.Stroke = tint;
        TaskGlyph.Fill = tint;

        if (running)
        {
            SpinnerCanvas.Visibility = Visibility.Visible;
            StartSpinner();
        }
        else
        {
            SpinnerCanvas.Visibility = Visibility.Collapsed;
            StopSpinner();
        }

        TaskGlyph.Data = Geometry.Parse(job.State switch
        {
            9 => "M9,16.17 L4.83,12 L3.41,13.41 L9,19 L21,7 L19.59,5.59 Z",
            8 => "M11,15 H13 V17 H11 Z M11,7 H13 V13 H11 Z",
            7 => "M5,11 H19 V13 H5 Z",
            _ when running => "M6,9V3H18V9H19A3,3 0 0,1 22,12V17H18V21H6V17H2V12A3,3 0 0,1 5,9H6M8,5V9H16V5H8M8,15V19H16V15H8Z",
            _ => "M6,5 H10 V19 H6 Z M14,5 H18 V19 H14 Z",
        });

        TaskStatusText.Text = paused ? "队列已暂停" : job.Label;
        TaskStatusText.Foreground = tint;
        TaskStatusText.Visibility = job.State == 9 ? Visibility.Collapsed : Visibility.Visible;

        TaskNameText.Text = string.IsNullOrWhiteSpace(job.Name) ? "未命名文档" : job.Name;
        TaskNameText.Foreground = job.State == 9 ? primaryText : secondaryText;
        TaskTimeText.Text = FormatBeijingTime(job.SubmittedUtc);
        TaskTimeText.Foreground = secondaryText;

        var showCancel = job.Outstanding && job.JobId > 0;
        TaskCancelButton.Visibility = showCancel ? Visibility.Visible : Visibility.Collapsed;
        var cancelling = state.CancellingIds.Contains(job.JobId);
        TaskCancelButton.IsEnabled = !cancelling && !state.RestoringQueue;
        TaskCancelButton.Content = cancelling ? "取消中…" : "取消";
    }

    private void RenderGuide(PrintMonitorViewState state)
    {
        GuideIconText.Foreground = state.ShowingGuide ? accentBrush : secondaryText;
        GuideButton.Background = state.ShowingGuide ? WithOpacity(accentBrush, 0.14) : Brushes.Transparent;
        if (!state.ShowingGuide)
        {
            GuideCard.Visibility = Visibility.Collapsed;
            return;
        }
        var cal = state.Telemetry?.Calibration;
        GuideCard.UpdateState(cal?.Needed == true, cal?.Title ?? "", cal?.Subtitle ?? "");
        GuideCard.Visibility = Visibility.Visible;
    }

    private void RenderRecoveryAndCamera(PrintMonitorViewState state)
    {
        var showRecovery = state.QueuePaused && state.CurrentJob?.Outstanding == true;
        if (showRecovery)
        {
            RecoveryCard.Visibility = Visibility.Visible;
            CameraCompactRow.Visibility = Visibility.Collapsed;
            CameraFrameCard.Visibility = Visibility.Collapsed;
            ResumeQueueButton.IsEnabled = !state.RestoringQueue;
            SkipAndResumeButton.IsEnabled = !state.RestoringQueue;
            return;
        }

        RecoveryCard.Visibility = Visibility.Collapsed;
        if (state.CameraFrame is not null)
        {
            CameraImage.Source = state.CameraFrame;
            CameraFrameCard.Visibility = Visibility.Visible;
            CameraCompactRow.Visibility = Visibility.Collapsed;
            var paperEmpty = state.Telemetry?.IsPaperEmpty == true;
            PaperEmptyOverlay.Visibility = paperEmpty ? Visibility.Visible : Visibility.Collapsed;
            if (paperEmpty)
            {
                if (!paperAlertTimer.IsEnabled)
                {
                    TickPaperAlertOverlay();
                    paperAlertTimer.Start();
                }
            }
            else if (paperAlertTimer.IsEnabled)
            {
                paperAlertTimer.Stop();
            }
        }
        else
        {
            CameraFrameCard.Visibility = Visibility.Collapsed;
            CameraCompactRow.Visibility = Visibility.Visible;
            CameraStatusText.Text = state.CameraActive ? state.CameraStatus : "暂无画面";
            PaperEmptyOverlay.Visibility = Visibility.Collapsed;
            if (paperAlertTimer.IsEnabled) paperAlertTimer.Stop();
        }
    }

    private void TickPaperAlertOverlay()
    {
        const double cycle = 1.65;
        var elapsed = (DateTimeOffset.UtcNow - paperAlertStart).TotalSeconds;
        var raw = (elapsed % cycle) / cycle;
        double pulse;
        if (raw < 0.34)
        {
            var u = raw / 0.34;
            pulse = 1.0 - Math.Pow(1.0 - u, 3);
        }
        else
        {
            var u = (raw - 0.34) / 0.66;
            pulse = 0.5 * (1.0 + Math.Cos(u * Math.PI));
        }

        PaperAlertWash.Opacity = 0.11 + pulse * 0.20;
        PaperAlertVignette.Opacity = 0.35 + pulse * 0.38;
        PaperAlertBorder.Opacity = 0.45 + pulse * 0.50;
        PaperAlertGlow.Opacity = 0.35 + pulse * 0.35;
        PaperAlertGlow.BlurRadius = 20 + pulse * 12;
        PaperAlertRing.Opacity = Math.Max(0, (1.0 - raw) * 0.6);
        var ringScale = 0.94 + raw * 0.64;
        PaperAlertRingScale.ScaleX = ringScale;
        PaperAlertRingScale.ScaleY = ringScale;
        var triScale = 1.0 + pulse * 0.06;
        PaperAlertTriangleScale.ScaleX = triScale;
        PaperAlertTriangleScale.ScaleY = triScale;
    }

    private void RenderTelemetry(MonitorTelemetrySnapshot? snapshot)
    {
        var current = snapshot?.Current == true;
        TelemetryDot.Fill = current ? mintBrush : secondaryText;
        TelemetryStateText.Text = snapshot is not null && !string.IsNullOrWhiteSpace(snapshot.StateLabel)
            ? snapshot.StateLabel : "设备状态暂不可读";
        TelemetryStateText.Foreground = primaryText;
        TelemetryPaperText.Text = snapshot is not null && !string.IsNullOrWhiteSpace(snapshot.PaperLabel)
            ? snapshot.PaperLabel : "纸张状态暂不可读";
        TelemetryPaperText.Foreground = secondaryText;

        var ink = snapshot?.Ink ?? [];
        if (ink.Count == 0)
        {
            InkUnavailableText.Visibility = Visibility.Visible;
            InkGrid.Visibility = Visibility.Collapsed;
            return;
        }

        InkUnavailableText.Visibility = Visibility.Collapsed;
        InkGrid.Visibility = Visibility.Visible;
        var approx = snapshot?.SuppliesApproximate ?? true;

        var black = ink.FirstOrDefault(s => s.Color == "#000000") ?? ink[0];
        var color = ink.FirstOrDefault(s => s != black);

        RenderBlackInk(black, approx);
        if (color is not null)
        {
            ColorInkPanel.Visibility = Visibility.Visible;
            RenderColorInk(color, approx);
        }
        else
        {
            ColorInkPanel.Visibility = Visibility.Collapsed;
        }
    }

    private void RenderBlackInk(MonitorSupplyInfo supply, bool approximate)
    {
        BlackInkName.Text = string.IsNullOrWhiteSpace(supply.Name) ? "黑色墨盒" : supply.Name;
        var tint = supply.Low ? amberBrush : inkBlackBrush;
        BlackInkWarn.Visibility = supply.Low ? Visibility.Visible : Visibility.Collapsed;
        BlackInkWarn.Foreground = amberBrush;

        var level = supply.LevelPercent;
        string readout;
        if (level is null) readout = "—";
        else if (level == 0) readout = "余量极低";
        else readout = approximate ? $"约 {level}%" : $"{level}%";

        BlackInkValue.Text = readout;
        BlackInkValue.Foreground = tint;
        BlackInkPanel.ToolTip = $"{BlackInkName.Text}：{supply.LevelLabel ?? readout}";

        var trackWidth = BlackTrack.ActualWidth > 10 ? BlackTrack.ActualWidth : 142.0;
        BlackFill.Background = tint;
        if (level is > 0)
            BlackFill.Width = Math.Max(4.0, trackWidth * Math.Max(level.Value / 100.0, 0.08));
        else if (level == 0 && supply.Low)
            BlackFill.Width = 10.0;
        else
            BlackFill.Width = 0;
    }

    private void RenderColorInk(MonitorSupplyInfo supply, bool approximate)
    {
        ColorInkName.Text = string.IsNullOrWhiteSpace(supply.Name) ? "彩色墨盒" : supply.Name;
        var tint = supply.Low ? amberBrush : accentBrush;
        ColorInkWarn.Visibility = supply.Low ? Visibility.Visible : Visibility.Collapsed;
        ColorInkWarn.Foreground = amberBrush;

        if (supply.Channels is { } ch
            && ch.TryGetValue("C", out var c)
            && ch.TryGetValue("M", out var m)
            && ch.TryGetValue("Y", out var y))
        {
            ColorInkValue.Text = (c == 0 && m == 0 && y == 0) ? "余量极低" : $"青{c} 红{m} 黄{y}";
            ColorInkValue.Foreground = tint;
            ColorInkPanel.ToolTip = $"{ColorInkName.Text}：青 {c}% · 品红 {m}% · 黄 {y}%";

            ColorChannelsGrid.Visibility = Visibility.Visible;
            ColorFallbackTrack.Visibility = Visibility.Collapsed;

            var segWidth = CyanTrack.ActualWidth > 10 ? CyanTrack.ActualWidth : 56.0;
            SetSegment(CyanFill, c, c <= 5 ? amberBrush : inkCyanBrush, segWidth);
            SetSegment(MagentaFill, m, m <= 5 ? amberBrush : inkMagentaBrush, segWidth);
            SetSegment(YellowFill, y, y <= 5 ? amberBrush : inkYellowBrush, segWidth);
            return;
        }

        ColorChannelsGrid.Visibility = Visibility.Collapsed;
        ColorFallbackTrack.Visibility = Visibility.Visible;
        var level = supply.LevelPercent;
        var readout = level is null ? "—" : level == 0 ? "余量极低" : (approximate ? $"约 {level}%" : $"{level}%");
        ColorInkValue.Text = readout;
        ColorInkValue.Foreground = tint;
        ColorInkPanel.ToolTip = $"{ColorInkName.Text}：{supply.LevelLabel ?? readout}";

        var fallbackWidth = ColorFallbackTrack.ActualWidth > 10 ? ColorFallbackTrack.ActualWidth : 176.0;
        ColorFallbackFill.Background = tint;
        if (level is > 0)
            ColorFallbackFill.Width = Math.Max(4.0, fallbackWidth * Math.Max(level.Value / 100.0, 0.08));
        else if (level == 0 && supply.Low)
            ColorFallbackFill.Width = 10.0;
        else
            ColorFallbackFill.Width = 0;
    }

    private static void SetSegment(Border fill, int level, Brush brush, double trackWidth)
    {
        var clamped = Math.Clamp(level, 0, 100);
        fill.Background = brush;
        fill.Width = clamped > 0 ? Math.Max(4.0, trackWidth * Math.Max(clamped / 100.0, 0.08)) : 4.0;
    }

    private void RenderQueue(PrintMonitorViewState state)
    {
        if (state.OtherJobs.Count == 0)
        {
            QueueSection.Visibility = Visibility.Collapsed;
            QueueRowsPanel.Children.Clear();
            return;
        }

        QueueSection.Visibility = Visibility.Visible;
        var waiting = state.OtherJobs.Count(j => j.Outstanding);
        QueueWaitingText.Text = waiting > 0 ? $"{waiting} 项待处理" : "";
        QueueRowsPanel.Children.Clear();

        foreach (var job in state.OtherJobs)
        {
            var row = new Grid { Height = 34, Margin = new Thickness(0, 1, 0, 1) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var details = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            details.Children.Add(new TextBlock
            {
                Text = string.IsNullOrWhiteSpace(job.Name) ? "未命名文档" : job.Name,
                FontSize = 12,
                Foreground = secondaryText,
                TextWrapping = TextWrapping.NoWrap,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
            details.Children.Add(new TextBlock
            {
                Text = FormatBeijingTime(job.SubmittedUtc),
                FontSize = 10,
                Foreground = secondaryText,
                TextWrapping = TextWrapping.NoWrap,
            });
            if (state.CanReviewQueue)
            {
                details.Cursor = Cursors.Hand;
                var targetId = job.JobId;
                details.MouseLeftButtonUp += (_, _) => controller.SelectJob(targetId);
            }
            Grid.SetColumn(details, 0);
            row.Children.Add(details);

            var statusLabel = new TextBlock
            {
                Text = job.Label,
                FontSize = 10.5,
                FontWeight = FontWeights.Medium,
                Foreground = job.State == 9 ? mintBrush : job.InProgress ? accentBrush : amberBrush,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(8, 0, 0, 0),
                TextWrapping = TextWrapping.NoWrap,
            };
            Grid.SetColumn(statusLabel, 1);
            row.Children.Add(statusLabel);

            if (job.Outstanding && job.JobId > 0)
            {
                var cancelling = state.CancellingIds.Contains(job.JobId);
                var btn = new Button
                {
                    Style = (Style)Resources["MonitorPillButton"],
                    Content = cancelling ? "取消中…" : "取消",
                    IsEnabled = !cancelling && !state.RestoringQueue,
                    Background = WithOpacity(amberBrush, 0.14),
                    Foreground = amberBrush,
                    BorderBrush = WithOpacity(amberBrush, 0.30),
                    Padding = new Thickness(8, 3, 8, 3),
                    FontSize = 10,
                    Margin = new Thickness(8, 0, 0, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                var cancelId = job.JobId;
                btn.Click += (_, _) => controller.CancelJob(cancelId);
                Grid.SetColumn(btn, 2);
                row.Children.Add(btn);
            }

            QueueRowsPanel.Children.Add(row);
        }
    }

    private void AnchorBottomRight(bool force = false)
    {
        var area = SystemParameters.WorkArea;
        if (ActualHeight <= 0 || ActualWidth <= 0) return;
        if (force)
        {
            Left = area.Right - ActualWidth - 8;
            Top = area.Bottom - ActualHeight - 8;
        }
        else
        {
            // Keep bottom edge anchored cleanly when camera frame expands/collapses.
            var targetTop = area.Bottom - ActualHeight - 8;
            if (Math.Abs(Top - targetTop) > 1 && Top + ActualHeight > area.Bottom - 60)
                Top = Math.Max(area.Top + 8, targetTop);
        }
    }

    private void StartSpinner()
    {
        if (spinning) return;
        spinning = true;
        SpinnerRotate.BeginAnimation(RotateTransform.AngleProperty, spinAnimation);
    }

    private void StopSpinner()
    {
        if (!spinning) return;
        spinning = false;
        SpinnerRotate.BeginAnimation(RotateTransform.AngleProperty, null);
        SpinnerRotate.Angle = 0;
    }

    private void OnUserPreferenceChanged(object sender, UserPreferenceChangedEventArgs e)
    {
        if (e.Category is UserPreferenceCategory.General or UserPreferenceCategory.Color)
            Dispatcher.BeginInvoke(ApplyTheme);
    }

    private void ApplyTheme()
    {
        isDark = IsWindowsDarkAppTheme();
        cardBg = FrozenBrush(isDark ? Color.FromRgb(14, 20, 28) : Color.FromRgb(250, 252, 255));
        cardBorder = FrozenBrush(isDark ? Color.FromArgb(40, 255, 255, 255) : Color.FromArgb(34, 0, 0, 0));
        surfaceBg = FrozenBrush(isDark ? Color.FromRgb(24, 33, 43) : Color.FromRgb(237, 242, 250));
        primaryText = FrozenBrush(isDark ? Color.FromRgb(243, 246, 250) : Color.FromRgb(26, 29, 33));
        secondaryText = FrozenBrush(isDark ? Color.FromRgb(166, 184, 204) : Color.FromRgb(79, 94, 112));
        accentBrush = FrozenBrush(isDark ? Color.FromRgb(94, 194, 252) : Color.FromRgb(15, 94, 168));
        mintBrush = FrozenBrush(isDark ? Color.FromRgb(105, 217, 173) : Color.FromRgb(13, 115, 74));
        amberBrush = FrozenBrush(isDark ? Color.FromRgb(255, 186, 94) : Color.FromRgb(135, 82, 8));
        trackBrush = FrozenBrush(isDark ? Color.FromArgb(34, 255, 255, 255) : Color.FromArgb(26, 0, 0, 0));
        inkBlackBrush = FrozenBrush(isDark ? Color.FromArgb(192, 255, 255, 255) : Color.FromRgb(59, 71, 87));
        inkCyanBrush = FrozenBrush(isDark ? Color.FromRgb(56, 204, 245) : Color.FromRgb(5, 143, 184));
        inkMagentaBrush = FrozenBrush(isDark ? Color.FromRgb(245, 112, 181) : Color.FromRgb(199, 36, 115));
        inkYellowBrush = FrozenBrush(isDark ? Color.FromRgb(250, 204, 61) : Color.FromRgb(194, 138, 5));

        CardRoot.Background = cardBg;
        CardRoot.BorderBrush = cardBorder;
        PrinterBadge.Background = WithOpacity(accentBrush, 0.14);
        PrinterIconPath.Fill = accentBrush;
        HeaderTitle.Foreground = primaryText;
        GuideIconText.Foreground = secondaryText;
        CloseIconPath.Stroke = secondaryText;
        GuideCard.ApplyTheme(isDark, primaryText, secondaryText);

        TaskCard.Background = surfaceBg;
        TaskCancelButton.Background = WithOpacity(amberBrush, 0.14);
        TaskCancelButton.Foreground = amberBrush;
        TaskCancelButton.BorderBrush = WithOpacity(amberBrush, 0.30);

        RecoveryCard.Background = WithOpacity(amberBrush, 0.12);
        RecoveryTitle.Foreground = amberBrush;
        RecoverySubtitle.Foreground = secondaryText;
        ResumeQueueButton.Background = accentBrush;
        ResumeQueueButton.Foreground = Brushes.White;
        ResumeQueueButton.BorderBrush = Brushes.Transparent;
        SkipAndResumeButton.Background = surfaceBg;
        SkipAndResumeButton.Foreground = primaryText;
        SkipAndResumeButton.BorderBrush = cardBorder;

        CameraIconPath.Fill = secondaryText;
        CameraStatusText.Foreground = secondaryText;
        CameraFrameCard.Background = surfaceBg;
        LiveDot.Fill = mintBrush;

        TelemetryCard.Background = surfaceBg;
        InkUnavailableText.Foreground = secondaryText;
        BlackInkName.Foreground = secondaryText;
        ColorInkName.Foreground = secondaryText;
        BlackTrack.Background = trackBrush;
        CyanTrack.Background = trackBrush;
        MagentaTrack.Background = trackBrush;
        YellowTrack.Background = trackBrush;
        ColorFallbackTrack.Background = trackBrush;

        QueueHeaderTitle.Foreground = primaryText;
        QueueWaitingText.Foreground = secondaryText;

        if (lastState is not null)
            Render(lastState);
    }

    private static bool IsWindowsDarkAppTheme()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return key?.GetValue("AppsUseLightTheme") is int value && value == 0;
        }
        catch (Exception)
        {
            return false;
        }
    }

    private static SolidColorBrush FrozenBrush(Color color)
    {
        var brush = new SolidColorBrush(color);
        brush.Freeze();
        return brush;
    }

    private static Brush WithOpacity(Brush source, double opacity)
    {
        if (source is SolidColorBrush solid)
        {
            var c = solid.Color;
            return FrozenBrush(Color.FromArgb((byte)Math.Clamp(opacity * 255, 0, 255), c.R, c.G, c.B));
        }
        return source;
    }

    private static TimeZoneInfo ResolveBeijingTimeZone()
    {
        try { return TimeZoneInfo.FindSystemTimeZoneById("China Standard Time"); }
        catch (TimeZoneNotFoundException) { return TimeZoneInfo.CreateCustomTimeZone("Beijing", TimeSpan.FromHours(8), "Beijing", "Beijing"); }
    }

    private static string FormatBeijingTime(DateTimeOffset utc) =>
        TimeZoneInfo.ConvertTime(utc, BeijingZone).ToString("MM-dd HH:mm");

    private void Header_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ButtonState == MouseButtonState.Pressed) DragMove();
    }

    private void GuideButton_Click(object sender, RoutedEventArgs e) => controller.ToggleGuide();

    private void CloseButton_Click(object sender, RoutedEventArgs e) => controller.ClosePanel();

    private void TaskCancelButton_Click(object sender, RoutedEventArgs e)
    {
        if (currentJobId is int id) controller.CancelJob(id);
    }

    private void ResumeQueueButton_Click(object sender, RoutedEventArgs e) => controller.ResumeQueue(skipCurrent: false);

    private void SkipAndResumeButton_Click(object sender, RoutedEventArgs e) => controller.ResumeQueue(skipCurrent: true);
}
