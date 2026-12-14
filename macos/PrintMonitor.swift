import AppKit
import ICTHubCUPS
import OSLog
import SwiftUI

struct MonitorJob: Identifiable, Equatable {
    struct Key: Hashable {
        let number: Int
        let created: Int
        let remote: Bool

        init(number: Int, created: Int, remote: Bool = false) {
            self.number = number
            self.created = created
            self.remote = remote
        }
    }

    let id: Key
    let name: String
    let state: UInt32
    let completed: Int
    let preRasterized: Bool

    init(id: Key, name: String, state: UInt32, completed: Int, preRasterized: Bool = false) {
        self.id = id
        self.name = name
        self.state = state
        self.completed = completed
        self.preRasterized = preRasterized
    }

    var label: String {
        switch state {
        case 3: return preRasterized ? "已预渲染 · 排队中" : "排队中"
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

    struct Queue {
        struct Pause: Equatable {
            let since: String
            let pending: [Key]
        }

        let jobs: [MonitorJob]
        let pause: Pause?
        /// Gateway clock minus this Mac's clock, when the jobs came from `/v1/my-jobs`.
        var remoteClockOffset: TimeInterval? = nil
        var paused: Bool { pause != nil }
    }

    private static func pauseTime() -> String? {
        guard let destination = cupsGetNamedDest(nil, queueName, nil) else { return nil }
        defer { cupsFreeDests(1, destination) }
        let info = destination.pointee
        guard let state = cupsGetOption("printer-state", info.num_options, info.options),
              String(cString: state) == "5" else { return nil }
        return cupsGetOption("printer-state-change-time", info.num_options, info.options)
            .map { String(cString: $0) } ?? ""
    }

    private static let keyFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ICTHubPrinter/monitor.key")
    private static let remoteSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.0
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }()

    private struct RemoteJobsResponse: Decodable {
        struct Item: Decodable {
            let id: Int
            let name: String
            let state: UInt32
            let created: Int
            let completed: Int
            let preRasterized: Bool?
        }
        let jobs: [Item]
        let serverTime: Int?
    }

    private static func readMonitorKey() -> String? {
        guard let raw = try? String(contentsOf: keyFile, encoding: .utf8) else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.count == 43 ? key : nil
    }

    private static func readRemoteQueue() -> Queue? {
        guard let key = readMonitorKey(),
              let url = URL(string: "http://127.0.0.1:18765/v1/my-jobs") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2.0)
        request.setValue(key, forHTTPHeaderField: "X-ICTHub-Print-Monitor")
        let semaphore = DispatchSemaphore(value: 0)
        var result: Queue?
        remoteSession.dataTask(with: request) { data, response, _ in
            defer { semaphore.signal() }
            guard let data, (response as? HTTPURLResponse)?.statusCode == 200,
                  let decoded = try? JSONDecoder().decode(RemoteJobsResponse.self, from: data) else { return }
            let jobs: [MonitorJob] = decoded.jobs.compactMap { item in
                guard item.id > 0, item.created > 0 else { return nil }
                return MonitorJob(
                    id: Key(number: item.id, created: item.created, remote: true),
                    name: item.name.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                    state: item.state,
                    completed: item.completed,
                    preRasterized: item.preRasterized == true
                )
            }
            let offset = decoded.serverTime.map { TimeInterval($0) - Date().timeIntervalSince1970 }
            result = Queue(jobs: jobs, pause: nil, remoteClockOffset: offset)
        }.resume()
        _ = semaphore.wait(timeout: .now() + 2.2)
        return result
    }

