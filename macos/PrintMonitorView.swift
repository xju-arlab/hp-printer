import SwiftUI

struct PrintMonitorView: View {
    private static let width: CGFloat = 392
    private static let padding: CGFloat = 17
    private static let cameraHeight = (width - 2 * padding) * 3 / 4
    private static let queueRowHeight: CGFloat = 35
    private static func queueHeight(_ rows: Int) -> CGFloat { CGFloat(min(rows, 3)) * queueRowHeight }
    static func size(for jobs: Int, showingCamera: Bool, showingMessage: Bool, showingGuide: Bool = false) -> CGSize {
        let queue = jobs > 1 ? queueHeight(jobs - 1) + 47 : 0
        let guide: CGFloat = showingGuide ? 260 : 0
        return CGSize(width: width, height: (showingCamera ? cameraHeight : 28) + 259 + queue + guide + (showingMessage ? 26 : 0))
    }
    private static let beijingTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()
    @ObservedObject var controller: PrintMonitorController
    @ObservedObject var camera: MonitorCamera
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @SwiftUI.State private var hoveringClose = false

    private var dark: Bool { colorScheme == .dark }
    private var background: Color { dark ? Color(red: 0.055, green: 0.080, blue: 0.112) : Color(red: 0.98, green: 0.99, blue: 1) }
    private var surface: Color { dark ? Color(red: 0.096, green: 0.128, blue: 0.169) : Color(red: 0.93, green: 0.95, blue: 0.98) }
    private var secondary: Color { dark ? Color(red: 0.65, green: 0.72, blue: 0.80) : Color(red: 0.31, green: 0.37, blue: 0.44) }
    private var accent: Color { dark ? Color(red: 0.37, green: 0.76, blue: 0.99) : Color(red: 0.06, green: 0.37, blue: 0.66) }
    private var mint: Color { dark ? Color(red: 0.41, green: 0.85, blue: 0.68) : Color(red: 0.05, green: 0.45, blue: 0.29) }
    private var amber: Color { dark ? Color(red: 1.0, green: 0.73, blue: 0.37) : Color(red: 0.53, green: 0.32, blue: 0.03) }
    private var inkBlack: Color { dark ? .white.opacity(0.75) : Color(red: 0.23, green: 0.28, blue: 0.34) }
    private var inkCyan: Color { dark ? Color(red: 0.22, green: 0.80, blue: 0.96) : Color(red: 0.02, green: 0.56, blue: 0.72) }
    private var inkMagenta: Color { dark ? Color(red: 0.96, green: 0.44, blue: 0.71) : Color(red: 0.78, green: 0.14, blue: 0.45) }
    private var inkYellow: Color { dark ? Color(red: 0.98, green: 0.80, blue: 0.24) : Color(red: 0.76, green: 0.54, blue: 0.02) }

    var body: some View {
        let size = Self.size(for: controller.jobs.count, showingCamera: camera.frame != nil,
                             showingMessage: controller.queueMessage != nil, showingGuide: controller.showingGuide)
        VStack(alignment: .leading, spacing: 12) {
            header
            if controller.showingGuide {
                let calib = controller.telemetry?.calibration
                AlignmentGuideView(
                    calibrationNeeded: calib?.needed == true,
                    title: calib?.title ?? "",
                    subtitle: calib?.subtitle ?? "",
                    onDismiss: calib?.needed == true ? nil : { controller.dismissGuide() }
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let job = controller.job ?? controller.jobs.last { taskCard(job) }
            if controller.queuePaused && controller.job?.outstanding == true {
                queueRecovery
            } else if let frame = camera.frame {
                cameraCard(frame)
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "video")
                    Text(camera.active ? camera.status : "暂无画面")
                        .lineLimit(1)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(secondary)
                .frame(height: 28)
            }
            telemetryCard
            if !controller.otherJobs.isEmpty { taskQueue }
            if let message = controller.queueMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(amber)
            }
        }
        .padding(Self.padding)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .foregroundStyle(.primary)
        .background(background, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous).strokeBorder(.primary.opacity(0.13)))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "printer.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 35, height: 35)
                .background(accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            Text("HP DeskJet 4900").font(.system(size: 14, weight: .semibold))
            Spacer()
            Button(action: controller.toggleGuide) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(controller.showingGuide ? accent : secondary)
                    .frame(width: 28, height: 28)
                    .background((controller.showingGuide ? accent.opacity(0.14) : Color.primary.opacity(0.05)), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("对齐与画质动画引导")
            .help("对齐与彩打画质动画引导")
            Button(action: controller.close) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(.primary.opacity(hoveringClose ? 0.10 : 0), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringClose = $0 }
            .accessibilityLabel("关闭打印监看")
            .help("关闭")
        }
    }

