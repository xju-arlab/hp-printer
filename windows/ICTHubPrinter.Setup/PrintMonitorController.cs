using System.IO;
using System.Net.Http;
using System.Text.Json;
using System.Windows;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace ICTHubPrinter.Setup;

internal sealed record MonitorJobItem(
    int JobId,
    string Name,
    int State,
    DateTimeOffset SubmittedUtc,
    DateTimeOffset? HandedOffAtUtc = null)
{
    public bool Outstanding => State is 3 or 4 or 5 or 6;
    public bool InProgress => State is 3 or 5;

    public string Label => State switch
    {
        3 => "排队中",
        4 => "等待处理",
        5 => HandedOffAtUtc is null ? "正在发送" : "正在打印",
        6 => "任务已暂停",
        7 => "已取消",
        8 => "打印失败",
        9 => "已完成",
        _ => "处理中",
    };
}

internal sealed record MonitorSupplyInfo(
    string Name,
    string? Type,
    string? Color,
    int? LevelPercent,
    string? LevelLabel,
    bool Low,
    Dictionary<string, int>? Channels);

internal sealed record MonitorTelemetrySnapshot(
    bool Online,
    bool Stale,
    string State,
    string StateLabel,
    string PaperLabel,
    bool SuppliesApproximate,
    List<MonitorSupplyInfo> Supplies,
    DateTimeOffset CheckedAt)
{
    public bool Current => Online && !Stale;
    public List<MonitorSupplyInfo> Ink => Current
        ? Supplies
            .Where(s => s.Type == "ink-cartridge")
            .OrderBy(s => s.Color == "#000000" ? 0 : 1)
            .ToList()
        : [];
}

internal sealed class PrintMonitorController : IDisposable
{
    private const string PrinterName = "算法实验室·惠普打印机";
    private const string StatusUrl = "http://127.0.0.1:18765/v1/status";
    private const string EventsUrl = "http://127.0.0.1:18765/v1/print-events";
    private const string MonitorHeader = "X-ICTHub-Print-Monitor";

