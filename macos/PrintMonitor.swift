import AppKit
import ICTHubCUPS
import SwiftUI

struct MonitorJob: Identifiable, Equatable {
    struct Key: Hashable {
        let number: Int
        let created: Int
    }

    let id: Key
    let name: String
    let state: UInt32
    let completed: Int
    let dailyNumber: Int

    var label: String {
        switch state {
        case 3: return "排队中"
        case 4: return "等待处理"
        case 5: return "正在打印"
        case 6: return "已暂停"
        case 7: return "已取消"
        case 8: return "打印失败"
        case 9: return "已完成"
        default: return "任务状态暂不可读"
        }
    }

    var inProgress: Bool { state == 3 || state == 5 }
    var timestamp: Date { Date(timeIntervalSince1970: Double(completed > 0 ? completed : id.created)) }

    static func readQueue() -> [MonitorJob]? {
        var pointer: UnsafeMutablePointer<cups_job_t>?
        let count = cupsGetJobs(&pointer, "icthub_hp_deskjet_4900", 1, CUPS_WHICHJOBS_ALL)
        guard count >= 0, cupsLastError().rawValue < 0x0400 else { return nil }
        guard let pointer else { return [] }
        defer { cupsFreeJobs(count, pointer) }
        let ordered = UnsafeBufferPointer(start: pointer, count: Int(count))
            .filter { $0.id > 0 && $0.creation_time > 0 }
            .sorted { ($0.creation_time, $0.id) < ($1.creation_time, $1.id) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        var counts: [Date: Int] = [:]
        return ordered.map { job in
            let date = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(job.creation_time)))
            let dailyNumber = counts[date, default: 0] + 1
            counts[date] = dailyNumber
            let name = job.title.map { String(cString: $0) } ?? "未命名文档"
            return MonitorJob(id: Key(number: Int(job.id), created: Int(job.creation_time)),
                              name: name.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                              state: job.state.rawValue, completed: Int(job.completed_time), dailyNumber: dailyNumber)
        }
    }
}

struct MonitorTelemetry: Decodable {
    struct Supply: Decodable, Identifiable {
        let name: String
        let type: String?
        let color: String?
        let levelPercent: Int?
        let low: Bool?
        var id: String { "\(name)-\(color ?? "")" }
    }

    let online: Bool
    let stale: Bool
    let stateLabel: String
    let paperLabel: String
    let supplies: [Supply]
    let checkedAt: Date

    static func read() async -> Self? {
        let url = URL(string: "https://hp.icthub.top/v1/status")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let status = try? decoder.decode(Self.self, from: data),
              (-90...60).contains(status.checkedAt.timeIntervalSinceNow) else { return nil }
        return status
    }

    var current: Bool { online && !stale }
    var ink: [Supply] { current ? supplies.filter { $0.type == "ink-cartridge" } : [] }
}

@MainActor
final class PrintMonitorController: NSObject, NSApplicationDelegate, ObservableObject {
    @Published private(set) var jobs: [MonitorJob] = []
    @Published private(set) var selected: MonitorJob.Key?
    @Published private(set) var telemetry: MonitorTelemetry?

    let camera = MonitorCamera()
    private let started = Int(Date().timeIntervalSince1970)
    private var dismissed: Set<MonitorJob.Key> = []
    private var pollTimer: Timer?
    private var readingJobs = false
    private var telemetryTask: Task<Void, Never>?
    private var lastTelemetryFetch = Date.distantPast
    private var panel: NSPanel?
    private var appearance = MonitorAppearance.system

    var job: MonitorJob? { jobs.first { $0.id == selected } }

    func applicationDidFinishLaunching(_ notification: Notification) {
        poll()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    private func poll() {
        applyAppearance()
        if !jobs.isEmpty { refreshTelemetry() }
        guard !readingJobs else { return }
        readingJobs = true
        Task { [weak self] in
            let current = await Task.detached(priority: .utility) { MonitorJob.readQueue() }.value
            guard let self else { return }
            self.readingJobs = false
            if let current { self.updateJobs(current) }
        }
    }

    private func updateJobs(_ current: [MonitorJob]) {
        var byID = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
        let known = Set(byID.keys)
        let noticed = current.filter { $0.id.created >= started && !dismissed.contains($0.id) }
        for job in noticed { byID[job.id] = job }
        let ordered = byID.values.sorted {
            ($0.id.created, $0.id.number) > ($1.id.created, $1.id.number)
        }
        guard let newest = ordered.first, ordered != jobs else { return }
        let newJob = ordered.first { !known.contains($0.id) }
        jobs = ordered
        resizePanel()
        if let newJob {
            camera.stop()
            selected = newJob.id
            showPanel()
        } else if selected == nil {
            selected = newest.id
        }
        updateCamera()
    }

    private func updateCamera() {
        if let job, (3...6).contains(job.state) { camera.start() }
        else { camera.stop(clear: false) }
    }

    func select(_ id: MonitorJob.Key) {
        if selected != id { camera.stop() }
        selected = id
        updateCamera()
    }

    func close() {
        guard let selected else { return }
        dismissed.insert(selected)
        jobs.removeAll { $0.id == selected }
        resizePanel()
        camera.stop()
        self.selected = jobs.first?.id
        if jobs.isEmpty {
            panel?.orderOut(nil)
            telemetryTask?.cancel()
            telemetryTask = nil
            lastTelemetryFetch = .distantPast
            telemetry = nil
        } else {
            updateCamera()
        }
    }

    private func refreshTelemetry() {
        guard telemetryTask == nil, Date().timeIntervalSince(lastTelemetryFetch) >= 12 else { return }
        lastTelemetryFetch = Date()
        telemetryTask = Task { [weak self] in
            let status = await MonitorTelemetry.read()
            guard !Task.isCancelled, let self else { return }
            self.telemetry = status
            self.telemetryTask = nil
        }
    }

    private func showPanel() {
        refreshTelemetry()
        if panel == nil {
            let content = NSHostingView(rootView: PrintMonitorView(controller: self, camera: camera))
            let window = MonitorPanel(contentRect: NSRect(origin: .zero, size: PrintMonitorView.size(for: jobs.count)),
                                      styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
            window.contentView = content
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.hidesOnDeactivate = false
            window.isFloatingPanel = true
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.appearance = MonitorAppearance.selected.windowAppearance
            panel = window
        }
        guard let panel else { return }
        if !panel.isVisible,
           let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let usable = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: usable.maxX - panel.frame.width - 20, y: usable.minY + 20))
        }
        panel.orderFrontRegardless()
    }

    private func resizePanel() {
        guard let panel else { return }
        let size = PrintMonitorView.size(for: jobs.count)
        if panel.frame.size != size {
            panel.setFrame(NSRect(origin: panel.frame.origin, size: size), display: true)
        }
    }

    private func applyAppearance() {
        let selection = MonitorAppearance.selected
        if appearance != selection {
            appearance = selection
            panel?.appearance = selection.windowAppearance
        }
    }
}

private final class MonitorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@main
struct PrintMonitor {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let controller = PrintMonitorController()
        application.setActivationPolicy(.accessory)
        application.delegate = controller
        application.run()
        withExtendedLifetime(controller) { }
    }
}
