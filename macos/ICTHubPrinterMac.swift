import AppKit
import Combine
import SwiftUI

@main
struct ICTHubPrinterMacApp: App {
    @AppStorage(MonitorAppearance.key, store: MonitorAppearance.defaults) private var monitorAppearance = MonitorAppearance.system

    var body: some Scene {
        WindowGroup {
            PrinterView()
                .frame(width: 560)
        }
        .windowResizability(.contentSize)
        Settings {
            Form {
                Picker("浮窗配色", selection: $monitorAppearance) {
                    ForEach(MonitorAppearance.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(24)
            .frame(width: 380)
        }
    }
}

struct PrintJob: Identifiable {
    let id: Int
    let name: String
    let label: String
    let detail: String
    let level: String
    let date: Date?

    init(_ value: [String: Any]) {
        id = value["id"] as? Int ?? 0
        name = value["name"] as? String ?? "未命名文件"
        label = value["label"] as? String ?? "状态暂不可读"
        detail = value["detail"] as? String ?? "请稍后刷新。"
        level = value["level"] as? String ?? "warning"
        date = (value["createdAt"] as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
    }
}

// Select the property wrapper explicitly on SDKs that also export a State macro.
private typealias ViewState<Value> = SwiftUI.State<Value>

struct PrinterView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ViewState private var title = "正在检查打印机…"
    @ViewState private var message = "正在读取连接状态和这台 Mac 的打印任务。"
    @ViewState private var level = "info"
    @ViewState private var busy = false
    @ViewState private var isInstalled = false
    @ViewState private var loginRequired = false
    @ViewState private var connection = "正在确认连接方式"
    @ViewState private var supplies = ""
    @ViewState private var jobs: [PrintJob] = []
    @ViewState private var jobsReadable = false
    @ViewState private var activeCount = 0
    @ViewState private var checkedAt: Date?
    @ViewState private var diagnostics = ""
    @ViewState private var showDetails = false
    @ViewState private var confirmRemoval = false
    @ViewState private var notice = ""
    private let timer = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    private func color(_ value: String) -> Color {
        switch value {
        case "success": return .green
        case "warning": return .orange
        case "error": return .red
        case "neutral": return .secondary
        default: return .accentColor
        }
    }

    private func symbol(_ value: String) -> String {
        switch value {
        case "success": return "checkmark.circle.fill"
        case "warning", "error": return "exclamationmark.triangle.fill"
        case "neutral": return "minus.circle"
        default: return "clock"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "printer.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                    .frame(width: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text("算法实验室·惠普打印机").font(.title2.weight(.semibold))
                    Text("ICTHub Printer").foregroundStyle(.secondary)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("刷新状态").disabled(busy)
            }

            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol(level)).foregroundStyle(color(level)).font(.title2)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.headline)
                    Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text(connection).font(.caption).foregroundStyle(.secondary)
                    if !supplies.isEmpty {
                        Text(supplies).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color(level).opacity(0.07), in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("最近任务 · 这台 Mac").font(.headline)
                    Spacer()
                    if activeCount > 0 {
                        Text("\(activeCount) 个未完成").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if jobs.isEmpty {
                    Text(jobsReadable ? "暂无打印记录。在文档中按 ⌘P 发送文件后，这里会显示进度。" : "暂时无法读取任务记录，请刷新或打开打印队列。")
                        .foregroundStyle(.secondary).font(.callout)
                        .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(jobs) { job in
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: symbol(job.level))
                                        .foregroundStyle(color(job.level)).padding(.top, 2)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(job.name).font(.callout.weight(.medium))
                                            .lineLimit(2).help(job.name).textSelection(.enabled)
                                        HStack {
                                            Text(job.label).foregroundStyle(color(job.level))
                                            Spacer()
                                            if let date = job.date {
                                                Text(date.formatted(.dateTime.month().day().hour().minute()))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }.font(.caption)
                                        Text(job.detail).font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .padding(.vertical, 11)
                                if job.id != jobs.last?.id { Divider() }
                            }
                        }
                    }
                    .frame(height: 220)
                    Text("完成状态来自打印系统，实际出纸以打印机为准。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if !notice.isEmpty {
                Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if isInstalled {
                    Button("打开打印队列") { openQueue() }.buttonStyle(.borderedProminent)
                } else {
                    Button("添加打印机") { install() }.buttonStyle(.borderedProminent).disabled(busy)
                }
                Button(loginRequired ? "登录账号" : "重新登录") {
                    perform("login", progress: "正在打开 ICTHub 登录，请在浏览器中完成授权…")
                }.disabled(busy)
                Menu("管理打印机") {
                    Button("修复打印机") { install() }.disabled(busy)
                    Button("系统打印机设置") { openSettings() }
                    Divider()
                    Button("移除打印机…", role: .destructive) { confirmRemoval = true }
                        .disabled(busy || !isInstalled)
                }
                Spacer()
            }

            DisclosureGroup("诊断详情（排查问题时使用）", isExpanded: $showDetails) {
                ScrollView {
                    Text(diagnostics.isEmpty ? "暂无诊断信息。" : diagnostics)
                        .font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 120).padding(.top, 6)
            }.font(.caption).foregroundStyle(.secondary)

            HStack {
                Text("每 15 秒自动更新")
                Spacer()
                if let checkedAt { Text("上次检查 \(checkedAt.formatted(date: .omitted, time: .standard))") }
            }.font(.caption2).foregroundStyle(.secondary)
        }
        .padding(24)
        .onAppear { refresh() }
        .onReceive(timer) { _ in
            if scenePhase == .active { refresh(clearNotice: false) }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { refresh(clearNotice: false) }
        }
        .confirmationDialog("移除这台 Mac 上的打印机和账号授权？", isPresented: $confirmRemoval) {
            Button("移除打印机", role: .destructive) {
                perform("uninstall", progress: "正在移除打印机…")
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Print-Scan-Settings.extension")!)
    }

    private func openQueue() {
        let app = URL(fileURLWithPath: "/System/Applications/Utilities/Print Center.app")
        if FileManager.default.fileExists(atPath: app.path) {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            openSettings()
        }
    }

    private func install() {
        perform("install", progress: "正在连接打印服务；如浏览器打开，请完成账号登录…")
    }

    private func refresh(clearNotice: Bool = true) {
        guard !busy else { return }
        if clearNotice { notice = "" }
        perform("status", progress: "")
    }

    private func perform(_ command: String, progress: String) {
        guard !busy else { return }
        busy = true
        if !progress.isEmpty { notice = progress }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.runBackend(command)
            DispatchQueue.main.async {
                busy = false
                guard let result, result["ok"] as? Bool == true else {
                    let error = result?["message"] as? String ?? "操作未完成，请检查网络后重试。"
                    if command == "status" {
                        title = "暂时无法更新状态"
                        message = "请刷新重试；下方任务记录可能不是最新状态。"
                        level = "warning"
                        connection = "连接尚未确认"
                        supplies = ""
                    } else { notice = error }
                    return
                }
                if command == "status" {
                    if let installed = result["installed"] as? Bool { isInstalled = installed }
                    loginRequired = result["loginRequired"] as? Bool == true
                    title = result["title"] as? String ?? "状态暂不可读"
                    message = result["message"] as? String ?? "请稍后刷新。"
                    level = result["level"] as? String ?? "warning"
                    connection = result["connectionLabel"] as? String ?? "连接尚未确认"
                    supplies = result["suppliesLabel"] as? String ?? ""
                    jobs = (result["jobs"] as? [[String: Any]] ?? []).map(PrintJob.init)
                    jobsReadable = result["jobsReadable"] as? Bool == true
                    activeCount = result["activeCount"] as? Int ?? 0
                    diagnostics = result["diagnostics"] as? String ?? ""
                    checkedAt = (result["checkedAt"] as? Double).map(Date.init(timeIntervalSince1970:))
                } else {
                    notice = command == "install" ? "打印机设置已更新。" :
                        (command == "login" ? "账号已登录。若任务仍在等待，请在打印队列中继续。" : "打印机和本机授权已移除。")
                    refresh(clearNotice: false)
                }
            }
        }
    }

    private static func runBackend(_ command: String) -> [String: Any]? {
        let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ICTHubPrinterBackend")
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = [command]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            // Drain before waiting: expanded diagnostics can fill the pipe buffer.
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch { return nil }
    }
}
