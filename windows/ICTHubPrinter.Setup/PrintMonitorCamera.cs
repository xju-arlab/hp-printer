using System.Buffers.Binary;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Windows.Media.Imaging;

namespace ICTHubPrinter.Setup;

internal sealed class PrintMonitorCamera : IDisposable
{
    private sealed record FrameData(ulong Stamp, byte[] Bytes);

    private const string BatchUrl = "http://127.0.0.1:18765/v1/print-camera/batch";
    private const string PublicBatchUrl = "https://hp.icthub.top/v1/print-camera/batch";
    private const string BridgeFrameUrl = "http://127.0.0.1:18765/v1/print-camera/frame";
    private const string MonitorHeader = "X-ICTHub-Print-Monitor";

    private readonly string keyFile = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "ICTHubPrinter",
        "monitor.key");

    private readonly HttpClient localClient = new(new SocketsHttpHandler
    {
        UseProxy = false,
        PooledConnectionLifetime = TimeSpan.FromMinutes(2),
    })
    { Timeout = TimeSpan.FromSeconds(6) };

    private readonly HttpClient publicClient = new(new SocketsHttpHandler
    {
        PooledConnectionLifetime = TimeSpan.FromMinutes(2),
    })
    { Timeout = TimeSpan.FromSeconds(6) };

    private readonly object queueLock = new();
    private readonly List<FrameData> pending = [];
    private CancellationTokenSource? cts;
    private Task? runner;
    private Action? onFirstFrame;
    private ulong displayedStamp;
    private ulong receivedStamp;
    private DateTimeOffset lastSuccess = DateTimeOffset.MinValue;
    private string? cachedKey;
    private volatile bool usingPublicRoute;
    private volatile bool hasFrame;

    public bool Active => cts is not null;
    public bool HasFrame => hasFrame;
    public string Status { get; private set; } = "连接摄像头…";

    public event Action<BitmapImage>? FrameUpdated;
    public event Action<string>? StatusUpdated;

    public void Start(Action? firstFrameCallback = null)
    {
        if (cts is not null) return;
        onFirstFrame = firstFrameCallback;
        SetStatus("连接摄像头…");
        var source = new CancellationTokenSource();
        cts = source;
        var token = source.Token;
        runner = Task.Run(async () =>
        {
            var tasks = new[]
            {
                PlayFramesAsync(token),
                PollFramesAsync(renewal: true, token),
                DelayedPollAsync(token),
            };
            try { await Task.WhenAll(tasks); }
            catch (OperationCanceledException) { }
        }, token);
    }

    public void Stop()
    {
        var previous = Interlocked.Exchange(ref cts, null);
        previous?.Cancel();
        previous?.Dispose();
        runner = null;
        onFirstFrame = null;
        hasFrame = false;
        lock (queueLock)
        {
            pending.Clear();
            displayedStamp = 0;
            receivedStamp = 0;
            lastSuccess = DateTimeOffset.MinValue;
        }
    }

    public void Dispose()
    {
        Stop();
        localClient.Dispose();
        publicClient.Dispose();
    }

    private async Task DelayedPollAsync(CancellationToken token)
    {
        await Task.Delay(120, token);
        await PollFramesAsync(renewal: false, token);
    }

    private async Task PlayFramesAsync(CancellationToken token)
    {
        DateTimeOffset? bufferedSince = null;
        var playing = false;
        while (!token.IsCancellationRequested)
        {
            FrameData? next = null;
            int remainingCount;
            var now = DateTimeOffset.UtcNow;
            lock (queueLock)
            {
                if (pending.Count == 0)
                {
                    bufferedSince = null;
                    playing = false;
                }
                else if (!playing)
                {
                    bufferedSince ??= now;
                    var minFrames = usingPublicRoute ? 8 : 2;
                    var maxWaitMs = usingPublicRoute ? 450 : 120;
                    if (pending.Count >= minFrames || (now - bufferedSince.Value).TotalMilliseconds >= maxWaitMs)
                        playing = true;
                }
                if (playing && pending.Count > 0)
                {
                    next = pending[0];
                    pending.RemoveAt(0);
                    displayedStamp = next.Stamp;
                }
                remainingCount = pending.Count;
            }

            if (next is not null)
            {
                var bitmap = DecodeBitmap(next.Bytes);
                if (bitmap is not null)
                {
                    hasFrame = true;
                    FrameUpdated?.Invoke(bitmap);
                }
                var delayMs = remainingCount > 24 ? 30 : 38;
                await Task.Delay(delayMs, token);
            }
            else
            {
                await Task.Delay(16, token);
            }
        }
    }

    private async Task PollFramesAsync(bool renewal, CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            var started = Environment.TickCount64;
            var received = await ReceiveFramesAsync(renewal, token);
            var elapsedMs = Environment.TickCount64 - started;
            var steadyMs = usingPublicRoute ? 500 : 240;
            int waitMs;
            if (!hasFrame && renewal)
                waitMs = (int)Math.Max(20, 60 - elapsedMs);
            else if (received)
                waitMs = (int)Math.Max(20, steadyMs - elapsedMs);
            else
                waitMs = hasFrame ? 450 : 120;
            await Task.Delay(waitMs, token);
        }
    }

    private string? ReadMonitorKey(bool reload = false)
    {
        if (!reload && cachedKey is { Length: 43 }) return cachedKey;
        try
        {
            if (File.Exists(keyFile))
            {
                var loaded = File.ReadAllText(keyFile).Trim();
                if (loaded.Length == 43)
                {
                    cachedKey = loaded;
                    return loaded;
                }
            }
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        cachedKey = null;
        return null;
    }

    private async Task<(HttpStatusCode Status, string? ContentType, string? RouteHeader, string? CapturedAt, byte[] Body)?> LoadAsync(
        HttpClient client,
        string url,
        string key,
        CancellationToken token)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        request.Headers.TryAddWithoutValidation(MonitorHeader, key);
        try
        {
            using var response = await client.SendAsync(request, HttpCompletionOption.ResponseContentRead, token);
            var body = await response.Content.ReadAsByteArrayAsync(token);
            var contentType = response.Content.Headers.ContentType?.MediaType;
            var route = response.Headers.TryGetValues("X-ICTHub-Camera-Route", out var routes) ? routes.FirstOrDefault() : null;
            var captured = response.Headers.TryGetValues("X-ICTHub-Captured-At", out var stamps) ? stamps.FirstOrDefault() : null;
            return (response.StatusCode, contentType, route, captured, body);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception)
        {
            return null;
        }
    }

    private async Task<bool> ReceiveFramesAsync(bool renewal, CancellationToken token)
    {
        var key = ReadMonitorKey();
        if (key is null)
        {
            SetStatus("打印后台未就绪");
            return false;
        }

        ulong cursor;
        lock (queueLock) cursor = receivedStamp;
        var query = $"?after={cursor}&limit=48";
        var batch = await LoadAsync(localClient, BatchUrl + query, key, token);
        if (batch?.Status == HttpStatusCode.Forbidden)
        {
            var refreshed = ReadMonitorKey(reload: true);
            if (refreshed is not null && refreshed != key)
            {
                key = refreshed;
                batch = await LoadAsync(localClient, BatchUrl + query, key, token);
            }
        }

        if (batch?.RouteHeader == "public" && !token.IsCancellationRequested)
        {
            usingPublicRoute = true;
            batch = await LoadAsync(publicClient, PublicBatchUrl + query, key, token);
        }
        else if (batch is not null)
        {
            usingPublicRoute = false;
        }

        if (token.IsCancellationRequested) return false;
        var code = batch?.Status;
        if (batch is { Status: HttpStatusCode.OK, ContentType: "application/octet-stream" } ok)
            return Enqueue(DecodeBatch(ok.Body));
        if (code == HttpStatusCode.NoContent) return true;

        if (renewal && code is HttpStatusCode.Unauthorized or HttpStatusCode.NotFound)
        {
            var single = await LoadAsync(localClient, BridgeFrameUrl, key, token);
            if (single is { Status: HttpStatusCode.OK, ContentType: "image/jpeg" } frame && !token.IsCancellationRequested)
            {
                var stamp = ulong.TryParse(frame.CapturedAt, out var parsed) ? parsed : displayedStamp + 1;
                return Enqueue([new FrameData(stamp, frame.Body)]);
            }
        }

        DateTimeOffset previousSuccess;
        lock (queueLock) previousSuccess = lastSuccess;
        if (!token.IsCancellationRequested && (DateTimeOffset.UtcNow - previousSuccess).TotalSeconds >= 2)
        {
            SetStatus(code switch
            {
                HttpStatusCode.Unauthorized => "等待任务送达",
                HttpStatusCode.Forbidden => "等待任务画面",
                HttpStatusCode.NotFound => "网关尚未启用摄像头",
                HttpStatusCode.ServiceUnavailable => "等待摄像头上线",
                _ => "画面连接中断",
            });
        }
        return false;
    }

    private bool Enqueue(List<FrameData> frames)
    {
        if (frames.Count == 0) return false;
        FrameData? firstFrame = null;
        Action? callback = null;
        lock (queueLock)
        {
            var known = new HashSet<ulong>(pending.Select(f => f.Stamp));
            foreach (var frame in frames)
            {
                if (frame.Stamp > displayedStamp && known.Add(frame.Stamp))
                    pending.Add(frame);
            }
            pending.Sort((a, b) => a.Stamp.CompareTo(b.Stamp));
            if (pending.Count > 60)
                pending.RemoveRange(0, pending.Count - 60);
            var latest = frames.Max(f => f.Stamp);
            if (latest > receivedStamp) receivedStamp = latest;
            lastSuccess = DateTimeOffset.UtcNow;
            if (!hasFrame && pending.Count > 0)
            {
                firstFrame = pending[0];
                callback = onFirstFrame;
                onFirstFrame = null;
            }
        }

        if (firstFrame is not null)
        {
            var bitmap = DecodeBitmap(firstFrame.Bytes);
            if (bitmap is not null)
            {
                hasFrame = true;
                FrameUpdated?.Invoke(bitmap);
                callback?.Invoke();
            }
        }
        return true;
    }

    private static List<FrameData> DecodeBatch(byte[] data)
    {
        var result = new List<FrameData>();
        if (data.Length > 512 * 1024) return result;
        var span = data.AsSpan();
        var offset = 0;
        while (span.Length - offset >= 12 && result.Count < 48)
        {
            var stamp = BinaryPrimitives.ReadUInt64BigEndian(span.Slice(offset, 8));
            var length = BinaryPrimitives.ReadInt32BigEndian(span.Slice(offset + 8, 4));
            offset += 12;
            if (length < 4 || length > 256 * 1024 || length > span.Length - offset)
                return [];
            result.Add(new FrameData(stamp, span.Slice(offset, length).ToArray()));
            offset += length;
        }
        return offset == span.Length ? result : [];
    }

    private static BitmapImage? DecodeBitmap(byte[] jpegBytes)
    {
        try
        {
            using var stream = new MemoryStream(jpegBytes, writable: false);
            var bitmap = new BitmapImage();
            bitmap.BeginInit();
            bitmap.CacheOption = BitmapCacheOption.OnLoad;
            bitmap.StreamSource = stream;
            bitmap.EndInit();
            bitmap.Freeze();
            return bitmap;
        }
        catch (Exception)
        {
            return null;
        }
    }

    private void SetStatus(string value)
    {
        if (Status == value) return;
        Status = value;
        StatusUpdated?.Invoke(value);
    }
}