    private static func cancelRemoteJob(_ id: Int) -> String? {
        guard let key = readMonitorKey(),
              let url = URL(string: "http://127.0.0.1:18765/v1/my-jobs/\(id)/cancel") else {
            return "暂时无法连接打印后台"
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4.0)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "X-ICTHub-Print-Monitor")
        let semaphore = DispatchSemaphore(value: 0)
        var errorMessage: String? = "取消失败，请稍后重试"
        remoteSession.dataTask(with: request) { _, response, _ in
            defer { semaphore.signal() }
            if let code = (response as? HTTPURLResponse)?.statusCode {
                if code == 200 { errorMessage = nil }
                else if code == 404 || code == 409 { errorMessage = "这项任务已结束" }
            }
        }.resume()
        _ = semaphore.wait(timeout: .now() + 4.5)
        return errorMessage
    }

    static func readQueue(preferRemote: Bool = false) -> Queue? {
        var pointer: UnsafeMutablePointer<cups_job_t>?
        let count = cupsGetJobs(&pointer, queueName, 1, CUPS_WHICHJOBS_ALL)
        guard count >= 0, cupsLastError().rawValue < 0x0400 else {
            return preferRemote ? readRemoteQueue() : nil
        }
        var localJobs: [MonitorJob] = []
        if let pointer {
            defer { cupsFreeJobs(count, pointer) }
            localJobs = UnsafeBufferPointer(start: pointer, count: Int(count)).compactMap { job in
                guard job.id > 0, job.creation_time > 0 else { return nil }
                let name = job.title.map { String(cString: $0) } ?? "未命名文档"
                return MonitorJob(id: Key(number: Int(job.id), created: Int(job.creation_time), remote: false),
                                  name: name.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                                  state: job.state.rawValue, completed: Int(job.completed_time))
            }
        }
        let pause = localJobs.contains(where: \.outstanding) ? pauseTime().map {
            Queue.Pause(since: $0, pending: localJobs.filter { $0.state == 3 || $0.state == 6 }.map(\.id))
        } : nil
        if pause != nil {
            return Queue(jobs: localJobs, pause: pause)
        }
        let now = Int(Date().timeIntervalSince1970)
        let recentLocal = localJobs.contains { $0.outstanding || (now - $0.id.created) <= 45 }
        if preferRemote || recentLocal, let remote = readRemoteQueue() {
            return remote
        }
        return Queue(jobs: localJobs, pause: nil)
    }

    static func cancel(_ key: Key) -> String? {
        if key.remote {
            return cancelRemoteJob(key.number)
        }
        guard let queue = readQueue() else { return "暂时无法读取打印队列" }
        guard let job = queue.jobs.first(where: { $0.id == key }), job.outstanding else {
            return "这项任务已结束"
        }
        let status = cupsCancelJob2(nil, queueName, Int32(key.number), 0)
        if status.rawValue < 0x0400 { return nil }
        return "取消失败，请在系统打印队列查看任务"
    }

    static func failedUpload(in queue: Queue) -> Key? {
        queue.pause?.pending.first(where: uploadFailed)
    }

    private static func uploadFailed(_ key: Key) -> Bool {
        guard let request = ippNewRequest(IPP_OP_GET_JOB_ATTRIBUTES) else { return false }
        ippAddString(request, IPP_TAG_OPERATION, IPP_TAG_URI, "job-uri", nil,
                     "ipp://localhost/jobs/\(key.number)")
        ippAddString(request, IPP_TAG_OPERATION, IPP_TAG_NAME, "requesting-user-name", nil, cupsUser())
        guard let response = cupsDoRequest(nil, request, "/jobs/") else { return false }
        defer { ippDelete(response) }
        guard ippGetStatusCode(response).rawValue < 0x0400,
              let reasons = ippFindAttribute(response, "job-state-reasons", IPP_TAG_KEYWORD),
              ippContainsString(reasons, "printer-stopped") != 0,
              let attribute = ippFindAttribute(response, "job-printer-state-message", IPP_TAG_TEXT),
              let message = ippGetString(attribute, 0, nil) else { return false }
        // An explicit backend stop can bypass the configured CUPS error policy.
        return String(cString: message) == "Unable to add document to print job."
    }

    static func resumeQueue(skipping key: Key?, confirmedUploadFailure: Bool) -> String? {
        guard let queue = readQueue() else { return "暂时无法读取打印队列" }
        guard queue.paused else { return nil }
        if let key {
            if confirmedUploadFailure {
                guard queue.pause?.pending.contains(key) == true, uploadFailed(key) else { return nil }
            }
            if let error = cancel(key) { return error }
        }

        guard let request = ippNewRequest(IPP_OP_RESUME_PRINTER) else {
            return "暂时无法恢复队列"
        }
        ippAddString(request, IPP_TAG_OPERATION, IPP_TAG_URI, "printer-uri", nil,
                     "ipp://localhost/printers/\(queueName)")
        ippAddString(request, IPP_TAG_OPERATION, IPP_TAG_NAME, "requesting-user-name", nil, cupsUser())
        if let response = cupsDoRequest(nil, request, "/admin/") {
            defer { ippDelete(response) }
            if ippGetStatusCode(response).rawValue < 0x0400 { return nil }
        }
        return "恢复失败，请在系统打印队列继续"
    }
}

struct MonitorTelemetry: Decodable {
    struct Supply: Decodable, Identifiable {
        let name: String
        let type: String?
        let color: String?
        let levelPercent: Int?
        let levelLabel: String?
        let low: Bool?
        let veryLow: Bool?
        let channels: [String: Int]?
        var id: String { "\(name)-\(color ?? "")" }
    }

    struct Calibration: Decodable, Equatable {
        let needed: Bool
        let stage: String?
        let title: String?
        let subtitle: String?
    }

