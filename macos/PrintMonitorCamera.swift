import AppKit
import Combine

@MainActor
final class MonitorCamera: ObservableObject {
    @Published private(set) var frame: NSImage?
    @Published private(set) var status = "连接摄像头…"
    @Published private(set) var active = false

    private struct Frame {
        let stamp: UInt64
        let bytes: Data
    }

    private static let batchURL = URL(string: "http://127.0.0.1:18765/v1/print-camera/batch")!
    private static let publicBatchURL = URL(string: "https://hp.icthub.top/v1/print-camera/batch")!
    private static let bridgeURL = URL(string: "http://127.0.0.1:18765/v1/print-camera/frame")!
    private let keyFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ICTHubPrinter/monitor.key")
    private let session = URLSession(configuration: .ephemeral)
    private var task: Task<Void, Never>?
    private var onFirstFrame: (() -> Void)?
    private var pending: [Frame] = []
    private var displayedStamp: UInt64 = 0
    private var receivedStamp: UInt64 = 0
    private var lastSuccess = Date.distantPast

    func start(onFirstFrame: @escaping () -> Void) {
        guard task == nil else { return }
        self.onFirstFrame = onFirstFrame
        active = true
        status = "连接摄像头…"
        task = Task { [weak self] in
            await withTaskGroup(of: Void.self) { requests in
                requests.addTask { [weak self] in await self?.playFrames() }
                for lane in 0..<3 {
                    requests.addTask { [weak self] in
                        if lane > 0 { try? await Task.sleep(nanoseconds: UInt64(lane) * 250_000_000) }
                        await self?.pollFrames(renewal: lane == 0)
                    }
                }
            }
        }
    }

    func stop(clear: Bool = true) {
        task?.cancel()
        task = nil
        onFirstFrame = nil
        active = false
        pending.removeAll(keepingCapacity: true)
        if clear {
            frame = nil
            displayedStamp = 0
            receivedStamp = 0
            lastSuccess = .distantPast
        }
    }

    private func playFrames() async {
        let clock = ContinuousClock()
        let interval: Duration = .nanoseconds(41_666_667)
        var nextFrame = clock.now
        var bufferedSince: ContinuousClock.Instant?
        var playing = false
        while !Task.isCancelled {
            let now = clock.now
            if pending.isEmpty {
                bufferedSince = nil
                playing = false
            } else if !playing {
                if bufferedSince == nil { bufferedSince = now }
                if pending.count >= 32 || bufferedSince.map({ $0.duration(to: now) >= .milliseconds(1700) }) == true {
                    playing = true
                    nextFrame = now
                }
            }
            if playing {
                let next = pending.removeFirst()
                if let picture = NSImage(data: next.bytes) {
                    frame = picture
                    displayedStamp = next.stamp
                }
                let cadence = pending.count > 40 ? .milliseconds(40) : interval
                nextFrame = max(nextFrame.advanced(by: cadence), now.advanced(by: .milliseconds(12)))
            } else {
                nextFrame = now.advanced(by: .milliseconds(20))
            }
            try? await clock.sleep(until: nextFrame)
        }
    }

    private func pollFrames(renewal: Bool) async {
        while !Task.isCancelled {
            let started = ProcessInfo.processInfo.systemUptime
            let received = await receiveFrames(renewal: renewal)
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let wait = frame == nil && renewal ? max(0.02, 0.22 - elapsed) :
                received ? max(0.03, 0.75 - elapsed) : 0.8
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }

    private func load(_ url: URL, key: String) async -> (Data, HTTPURLResponse)? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.setValue(key, forHTTPHeaderField: "X-ICTHub-Print-Monitor")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return (data, http)
    }

    private func receiveFrames(renewal: Bool) async -> Bool {
        let key = try? String(contentsOf: keyFile, encoding: .utf8)
        guard let key, key.count == 43 else {
            status = "打印后台待升级"
            return false
        }
        var target = URLComponents(url: Self.batchURL, resolvingAgainstBaseURL: false)!
        target.queryItems = [URLQueryItem(name: "after", value: String(receivedStamp)),
                             URLQueryItem(name: "limit", value: "48")]
        var batch = await load(target.url!, key: key)
        if batch?.1.value(forHTTPHeaderField: "X-ICTHub-Camera-Route") == "public",
           !Task.isCancelled {
            var publicTarget = URLComponents(url: Self.publicBatchURL, resolvingAgainstBaseURL: false)!
            publicTarget.queryItems = target.queryItems
            batch = await load(publicTarget.url!, key: key)
        }
        let code = batch?.1.statusCode
        guard !Task.isCancelled else { return false }
        if let (bytes, response) = batch, code == 200,
           response.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream" {
            return enqueue(Self.decode(bytes))
        }
        if code == 204 { return true }
        if renewal && (code == 401 || code == 404), let (bytes, response) = await load(Self.bridgeURL, key: key),
           response.statusCode == 200, response.value(forHTTPHeaderField: "Content-Type") == "image/jpeg",
           !Task.isCancelled {
            let stamp = response.value(forHTTPHeaderField: "X-ICTHub-Captured-At").flatMap(UInt64.init)
            return enqueue([Frame(stamp: stamp ?? displayedStamp + 1, bytes: bytes)])
        }
        guard !Task.isCancelled, Date().timeIntervalSince(lastSuccess) >= 2 else { return false }
        frame = nil
        switch code {
        case 401: status = "正在确认画面权限"
        case 403: status = "等待任务画面"
        case 404: status = "网关尚未启用摄像头"
        case 503: status = "等待摄像头上线"
        default: status = "画面连接中断"
        }
        return false
    }

    private func enqueue(_ frames: [Frame]) -> Bool {
        guard !frames.isEmpty else { return false }
        var known = Set(pending.map(\.stamp))
        for frame in frames where frame.stamp > displayedStamp && known.insert(frame.stamp).inserted {
            pending.append(frame)
        }
        pending.sort { $0.stamp < $1.stamp }
        if pending.count > 60 { pending.removeFirst(pending.count - 60) }
        if let latest = frames.map(\.stamp).max() { receivedStamp = max(receivedStamp, latest) }
        lastSuccess = Date()
        if frame == nil, let first = pending.first, let picture = NSImage(data: first.bytes) {
            frame = picture
            onFirstFrame?()
            onFirstFrame = nil
        }
        return true
    }

    private static func decode(_ data: Data) -> [Frame] {
        guard data.count <= 512 * 1024 else { return [] }
        let bytes = [UInt8](data)
        var offset = 0
        var result: [Frame] = []
        while bytes.count - offset >= 12 && result.count < 48 {
            let stamp = bytes[offset..<(offset + 8)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let length = bytes[(offset + 8)..<(offset + 12)].reduce(0) { ($0 << 8) | Int($1) }
            offset += 12
            guard length >= 4, length <= 256 * 1024, length <= bytes.count - offset else { return [] }
            result.append(Frame(stamp: stamp, bytes: Data(bytes[offset..<(offset + length)])))
            offset += length
        }
        return offset == bytes.count ? result : []
    }
}
