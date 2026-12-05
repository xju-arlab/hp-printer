import AppKit
import Combine

@MainActor
final class MonitorCamera: ObservableObject {
    @Published private(set) var frame: NSImage?
    @Published private(set) var status = "连接摄像头…"
    @Published private(set) var active = false

    private static let endpoint = URL(string: "http://127.0.0.1:18765/v1/print-camera/frame")!
    private let keyFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ICTHubPrinter/monitor.key")
    private let session = URLSession(configuration: .ephemeral)
    private var task: Task<Void, Never>?
    private var latestFrame: Int64 = 0
    private var lastSuccess = Date.distantPast

    func start() {
        guard task == nil else { return }
        active = true
        status = "连接摄像头…"
        task = Task { [weak self] in
            await withTaskGroup(of: Void.self) { requests in
                for lane in 0..<2 {
                    requests.addTask { [weak self] in
                        if lane > 0 { try? await Task.sleep(nanoseconds: 170_000_000) }
                        await self?.pollFrames()
                    }
                }
            }
        }
    }

    func stop(clear: Bool = true) {
        task?.cancel()
        task = nil
        active = false
        if clear {
            frame = nil
            latestFrame = 0
            lastSuccess = .distantPast
        }
    }

    private func pollFrames() async {
        while !Task.isCancelled {
            let started = ProcessInfo.processInfo.systemUptime
            let received = await receiveFrame()
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let wait = received ? max(0.02, 0.34 - elapsed) : 1.0
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }

    private func receiveFrame() async -> Bool {
        let key = try? String(contentsOf: keyFile, encoding: .utf8)
        guard let key, key.count == 43 else {
            status = "打印后台待升级"
            return false
        }
        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.setValue(key, forHTTPHeaderField: "X-ICTHub-Print-Monitor")
        let result = try? await session.data(for: request)
        guard !Task.isCancelled else { return false }
        if let (data, response) = result,
           let http = response as? HTTPURLResponse, http.statusCode == 200,
           http.value(forHTTPHeaderField: "Content-Type") == "image/jpeg",
           let image = NSImage(data: data) {
            let stamp = http.value(forHTTPHeaderField: "X-ICTHub-Captured-At").flatMap(Int64.init)
            if stamp.map({ $0 > latestFrame }) ?? true {
                frame = image
                if let stamp { latestFrame = stamp }
                lastSuccess = Date()
            }
            return true
        }
        if Date().timeIntervalSince(lastSuccess) < 2 { return false }
        frame = nil
        switch (result?.1 as? HTTPURLResponse)?.statusCode {
        case 401: status = "请重新登录打印账号"
        case 403: status = "任务暂无画面权限"
        case 404: status = "网关尚未启用摄像头"
        case 503: status = "等待摄像头上线"
        default: status = "画面连接中断"
        }
        return false
    }
}