    let online: Bool
    let stale: Bool
    let state: String?
    let stateLabel: String
    let paperEmpty: Bool?
    let paperLabel: String
    let supplies: [Supply]
    let suppliesApproximate: Bool?
    let calibration: Calibration?
    let checkedAt: Date
    let loginRequired: Bool?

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
    var isPaperEmpty: Bool { current && paperEmpty == true }
    var ink: [Supply] {
        guard current else { return [] }
        return supplies
            .filter { $0.type == "ink-cartridge" }
            .sorted { ($0.color == "#000000" ? 0 : 1) < ($1.color == "#000000" ? 0 : 1) }
    }
}

@MainActor
final class PrintMonitorController: NSObject, NSApplicationDelegate, ObservableObject {
    @Published private(set) var jobs: [MonitorJob] = []
    @Published private(set) var selected: MonitorJob.Key?
    @Published private(set) var queuePaused = false
    @Published private(set) var cancelling: Set<MonitorJob.Key> = []
    @Published private(set) var queueMessage: String?
    @Published private(set) var restoringQueue = false
    @Published private(set) var telemetry: MonitorTelemetry?
    @Published private(set) var manualGuideOpen = false

    var showingGuide: Bool { manualGuideOpen || telemetry?.calibration?.needed == true }
    /// The agent refuses jobs once its sign-in is gone while CUPS still reports them as printing.
    var loginRequired: Bool { telemetry?.loginRequired == true }
    var notice: String? { queueMessage ?? (loginRequired ? "登录已失效，请在 ICTHub Printer 中重新登录" : nil) }

    func toggleGuide() {
        manualGuideOpen.toggle()
        resizePanel()
    }

    func dismissGuide() {
        manualGuideOpen = false
        resizePanel()
    }