    private func taskCard(_ job: MonitorJob) -> some View {
        let paused = controller.queuePaused && job.outstanding
        let running = job.inProgress && !paused
        let tint = job.state == 9 ? mint : running ? accent : amber
        return HStack(spacing: 11) {
            ZStack {
                Circle().fill(tint.opacity(0.13))
                if running && !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        let seconds = context.date.timeIntervalSinceReferenceDate
                        Circle().trim(from: 0.10, to: 0.75)
                            .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .padding(2)
                            .rotationEffect(.degrees((seconds.truncatingRemainder(dividingBy: 1.7)) * 360 / 1.7))
                    }
                }
                Image(systemName: job.state == 9 ? "checkmark" : job.state == 8 ? "exclamationmark" :
                      job.state == 7 ? "minus" : running ? "printer" : "pause.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 38, height: 38)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if job.state != 9 {
                    Text(paused ? "队列已暂停" : job.label).font(.system(size: 17, weight: .semibold)).foregroundStyle(tint)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                jobName(job, prominent: job.state == 9)
            }
            Spacer(minLength: 2)
            VStack(alignment: .trailing, spacing: 4) {
                jobTime(job)
                if job.state == 9 {
                    Text(job.completionDuration ?? job.label)
                        .font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(mint)
                        .accessibilityLabel("已完成，\(job.completionDuration ?? "")")
                } else if job.outstanding && !paused {
                    cancelButton(job)
                }
            }
            .fixedSize()
        }
        .padding(11)
        .frame(height: 73)
        .background(tint.opacity(job.state == 9 ? 0.11 : 0.065), in: RoundedRectangle(cornerRadius: 12))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: job.state)
    }

    private var queueRecovery: some View {
        HStack(spacing: 10) {
            Button {
                controller.resumeQueue()
            } label: {
                Label("恢复队列", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(accent)

            Button("取消此任务并继续") {
                controller.resumeQueue(skippingCurrent: true)
            }
            .buttonStyle(.bordered)
            Spacer(minLength: 0)
            if controller.restoringQueue { ProgressView().controlSize(.small) }
        }
        .controlSize(.small)
        .disabled(controller.restoringQueue || !controller.cancelling.isEmpty)
        .frame(height: 28)
    }

    private func cameraCard(_ frame: NSImage) -> some View {
        let paperEmpty = controller.telemetry?.isPaperEmpty == true
        return ZStack(alignment: .topLeading) {
            Image(nsImage: frame).resizable().interpolation(.medium).scaledToFill()
                .frame(width: Self.width - 2 * Self.padding, height: Self.cameraHeight)
                .accessibilityLabel("出纸口实时画面")
            if paperEmpty {
                paperEmptyCameraOverlay
                    .transition(.opacity)
            }
            if camera.active {
                liveDot
                    .padding(9)
                    .accessibilityLabel("实时画面")
            }
        }
        .frame(height: Self.cameraHeight)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var paperEmptyCameraOverlay: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1.0 : 1.0 / 60.0)) { context in
            let cycle = 1.65
            let raw = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle) / cycle
            // Asymmetric urgent pulse: crisp rise (0..0.34), controlled breath decay (0.34..1.0)
            let pulse: Double = {
                if reduceMotion { return 0.65 }
                if raw < 0.34 {
                    let u = raw / 0.34
                    return 1.0 - pow(1.0 - u, 3)
                }
                let u = (raw - 0.34) / 0.66
                return 0.5 * (1.0 + cos(u * .pi))
            }()
            let ringExpand = reduceMotion ? 0.35 : raw
            let crimson = Color(red: 0.94, green: 0.16, blue: 0.22)
            let brightRed = Color(red: 1.0, green: 0.27, blue: 0.26)

            ZStack {
                // Full-frame breathing crimson wash + darker perimeter vignette (keeps video readable)
                crimson.opacity(0.11 + pulse * 0.20)
                RadialGradient(
                    colors: [
                        Color.clear,
                        crimson.opacity(0.14 + pulse * 0.24),
                        Color(red: 0.45, green: 0.03, blue: 0.06).opacity(0.32 + pulse * 0.22),
                    ],
                    center: .center,
                    startRadius: 34,
                    endRadius: 195
                )

                // Pulsing inner crimson alert frame
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(brightRed.opacity(0.45 + pulse * 0.50), lineWidth: 2.2)

                // Center red warning triangle + exclamation mark & bottom "缺纸" badge
                VStack(spacing: 10) {
                    ZStack {
                        // Expanding danger sonar halo
                        Circle()
                            .strokeBorder(brightRed.opacity((1.0 - ringExpand) * 0.65), lineWidth: 2)
                            .frame(width: 58 + ringExpand * 40, height: 58 + ringExpand * 40)

                        // Frosted crimson-obsidian medallion for razor-sharp contrast over any video background
                        Circle()
                            .fill(Color(red: 0.09, green: 0.02, blue: 0.03).opacity(0.76))
                            .frame(width: 64, height: 64)
                            .overlay(
                                Circle()
                                    .strokeBorder(brightRed.opacity(0.55 + pulse * 0.40), lineWidth: 1.4)
                            )
                            .shadow(color: crimson.opacity(0.55 * pulse), radius: 14)

                        // Sharp red warning triangle with white exclamation mark
                        ZStack {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 32, weight: .bold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Color.white, brightRed)
                                .offset(y: -1.5)
                        }
                        .scaleEffect(1.0 + pulse * 0.08)
                    }
                    .frame(width: 88, height: 74)

                    VStack(spacing: 2) {
                        Text("缺纸")
                            .font(.system(size: 14.5, weight: .bold))
                            .tracking(1.5)
                            .foregroundStyle(.white)
                        Text("请补纸后继续")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.80))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Color(red: 0.11, green: 0.02, blue: 0.03).opacity(0.84), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(brightRed.opacity(0.55 + pulse * 0.35), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.45), radius: 8, y: 3)
                }
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("缺纸警告，请补纸后继续")
        }
    }

    private var liveDot: some View {
        Group {
            if reduceMotion {
                Circle().fill(mint).frame(width: 8, height: 8)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    let period = 1.8
                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
                    let pulse = (1 - cos(phase / period * 2 * .pi)) / 2
                    Circle().fill(mint)
                        .frame(width: 8, height: 8)
                        .scaleEffect(0.9 + pulse * 0.2)
                        .opacity(0.82 + pulse * 0.18)
                }
            }
        }
        .frame(width: 16, height: 16)
    }

    private var telemetryCard: some View {
        let telemetry = controller.telemetry
        let ink = telemetry?.ink ?? []
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 6))
                    .foregroundStyle(telemetry?.current == true ? mint : secondary)
                Text(telemetry?.stateLabel ?? "设备状态暂不可读")
                    .foregroundStyle(.primary)
                Spacer(minLength: 3)
                Image(systemName: "doc.plaintext").accessibilityHidden(true)
                Text(telemetry?.paperLabel ?? "纸张状态暂不可读")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(secondary)
            if ink.isEmpty {
                Text("墨盒状态暂不可读").font(.system(size: 11)).foregroundStyle(secondary)
                    .frame(height: 25, alignment: .leading)
            } else {
                HStack(spacing: 14) {
                    ForEach(ink.prefix(2)) { supply in
                        inkGauge(supply, approximate: telemetry?.suppliesApproximate ?? true)
                    }
                }
            }
        }
        .padding(11)
        .frame(height: 76, alignment: .topLeading)
        .background(surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func inkGauge(_ supply: MonitorTelemetry.Supply, approximate: Bool) -> some View {
        let level = supply.levelPercent.flatMap { (0...100).contains($0) ? $0 : nil }
        let isLow = supply.low == true
        let tint = isLow ? amber : supply.color == "#000000" ? inkBlack : accent
        let cmy: (Int, Int, Int)? = {
            guard let ch = supply.channels,
                  let c = ch["C"], let m = ch["M"], let y = ch["Y"],
                  (0...100).contains(c), (0...100).contains(m), (0...100).contains(y) else { return nil }
            return (c, m, y)
        }()
        let readout: String = {
            if let (c, m, y) = cmy {
                if c == 0 && m == 0 && y == 0 { return "余量极低" }
                return "青\(c) 红\(m) 黄\(y)"
            }
            guard let level else { return "—" }
            if level == 0 { return "余量极低" }
            return approximate ? "约 \(level)%" : "\(level)%"
        }()
        let tooltip: String = {
            if let (c, m, y) = cmy {
                return "\(supply.name)：青 \(c)% · 品红 \(m)% · 黄 \(y)%"
            }
            if let label = supply.levelLabel, !label.isEmpty {
                return "\(supply.name)：\(label)"
            }
            return "\(supply.name)：\(readout)"
        }()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                Text(supply.name).foregroundStyle(secondary).lineLimit(1)
                if isLow { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(amber) }
                Spacer(minLength: 2)
                Text(readout).monospacedDigit().foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(.system(size: 10, weight: .medium))
            if let (c, m, y) = cmy {
                HStack(spacing: 3) {
                    channelBar(level: c, color: c <= 5 ? amber : inkCyan)
                    channelBar(level: m, color: m <= 5 ? amber : inkMagenta)
                    channelBar(level: y, color: y <= 5 ? amber : inkYellow)
                }
                .frame(height: 4)
            } else {
                channelBar(level: level ?? 0, color: tint, showMinimalWhenZero: level == 0 && isLow)
                    .frame(height: 4)
            }
        }
        .help(tooltip)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tooltip)
        .accessibilityHint(isLow ? "墨量偏低，建议及时更换" : "")
    }

    private func channelBar(level: Int, color: Color, showMinimalWhenZero: Bool = false) -> some View {
        let clamped = max(0, min(100, level))
        return GeometryReader { space in
            let ratio: CGFloat = clamped > 0 ? max(CGFloat(clamped) / 100, 0.08) : (showMinimalWhenZero ? 0.08 : 0)
            Capsule().fill(.primary.opacity(0.10)).overlay(alignment: .leading) {
                if ratio > 0 {
                    Capsule().fill(color).frame(width: max(4, space.size.width * ratio))
                }
            }
        }
    }

    private func jobName(_ job: MonitorJob, prominent: Bool = false) -> some View {
        Text(job.name.isEmpty ? "未命名文档" : job.name)
            .font(.system(size: prominent ? 14 : 12, weight: prominent ? .medium : .regular))
            .foregroundStyle(prominent ? Color.primary : secondary)
            .lineLimit(1).truncationMode(.middle)
    }

    private func jobTime(_ job: MonitorJob) -> some View {
        let time = Self.beijingTime.string(from: job.timestamp)
        return Text(time)
            .font(.system(size: 10, weight: .medium)).monospacedDigit()
            .foregroundStyle(secondary)
            .accessibilityLabel("北京时间 \(time)")
    }

    private func jobDetails(_ job: MonitorJob) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            jobName(job)
            jobTime(job)
        }
    }

    private var taskQueue: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("队列", systemImage: "list.bullet")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                let waiting = controller.otherJobs.filter(\.outstanding).count
                if waiting > 0 {
                    Text("\(waiting) 项待处理").font(.system(size: 10)).foregroundStyle(secondary)
                }
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(controller.otherJobs) { job in
                        if controller.canReviewQueue {
                            Button { controller.select(job.id) } label: { queueRow(job) }
                                .buttonStyle(.plain)
                        } else {
                            queueRow(job)
                        }
                    }
                }
            }
            .frame(height: Self.queueHeight(controller.otherJobs.count))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func cancelButton(_ job: MonitorJob) -> some View {
        let waiting = controller.cancelling.contains(job.id)
        return Button {
            controller.cancel(job.id)
        } label: {
            if waiting {
                ProgressView().controlSize(.small).frame(width: 25, height: 21)
            } else {
                Image(systemName: "stop.circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(secondary)
                    .frame(width: 25, height: 21)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(waiting || controller.restoringQueue)
        .accessibilityLabel("取消任务 \(job.name)")
        .help("取消打印任务")
    }

    private func queueRow(_ job: MonitorJob) -> some View {
        HStack(spacing: 9) {
            Image(systemName: job.state == 9 ? "checkmark.circle" : "doc")
                .font(.system(size: 11)).foregroundStyle(job.state == 9 ? mint : secondary)
                .frame(width: 15)
                .accessibilityHidden(true)
            jobDetails(job)
            Spacer(minLength: 5)
            Text(job.completionDuration ?? job.label)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(job.state == 9 ? mint : secondary)
                .fixedSize()
            if job.outstanding { cancelButton(job) }
        }
        .frame(height: Self.queueRowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