    private readonly string keyFile = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "ICTHubPrinter",
        "monitor.key");

    private readonly HttpClient statusClient = new(new SocketsHttpHandler
    {
        UseProxy = false,
        PooledConnectionLifetime = TimeSpan.FromMinutes(2),
    })
    { Timeout = TimeSpan.FromSeconds(6) };

    private readonly HttpClient eventClient = new(new SocketsHttpHandler
    {
        UseProxy = false,
        PooledConnectionLifetime = TimeSpan.FromMinutes(5),
    })
    { Timeout = Timeout.InfiniteTimeSpan };

    private readonly PrintMonitorCamera camera = new();
    private readonly Dispatcher dispatcher;
    private readonly DispatcherTimer pollTimer;
    private readonly CancellationTokenSource lifetimeCts = new();
    private readonly DateTimeOffset startedUtc = DateTimeOffset.UtcNow;

    private readonly Dictionary<int, MonitorJobItem> trackedJobs = [];
    private readonly HashSet<int> dismissedJobIds = [];
    private readonly HashSet<int> presentedJobIds = [];
    private readonly HashSet<int> cancellingJobIds = [];

    private PrintMonitorWindow? window;
    private int? selectedJobId;
    private bool queuePaused;
    private bool readingQueue;
    private bool pollQueued;
    private bool restoringQueue;
    private bool fetchingTelemetry;
    private DateTimeOffset lastTelemetryFetch = DateTimeOffset.MinValue;
    private DateTimeOffset lastPrintEventUtc = DateTimeOffset.MinValue;
    private int syntheticJobCounter = -1;
    private string? queueMessage;
    private MonitorTelemetrySnapshot? telemetry;
    private BitmapImage? currentFrame;
    private CancellationTokenSource? advanceCts;

    public PrintMonitorController(Dispatcher uiDispatcher)
    {
        dispatcher = uiDispatcher;
        camera.FrameUpdated += frame =>
        {
            dispatcher.BeginInvoke(() =>
            {
                currentFrame = frame;
                UpdateWindow();
            });
        };
        camera.StatusUpdated += _ => dispatcher.BeginInvoke(UpdateWindow);

        pollTimer = new DispatcherTimer(DispatcherPriority.Normal, dispatcher)
        {
            Interval = TimeSpan.FromMilliseconds(350),
        };
        pollTimer.Tick += (_, _) => Poll();
    }

    public void Start()
    {
        RefreshTelemetry(force: true);
        Poll();
        pollTimer.Start();
        _ = Task.Run(() => ListenPrintEventsAsync(lifetimeCts.Token), lifetimeCts.Token);
    }

    public void Dispose()
    {
        pollTimer.Stop();
        advanceCts?.Cancel();
        advanceCts?.Dispose();
        lifetimeCts.Cancel();
        lifetimeCts.Dispose();
        camera.Dispose();
        statusClient.Dispose();
        eventClient.Dispose();
        window?.ForceClose();
        window = null;
    }

    private async Task ListenPrintEventsAsync(CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            string? key = null;
            try
            {
                if (File.Exists(keyFile))
                {
                    var text = (await File.ReadAllTextAsync(keyFile, token)).Trim();
                    if (text.Length == 43) key = text;
                }
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }

            if (key is null)
            {
                await Task.Delay(1000, token);
                continue;
            }

            try
            {
                using var req = new HttpRequestMessage(HttpMethod.Get, EventsUrl);
                req.Headers.TryAddWithoutValidation(MonitorHeader, key);
                using var resp = await eventClient.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, token);
                if (!resp.IsSuccessStatusCode)
                {
                    await Task.Delay(1500, token);
                    continue;
                }
                await using var stream = await resp.Content.ReadAsStreamAsync(token);
                using var reader = new StreamReader(stream);
                while (!token.IsCancellationRequested)
                {
                    var line = await reader.ReadLineAsync(token);
                    if (line is null) break;
                    if (line == "print")
                    {
                        await dispatcher.InvokeAsync(() =>
                        {
                            lastPrintEventUtc = DateTimeOffset.UtcNow;
                            RefreshTelemetry(force: true);
                            Poll(triggeredByPrintEvent: true);
                        });
                    }
                }
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested)
            {
                break;
            }
            catch (Exception)
            {
                // Agent may be restarting; reconnect shortly while timer continues polling.
            }

            try { await Task.Delay(1500, token); }
            catch (OperationCanceledException) { break; }
        }
    }

    private void Poll(bool triggeredByPrintEvent = false)
    {
        var hasActive = trackedJobs.Values.Any(j => j.Outstanding);
        if (trackedJobs.Count > 0)
            RefreshTelemetry(force: false, fastInterval: hasActive);

        if (readingQueue)
        {
            pollQueued = true;
            return;
        }
        readingQueue = true;
        pollQueued = false;

        _ = Task.Run(() => PrintSpooler.ReadQueue(PrinterName)).ContinueWith(t =>
        {
            dispatcher.BeginInvoke(() =>
            {
                readingQueue = false;
                if (t.IsCompletedSuccessfully)
                    ApplySnapshot(t.Result, triggeredByPrintEvent);
                if (pollQueued)
                {
                    pollQueued = false;
                    Poll();
                }
            });
        }, TaskScheduler.Default);
    }

    private void ApplySnapshot(SpoolerSnapshot snapshot, bool triggeredByPrintEvent)
    {
        var now = DateTimeOffset.UtcNow;
        var seenIds = new HashSet<int>();
        var physicalProcessing = telemetry?.Current == true && telemetry.State == "processing";

        if (snapshot.Exists)
        {
            foreach (var sj in snapshot.Jobs)
            {
                if (dismissedJobIds.Contains(sj.JobId)) continue;
                var isRelevant = trackedJobs.ContainsKey(sj.JobId)
                    || sj.SubmittedUtc >= startedUtc.AddSeconds(-3)
                    || sj.Outstanding;
                if (!isRelevant) continue;
                seenIds.Add(sj.JobId);

                // Replace any temporary synthetic job once the real Windows spooler job appears.
                foreach (var synId in trackedJobs.Keys.Where(id => id < 0).ToList())
                {
                    if (selectedJobId == synId) selectedJobId = sj.JobId;
                    trackedJobs.Remove(synId);
                    presentedJobIds.Remove(synId);
                }

                trackedJobs[sj.JobId] = new MonitorJobItem(sj.JobId, sj.Name, sj.State, sj.SubmittedUtc);
            }
        }

        // If /v1/print-events fired for a fast tiny job that spooled before EnumJobs saw it, show it immediately.
        if (triggeredByPrintEvent && !trackedJobs.Values.Any(j => j.Outstanding))
        {
            var synId = syntheticJobCounter--;
            trackedJobs[synId] = new MonitorJobItem(synId, "打印任务", 5, now, HandedOffAtUtc: now);
            seenIds.Add(synId);
        }

        // Handle jobs that Windows Spooler finished uploading and removed from EnumJobs while the physical printer prints.
        foreach (var existing in trackedJobs.Values.ToList())
        {
            if (seenIds.Contains(existing.JobId) || !existing.Outstanding) continue;
            if (existing.State == 7) continue;

            var handedOff = existing.HandedOffAtUtc ?? now;
            var elapsedAfterHandoff = (now - handedOff).TotalSeconds;
            if (physicalProcessing || elapsedAfterHandoff < 5.0 || (now - lastPrintEventUtc).TotalSeconds < 4.0)
            {
                trackedJobs[existing.JobId] = existing with { State = 5, HandedOffAtUtc = handedOff };
            }
            else
            {
                trackedJobs[existing.JobId] = existing with { State = 9, HandedOffAtUtc = handedOff };
            }
        }

        queuePaused = snapshot.Exists && snapshot.Paused;

        if (trackedJobs.Count == 0)
            return;

        var ordered = OrderedJobs();
        if (selectedJobId is null || !trackedJobs.ContainsKey(selectedJobId.Value))
        {
            var next = ordered.FirstOrDefault(j => !presentedJobIds.Contains(j.JobId)) ?? ordered[0];
            FocusJob(next);
            return;
        }

        var selected = trackedJobs[selectedJobId.Value];
        if (selected.Outstanding)
        {
            CancelAdvance();
            if (queuePaused)
            {
                if (camera.Active)
                {
                    camera.Stop();
                    currentFrame = null;
                }
                RevealPanel();
            }
            else if (!camera.Active)
            {
                StartCameraAndReveal();
            }
            else
            {
                UpdateWindow();
            }
        }
        else
        {
            RevealPanel();
            ScheduleAdvance(selected.JobId);
        }
    }

    private List<MonitorJobItem> OrderedJobs() =>
        trackedJobs.Values
            .OrderBy(j => j.SubmittedUtc)
            .ThenBy(j => j.JobId)
            .ToList();

    private MonitorJobItem? NextUnpresentedJob() =>
        OrderedJobs().FirstOrDefault(j => !presentedJobIds.Contains(j.JobId));

    private void FocusJob(MonitorJobItem job)
    {
        CancelAdvance();
        presentedJobIds.Add(job.JobId);
        selectedJobId = job.JobId;
        if (job.Outstanding && !queuePaused)
        {
            StartCameraAndReveal();
        }
        else
        {
            if (job.State == 9 && !camera.Active)
                camera.Start(() => dispatcher.BeginInvoke(UpdateWindow));
            if (job.Outstanding && queuePaused && camera.Active)
            {
                camera.Stop();
                currentFrame = null;
            }
            RevealPanel();
            if (!job.Outstanding) ScheduleAdvance(job.JobId);
        }
    }

    private void StartCameraAndReveal()
    {
        camera.Start(() => dispatcher.BeginInvoke(UpdateWindow));
        RevealPanel();
    }

    private void CancelAdvance()
    {
        advanceCts?.Cancel();
        advanceCts?.Dispose();
        advanceCts = null;
    }

    private void ScheduleAdvance(int currentId)
    {
        if (advanceCts is not null || NextUnpresentedJob() is null) return;
        var cts = new CancellationTokenSource();
        advanceCts = cts;
        _ = Task.Delay(400, cts.Token).ContinueWith(t =>
        {
            if (t.IsCanceled) return;
            dispatcher.BeginInvoke(() =>
            {
                if (advanceCts != cts) return;
                advanceCts = null;
                if (selectedJobId == currentId && NextUnpresentedJob() is { } next)
                    FocusJob(next);
            });
        }, TaskScheduler.Default);
    }

    private void RevealPanel()
    {
        RefreshTelemetry(force: false, fastInterval: true);
        if (window is null)
        {
            window = new PrintMonitorWindow(this);
            window.ShowWithoutStealingFocus();
        }
        else if (!window.IsVisible)
        {
            window.ShowWithoutStealingFocus();
        }
        UpdateWindow();
    }

    private void UpdateWindow()
    {
        if (window is null || !window.IsVisible) return;
        var ordered = OrderedJobs();
        var current = selectedJobId is int id && trackedJobs.TryGetValue(id, out var found) ? found : ordered.FirstOrDefault();
        var others = current is null ? ordered : ordered.Where(j => j.JobId != current.JobId).ToList();
        var canReview = !ordered.Any(j => j.Outstanding) && NextUnpresentedJob() is null;
        window.Render(new PrintMonitorViewState(
            CurrentJob: current,
            OtherJobs: others,
            QueuePaused: queuePaused,
            RestoringQueue: restoringQueue,
            CanReviewQueue: canReview,
            CancellingIds: new HashSet<int>(cancellingJobIds),
            QueueMessage: queueMessage,
            Telemetry: telemetry,
            CameraFrame: currentFrame,
            CameraActive: camera.Active,
            CameraStatus: camera.Status));
    }

    public void SelectJob(int jobId)
    {
        if (trackedJobs.Values.Any(j => j.Outstanding) || NextUnpresentedJob() is not null) return;
        if (selectedJobId == jobId || !trackedJobs.TryGetValue(jobId, out var job)) return;
        FocusJob(job);
    }

    public void CancelJob(int jobId)
    {
        if (restoringQueue || cancellingJobIds.Contains(jobId)) return;
        if (!trackedJobs.TryGetValue(jobId, out var job) || !job.Outstanding) return;
        cancellingJobIds.Add(jobId);
        queueMessage = null;
        UpdateWindow();

        _ = Task.Run(() => PrintSpooler.CancelJob(PrinterName, jobId)).ContinueWith(t =>
        {
            dispatcher.BeginInvoke(() =>
            {
                cancellingJobIds.Remove(jobId);
                var error = t.IsCompletedSuccessfully ? t.Result : "未能取消该任务。";
                if (error is null && trackedJobs.TryGetValue(jobId, out var current))
                    trackedJobs[jobId] = current with { State = 7 };
                queueMessage = error;
                UpdateWindow();
                Poll();
            });
        }, TaskScheduler.Default);
    }

    public void ResumeQueue(bool skipCurrent)
    {
        if (restoringQueue) return;
        var currentId = skipCurrent ? selectedJobId : null;
        restoringQueue = true;
        queueMessage = null;
        UpdateWindow();

        _ = Task.Run(() =>
        {
            if (currentId is int cid && cid > 0)
                PrintSpooler.CancelJob(PrinterName, cid);
            return PrintSpooler.ResumeQueue(PrinterName);
        }).ContinueWith(t =>
        {
            dispatcher.BeginInvoke(() =>
            {
                restoringQueue = false;
                queueMessage = t.IsCompletedSuccessfully ? t.Result : "未能恢复打印队列。";
                UpdateWindow();
                Poll();
            });
        }, TaskScheduler.Default);
    }

    public void ClosePanel()
    {
        foreach (var id in trackedJobs.Keys)
            if (id > 0) dismissedJobIds.Add(id);
        trackedJobs.Clear();
        presentedJobIds.Clear();
        cancellingJobIds.Clear();
        selectedJobId = null;
        queueMessage = null;
        CancelAdvance();
        camera.Stop();
        currentFrame = null;
        lastTelemetryFetch = DateTimeOffset.MinValue;
        telemetry = null;
        window?.Hide();
    }

    private void RefreshTelemetry(bool force, bool fastInterval = false)
    {
        if (fetchingTelemetry) return;
        var minSeconds = fastInterval ? 2.0 : 12.0;
        if (!force && (DateTimeOffset.UtcNow - lastTelemetryFetch).TotalSeconds < minSeconds) return;
        fetchingTelemetry = true;
        lastTelemetryFetch = DateTimeOffset.UtcNow;

        _ = Task.Run(() => FetchTelemetryAsync(lifetimeCts.Token)).ContinueWith(t =>
        {
            dispatcher.BeginInvoke(() =>
            {
                fetchingTelemetry = false;
                if (t.IsCompletedSuccessfully && t.Result is not null)
                {
                    telemetry = t.Result;
                    UpdateWindow();
                }
            });
        }, TaskScheduler.Default);
    }

    private async Task<MonitorTelemetrySnapshot?> FetchTelemetryAsync(CancellationToken token)
    {
        try
        {
            using var response = await statusClient.GetAsync(StatusUrl, token);
            if (!response.IsSuccessStatusCode) return null;
            using var doc = JsonDocument.Parse(await response.Content.ReadAsStringAsync(token));
            var root = doc.RootElement;
            var checkedAt = DateTimeOffset.TryParse(Str(root, "checkedAt"), out var dt) ? dt : DateTimeOffset.UtcNow;
            var age = (DateTimeOffset.UtcNow - checkedAt).TotalSeconds;
            if (age is < -60 or > 90) return null;

            var supplies = new List<MonitorSupplyInfo>();
            if (root.TryGetProperty("supplies", out var arr) && arr.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in arr.EnumerateArray())
                {
                    int? pct = item.TryGetProperty("levelPercent", out var lp) && lp.ValueKind == JsonValueKind.Number && lp.TryGetInt32(out var v) && v is >= 0 and <= 100
                        ? v : null;
                    Dictionary<string, int>? channels = null;
                    if (item.TryGetProperty("channels", out var ch) && ch.ValueKind == JsonValueKind.Object)
                    {
                        var map = new Dictionary<string, int>();
                        foreach (var prop in ch.EnumerateObject())
                            if (prop.Value.ValueKind == JsonValueKind.Number && prop.Value.TryGetInt32(out var cv) && cv is >= 0 and <= 100)
                                map[prop.Name] = cv;
                        if (map.Count > 0) channels = map;
                    }
                    supplies.Add(new MonitorSupplyInfo(
                        Name: Str(item, "name"),
                        Type: StrOrNull(item, "type"),
                        Color: StrOrNull(item, "color"),
                        LevelPercent: pct,
                        LevelLabel: StrOrNull(item, "levelLabel"),
                        Low: Bool(item, "low"),
                        Channels: channels));
                }
            }

            return new MonitorTelemetrySnapshot(
                Online: Bool(root, "online"),
                Stale: Bool(root, "stale"),
                State: Str(root, "state"),
                StateLabel: Str(root, "stateLabel"),
                PaperLabel: Str(root, "paperLabel"),
                SuppliesApproximate: !root.TryGetProperty("suppliesApproximate", out var approx) || approx.ValueKind != JsonValueKind.False,
                Supplies: supplies,
                CheckedAt: checkedAt);
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static string Str(JsonElement el, string prop) =>
        el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";

    private static string? StrOrNull(JsonElement el, string prop) =>
        el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    private static bool Bool(JsonElement el, string prop) =>
        el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.True;
}

internal sealed record PrintMonitorViewState(
    MonitorJobItem? CurrentJob,
    List<MonitorJobItem> OtherJobs,
    bool QueuePaused,
    bool RestoringQueue,
    bool CanReviewQueue,
    HashSet<int> CancellingIds,
    string? QueueMessage,
    MonitorTelemetrySnapshot? Telemetry,
    BitmapImage? CameraFrame,
    bool CameraActive,
    string CameraStatus);