    let camera = MonitorCamera()
    private let log = Logger(subsystem: "top.icthub.printer", category: "monitor")
    private let started = Int(Date().timeIntervalSince1970)
    private var dismissed: Set<MonitorJob.Key> = []
    private var closedAt: TimeInterval?
    private var remoteClockOffset: TimeInterval = 0
    private var presented: Set<MonitorJob.Key> = []
    private var revealTask: Task<Void, Never>?
    private var advanceTask: Task<Void, Never>?
    private var pollTimer: Timer?
    private var eventTask: Task<Void, Never>?
    private var readingJobs = false
    private var pollQueued = false
    private var checkedPause: MonitorJob.Queue.Pause?
    private var clearedFailedUploads: Set<MonitorJob.Key> = []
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
        startEventStream()
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func startEventStream() {
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            let keyFile = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/ICTHubPrinter/monitor.key")
            let url = URL(string: "http://127.0.0.1:18765/v1/print-events")!
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 0
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            while !Task.isCancelled {
                guard let key = try? String(contentsOf: keyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                      key.count == 43 else {
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
                request.setValue(key, forHTTPHeaderField: "X-ICTHub-Print-Monitor")
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        try? await Task.sleep(for: .seconds(1.5))
                        continue
                    }
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if line == "print" {
                            await MainActor.run { self?.poll(forceRemote: true) }
                        }
                    }
                } catch {
                    // Agent may be restarting; reconnect shortly while timer keeps polling.
                }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private func poll(forceRemote: Bool = false) {
        applyAppearance()
        if !jobs.isEmpty { refreshTelemetry() }
        guard !readingJobs else {
            pollQueued = true
            return
        }
        readingJobs = true
        pollQueued = false
        let checked = checkedPause
        let preferRemote = forceRemote || !jobs.isEmpty
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                let queue = MonitorJob.readQueue(preferRemote: preferRemote)
                let failed = queue.flatMap { $0.pause != checked ? MonitorJob.failedUpload(in: $0) : nil }
                return (queue, failed)
            }.value
            guard let self else { return }
            self.readingJobs = false
            let (queue, failed) = result
            if let current = queue {
                if let offset = current.remoteClockOffset { self.remoteClockOffset = offset }
                self.checkedPause = current.pause
                self.updateJobs(current.jobs, paused: current.paused)
                if let failed { self.restoreQueue(skipping: failed, confirmedUploadFailure: true) }
            }
            if self.pollQueued {
                self.pollQueued = false
                self.poll()
            }
        }
    }

    func updateJobs(_ current: [MonitorJob], paused: Bool = false) {
        let now = Int(Date().timeIntervalSince1970)
        let physicalProcessing = telemetry?.current == true && telemetry?.state == "processing"
        var byID = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
        let accepted = current.filter { rawJob in
            !dismissed.contains(rawJob.id) && !predatesClose(rawJob.id) &&
                (byID[rawJob.id] != nil || rawJob.id.created >= started || rawJob.outstanding)
        }
        // Gateway jobs from /v1/my-jobs replace the temporary local-CUPS shadows, but only once the
        // gateway has something to show: otherwise the list flips between the shadow and nothing on
        // alternate polls, and the panel flickers.
        if accepted.contains(where: { $0.id.remote }) {
            byID = byID.filter { $0.key.remote }
        }
        for rawJob in accepted {
            var job = rawJob
            // Defensive guard: with ?waitjob=false on local CUPS, never falsely mark a local-only
            // job Completed while the physical printer on pi4 is still printing.
            if !job.id.remote && job.state == 9 && (physicalProcessing || (now - job.id.created) < 6) {
                job = MonitorJob(id: job.id, name: job.name, state: 5, completed: 0, preRasterized: job.preRasterized)
            }
            byID[job.id] = job.state == 7 && clearedFailedUploads.contains(job.id)
                ? MonitorJob(id: job.id, name: job.name, state: 8, completed: job.completed, preRasterized: job.preRasterized)
                : job
        }
        let ordered = byID.values.sorted {
            ($0.id.created, $0.id.number) < ($1.id.created, $1.id.number)
        }
        guard ordered != jobs || paused != queuePaused else { return }
        let priorJob = job
        queuePaused = paused
        jobs = ordered
        if let currentSelected = selected, !ordered.contains(where: { $0.id == currentSelected }) {
            selected = nil
        }
        resizePanel()
        if selected == nil, let target = nextJob ?? ordered.last {
            focus(target)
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
        // Show the floating monitor immediately on Cmd+P rather than hiding for up to 7 seconds;
        // the panel expands seamlessly as soon as the first camera frame arrives.
        reveal(id)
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
        guard !restoringQueue, !cancelling.contains(id),
              jobs.contains(where: { $0.id == id && $0.outstanding }) else { return }
        cancelling.insert(id)
        queueMessage = nil
        resizePanel()
        Task { [weak self] in
            let error = await Task.detached(priority: .userInitiated) { MonitorJob.cancel(id) }.value
            guard let self else { return }
            self.cancelling.remove(id)
            if self.jobs.contains(where: { $0.id == id }) {
                self.queueMessage = error
                self.resizePanel()
                self.poll()
            }
        }
    }

    func resumeQueue(skippingCurrent: Bool = false) {
        guard let job, job.outstanding else { return }
        restoreQueue(skipping: skippingCurrent ? job.id : nil)
    }

    private func restoreQueue(skipping key: MonitorJob.Key?, confirmedUploadFailure: Bool = false) {
        guard queuePaused, !restoringQueue, cancelling.isEmpty else { return }
        if confirmedUploadFailure, let key { clearedFailedUploads.insert(key) }
        restoringQueue = true
        queueMessage = nil
        resizePanel()
        Task { [weak self] in
            let error = await Task.detached(priority: .userInitiated) {
                MonitorJob.resumeQueue(skipping: key, confirmedUploadFailure: confirmedUploadFailure)
            }.value
            guard let self else { return }
            self.restoringQueue = false
            if self.job != nil {
                self.queueMessage = error
                self.resizePanel()
            }
            self.poll()
        }
    }

    /// Closing hides every print that existed by then. The same print is local CUPS job N here and
    /// gateway job M on the Pi, so dismissing only the keys on screen let the other identity reopen
    /// the panel; anything created before the close stays hidden until a newer job arrives.
    private func predatesClose(_ id: MonitorJob.Key) -> Bool {
        guard let closedAt else { return false }
        // Gateway times come from the Pi's clock; shift them onto this Mac's clock first.
        return TimeInterval(id.created) - (id.remote ? remoteClockOffset : 0) <= closedAt
    }

    func close() {
        log.notice("Monitor closed")
        closedAt = Date().timeIntervalSince1970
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
        queueMessage = nil
        telemetryTask?.cancel()
        telemetryTask = nil
        lastTelemetryFetch = .distantPast
        telemetry = nil
    }

    private func refreshTelemetry() {
        let interval: TimeInterval = jobs.contains(where: \.outstanding) ? 2.5 : 12
        guard telemetryTask == nil, Date().timeIntervalSince(lastTelemetryFetch) >= interval else { return }
        lastTelemetryFetch = Date()
        telemetryTask = Task { [weak self] in
            let status = await MonitorTelemetry.read()
            guard !Task.isCancelled, let self else { return }
            let priorGuide = self.showingGuide
            let priorNotice = self.notice != nil
            self.telemetry = status
            self.telemetryTask = nil
            if self.showingGuide != priorGuide || (self.notice != nil) != priorNotice {
                self.resizePanel()
            }
        }
    }

    private func preparePanel() {
        if panel == nil {
            let content = NSHostingView(rootView: PrintMonitorView(controller: self, camera: camera))
            let window = MonitorPanel(contentRect: NSRect(origin: .zero, size: PrintMonitorView.size(for: jobs.count, showingCamera: camera.frame != nil, showingMessage: notice != nil, showingGuide: showingGuide)),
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
        let size = PrintMonitorView.size(for: jobs.count, showingCamera: camera.frame != nil, showingMessage: notice != nil, showingGuide: showingGuide)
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
