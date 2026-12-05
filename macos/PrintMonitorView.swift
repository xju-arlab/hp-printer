import SwiftUI

struct PrintMonitorView: View {
    private static let width: CGFloat = 392
    private static let padding: CGFloat = 17
    private static let cameraHeight = (width - 2 * padding) * 3 / 4
    static func size(for jobs: Int) -> CGSize { CGSize(width: width, height: cameraHeight + (jobs > 1 ? 287 : 259)) }
    private static let beijingTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "MM-dd HH:mm:ss"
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

    var body: some View {
        let size = Self.size(for: controller.jobs.count)
        VStack(alignment: .leading, spacing: 12) {
            header
            if let job = controller.job { taskCard(job) }
            cameraCard
            telemetryCard
            if controller.jobs.count > 1 { jobPicker }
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
        let tint = job.state == 9 ? mint : job.inProgress ? accent : amber
        return HStack(spacing: 11) {
            ZStack {
                Circle().fill(tint.opacity(0.13))
                if job.inProgress && !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        let seconds = context.date.timeIntervalSinceReferenceDate
                        Circle().trim(from: 0.10, to: 0.75)
                            .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .padding(2)
                            .rotationEffect(.degrees((seconds.truncatingRemainder(dividingBy: 1.7)) * 360 / 1.7))
                    }
                }
                Image(systemName: job.state == 9 ? "checkmark" : job.state == 8 ? "exclamationmark" :
                      job.state == 7 ? "minus" : job.inProgress ? "printer" : "pause.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 38, height: 38)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.label).font(.system(size: 17, weight: .semibold)).foregroundStyle(tint)
                    .accessibilityAddTraits(.updatesFrequently)
                Text(job.name.isEmpty ? "未命名文档" : job.name)
                    .font(.system(size: 12)).foregroundStyle(secondary).lineLimit(1).truncationMode(.middle)
                Text(Self.beijingTime.string(from: job.timestamp))
                    .font(.system(size: 10)).monospacedDigit().foregroundStyle(secondary)
                    .accessibilityLabel("北京时间 \(Self.beijingTime.string(from: job.timestamp))")
            }
            Spacer(minLength: 0)
            if let duration = job.completionDuration {
                Text(duration).font(.system(size: 11)).foregroundStyle(secondary).fixedSize()
            }
        }
        .padding(11)
        .frame(height: 73)
        .background(tint.opacity(job.state == 9 ? 0.11 : 0.065), in: RoundedRectangle(cornerRadius: 12))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: job.state)
    }

    private var cameraCard: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(dark ? 0.53 : 0.88)
            if let frame = camera.frame {
                Image(nsImage: frame).resizable().interpolation(.medium).scaledToFill()
                    .frame(width: Self.width - 2 * Self.padding, height: Self.cameraHeight)
                    .accessibilityLabel("出纸口实时画面")
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "video.slash").font(.system(size: 20))
                    if camera.active { Text(camera.status).font(.system(size: 12)) }
                }
                .foregroundStyle(Color(red: 0.69, green: 0.75, blue: 0.83))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if camera.frame != nil {
                Circle().fill(camera.active ? mint : secondary)
                    .frame(width: 7, height: 7)
                    .padding(5)
                    .background(.black.opacity(0.72), in: Circle())
                    .padding(9)
                    .accessibilityLabel(camera.active ? "实时画面" : "最后画面")
            }
        }
        .frame(height: Self.cameraHeight)
        .clipShape(RoundedRectangle(cornerRadius: 12))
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
                HStack(spacing: 15) {
                    ForEach(ink.prefix(2)) { supply in inkGauge(supply) }
                }
            }
        }
        .padding(11)
        .frame(height: 76, alignment: .topLeading)
        .background(surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func inkGauge(_ supply: MonitorTelemetry.Supply) -> some View {
        let level = supply.levelPercent.flatMap { (0...100).contains($0) ? $0 : nil }
        let tint = supply.low == true ? amber : supply.color == "#000000" ? inkBlack : accent
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(supply.name).foregroundStyle(secondary).lineLimit(1)
                if supply.low == true { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(amber) }
                Spacer(minLength: 2)
                Text(level.map { "约 \($0)%" } ?? "—").monospacedDigit().foregroundStyle(tint)
            }
            .font(.system(size: 10, weight: .medium))
            GeometryReader { space in
                Capsule().fill(.primary.opacity(0.10)).overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: space.size.width * CGFloat(level ?? 0) / 100)
                }
            }
            .frame(height: 3)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(supply.low == true ? "墨量偏低" : "")
    }

    private var jobPicker: some View {
        HStack(spacing: 7) {
            Spacer()
            Menu {
                ForEach(controller.jobs) { job in
                    Button("\(job.label) · \(job.name)") { controller.select(job.id) }
                }
            } label: { Text("切换任务") }
                .menuStyle(.borderlessButton)
                .fixedSize()
        }
        .font(.system(size: 11))
    }
}
