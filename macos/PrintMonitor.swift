import AppKit
import ICTHubCUPS
import OSLog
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

    var outstanding: Bool { (3...6).contains(state) }
    var inProgress: Bool { state == 3 || state == 5 }
    var timestamp: Date { Date(timeIntervalSince1970: Double(completed > 0 ? completed : id.created)) }
    var completionDuration: String? {
        guard state == 9, completed >= id.created else { return nil }
        let seconds = completed - id.created
        if seconds >= 3600 { return "用时 \(seconds / 3600) 小时 \(seconds % 3600 / 60) 分" }
        if seconds >= 60 { return "用时 \(seconds / 60) 分 \(seconds % 60) 秒" }
        return "用时 \(seconds) 秒"
    }

    private static let queueName = "icthub_hp_deskjet_4900"

    private static func isQueuePaused() -> Bool {
        guard let destination = cupsGetNamedDest(nil, queueName, nil) else { return false }
        defer { cupsFreeDests(1, destination) }
        let info = destination.pointee
        guard let state = cupsGetOption("printer-state", info.num_options, info.options) else { return false }
        return String(cString: state) == "5"
    }

    static func readQueue() -> (jobs: [MonitorJob], paused: Bool)? {
        var pointer: UnsafeMutablePointer<cups_job_t>?
        let count = cupsGetJobs(&pointer, queueName, 1, CUPS_WHICHJOBS_ALL)
        guard count >= 0, cupsLastError().rawValue < 0x0400 else { return nil }
        guard let pointer else { return ([], false) }
        defer { cupsFreeJobs(count, pointer) }
        let jobs: [MonitorJob] = UnsafeBufferPointer(start: pointer, count: Int(count)).compactMap { job in
            guard job.id > 0, job.creation_time > 0 else { return nil }
            let name = job.title.map { String(cString: $0) } ?? "未命名文档"
            return MonitorJob(id: Key(number: Int(job.id), created: Int(job.creation_time)),
                              name: name.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                              state: job.state.rawValue, completed: Int(job.completed_time))
        }
        return (jobs, jobs.contains(where: \.outstanding) && isQueuePaused())
    }

    static func cancel(_ key: Key) -> String? {
        guard let queue = readQueue() else { return "暂时无法读取打印队列" }
        guard let job = queue.jobs.first(where: { $0.id == key }), job.outstanding else {
            return "这项任务已结束"
        }
        let status = cupsCancelJob2(nil, queueName, Int32(key.number), 0)
        if status.rawValue < 0x0400 { return nil }
        return "取消失败，请在系统打印队列查看任务"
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
        let url = URL(string: "http://127.0.0.1:18765/v1/status")!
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
    @Published private(set) var queuePaused = false
    @Published private(set) var cancelling: Set<MonitorJob.Key> = []
    @Published private(set) var cancellationMessage: String?
    @Published private(set) var telemetry: MonitorTelemetry?

    let camera = MonitorCamera()
    private let log = Logger(subsystem: "top.icthub.printer", category: "monitor")
    private let started = Int(Date().timeIntervalSince1970)
    private var dismissed: Set<MonitorJob.Key> = []
    private var presented: Set<MonitorJob.Key> = []
    private var revealTask: Task<Void, Never>?
    private var advanceTask: Task<Void, Never>?
    private var pollTimer: Timer?
    private var readingJobs = false
    private var telemetryTask: Task<Void, Never>?
    private var lastTelemetryFetch = Date.distantPast
    private var panel: NSPanel?
    private var appearance = MonitorAppearance.system

    var job: MonitorJob? { jobs.first { $0.id == selected } }
    var otherJobs: [MonitorJob] { jobs.filter { $0.id != selected } }
    var canReviewQueue: Bool { !jobs.contains(where: \.outstanding) && nextJob == nil }
    private var nextJob: MonitorJob? { jobs.first { !presented.contains($0.id) } }

    func applicationDidFinishLaunching(_ notification: Notification) {
        refreshTelemetry()
        poll()
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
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
            if let current { self.updateJobs(current.jobs, paused: current.paused) }
        }
    }

    func updateJobs(_ current: [MonitorJob], paused: Bool = false) {
        var byID = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
        for job in current where !dismissed.contains(job.id) &&
            (byID[job.id] != nil || job.id.created >= started || job.outstanding) {
            byID[job.id] = job
        }
        let ordered = byID.values.sorted {
            ($0.id.created, $0.id.number) < ($1.id.created, $1.id.number)
        }
        guard ordered != jobs || paused != queuePaused else { return }
        let priorJob = job
        queuePaused = paused
        jobs = ordered
        resizePanel()
        if selected == nil, let nextJob {
            focus(nextJob)
            return
        }
        guard let job else { return }
        if job.outstanding {
            advanceTask?.cancel()
            advanceTask = nil
            if queuePaused {
                if camera.active { camera.stop() }
                reveal(job.id)
            } else if !camera.active {
                waitForCamera(for: job.id)
            }
        } else {
            if priorJob?.id == job.id && priorJob?.state != job.state {
                log.notice("Task \(job.id.number, privacy: .public) reached state \(job.state, privacy: .public)")
            }
            reveal(job.id)
            scheduleAdvance(after: job.id)
        }
    }

    private func startCamera() {
        camera.start { [weak self] in
            guard let self, let selected = self.selected else { return }
            self.log.notice("First frame ready for task \(selected.number, privacy: .public)")
            self.reveal(selected)
        }
    }

    private func focus(_ job: MonitorJob) {
        advanceTask?.cancel()
        advanceTask = nil
        revealTask?.cancel()
        revealTask = nil
        presented.insert(job.id)
        selected = job.id
        log.notice("Selected task \(job.id.number, privacy: .public)")
        if job.outstanding && !queuePaused {
            waitForCamera(for: job.id)
        } else {
            if job.state == 9 { startCamera() }
            if job.outstanding && camera.active { camera.stop() }
            reveal(job.id)
            if !job.outstanding { scheduleAdvance(after: job.id) }
        }
    }

    private func waitForCamera(for id: MonitorJob.Key) {
        startCamera()
        guard panel?.isVisible != true else { return }
        refreshTelemetry()
        preparePanel()
        revealTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(7))
            guard !Task.isCancelled else { return }
            self?.reveal(id)
        }
    }

    private func reveal(_ id: MonitorJob.Key) {
        guard selected == id else { return }
        revealTask?.cancel()
        revealTask = nil
        if panel?.isVisible == true {
            resizePanel()
        } else {
            showPanel()
        }
    }

    private func scheduleAdvance(after id: MonitorJob.Key) {
        guard advanceTask == nil, nextJob != nil else { return }
        advanceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.advanceTask = nil
            guard self.selected == id, let next = self.nextJob else { return }
            self.focus(next)
        }
    }

    func select(_ id: MonitorJob.Key) {
        guard canReviewQueue, selected != id, let job = jobs.first(where: { $0.id == id }) else { return }
        focus(job)
    }

    func cancel(_ id: MonitorJob.Key) {
        guard jobs.contains(where: { $0.id == id && $0.outstanding }), !cancelling.contains(id) else { return }
        cancelling.insert(id)
        cancellationMessage = nil
        resizePanel()
        Task { [weak self] in
            let error = await Task.detached(priority: .userInitiated) { MonitorJob.cancel(id) }.value
            guard let self else { return }
            self.cancelling.remove(id)
            if self.jobs.contains(where: { $0.id == id }) {
                self.cancellationMessage = error
                self.resizePanel()
                self.poll()
            }
        }
    }

    func close() {
        log.notice("Monitor closed")
        dismissed.formUnion(jobs.map(\.id))
        presented.removeAll(keepingCapacity: true)
        revealTask?.cancel()
        revealTask = nil
        advanceTask?.cancel()
        advanceTask = nil
        camera.stop()
        panel?.orderOut(nil)
        jobs = []
        selected = nil
        cancellationMessage = nil
        telemetryTask?.cancel()
        telemetryTask = nil
        lastTelemetryFetch = .distantPast
        telemetry = nil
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

    private func preparePanel() {
        if panel == nil {
            let content = NSHostingView(rootView: PrintMonitorView(controller: self, camera: camera))
            let window = MonitorPanel(contentRect: NSRect(origin: .zero, size: PrintMonitorView.size(for: jobs.count, showingCamera: camera.frame != nil, showingMessage: cancellationMessage != nil)),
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
    }

    private func showPanel() {
        refreshTelemetry()
        preparePanel()
        resizePanel()
        guard let panel else { return }
        if !panel.isVisible,
           let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let usable = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: usable.maxX - panel.frame.width - 20, y: usable.minY + 20))
        }
        log.notice("Monitor visible; frame ready: \(self.camera.frame != nil, privacy: .public)")
        panel.orderFrontRegardless()
    }

    private func resizePanel() {
        guard let panel else { return }
        let size = PrintMonitorView.size(for: jobs.count, showingCamera: camera.frame != nil, showingMessage: cancellationMessage != nil)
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
