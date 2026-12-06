import SwiftUI

struct AlignmentGuideView: View {
    enum Mode: Int, CaseIterable {
        case alignment = 0
        case quality = 1

        var title: String {
            switch self {
            case .alignment: return "喷头对齐"
            case .quality: return "彩打与画质"
            }
        }
    }

    let calibrationNeeded: Bool
    let title: String
    let subtitle: String
    let onDismiss: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @SwiftUI.State private var mode: Mode = .alignment

    private var dark: Bool { colorScheme == .dark }
    private var cardBg: Color { dark ? Color(red: 0.082, green: 0.114, blue: 0.158) : Color(red: 0.925, green: 0.948, blue: 0.985) }
    private var stageBg: Color { dark ? Color(red: 0.043, green: 0.063, blue: 0.094) : Color(red: 0.075, green: 0.105, blue: 0.155) }
    private var secondary: Color { dark ? Color(red: 0.65, green: 0.72, blue: 0.80) : Color(red: 0.31, green: 0.37, blue: 0.44) }
    private var cyan: Color { Color(red: 0.18, green: 0.83, blue: 0.96) }
    private var magenta: Color { Color(red: 0.95, green: 0.38, blue: 0.68) }
    private var yellow: Color { Color(red: 0.98, green: 0.80, blue: 0.22) }
    private var mint: Color { Color(red: 0.25, green: 0.87, blue: 0.66) }
    private var amber: Color { Color(red: 1.0, green: 0.73, blue: 0.34) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                if calibrationNeeded {
                    HStack(spacing: 4) {
                        Circle().fill(amber).frame(width: 6, height: 6)
                        Text("需要操作").font(.system(size: 10, weight: .bold)).foregroundStyle(amber)
                    }
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(amber.opacity(0.15), in: Capsule())
                }
                Text(calibrationNeeded ? (title.isEmpty ? "新墨盒喷头对齐引导" : title) : "打印与校准动画引导")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    ForEach(Mode.allCases, id: \.self) { item in
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                mode = item
                            }
                        } label: {
                            Text(item.title)
                                .font(.system(size: 9.5, weight: mode == item ? .semibold : .medium))
                                .foregroundStyle(mode == item ? Color.white : secondary)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(
                                    mode == item ? cyan.opacity(dark ? 0.34 : 0.82) : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(.primary.opacity(0.06), in: Capsule())
                if !calibrationNeeded, let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(secondary)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help("收起引导")
                }
            }

            if mode == .alignment {
                alignmentTimeline
            } else {
                qualityTimeline
            }
        }
        .padding(11)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(calibrationNeeded ? amber.opacity(0.45) : cyan.opacity(0.24), lineWidth: 1)
        )
        .onChange(of: calibrationNeeded) { needed in
            if needed { mode = .alignment }
        }
    }

    private var alignmentTimeline: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1.0 : 1.0 / 30.0)) { context in
            let cycle = 6.9
            let t = reduceMotion ? 3.2 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
            let beat = min(2, Int(t / 2.3))
            let p = (t - Double(beat) * 2.3) / 2.3
            let eased = easeInOut(p)

            VStack(alignment: .leading, spacing: 8) {
                alignmentStage(beat: beat, p: p, eased: eased)
                    .frame(height: 112)
                    .frame(maxWidth: .infinity)
                    .background(stageBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack(spacing: 6) {
                    stepPill(index: 1, text: "取校准页", active: beat == 0, done: beat > 0, progress: beat == 0 ? p : (beat > 0 ? 1 : 0))
                    stepPill(index: 2, text: "正面朝下放玻璃", active: beat == 1, done: beat > 1, progress: beat == 1 ? p : (beat > 1 ? 1 : 0))
                    stepPill(index: 3, text: "按机身复印键", active: beat == 2, done: false, progress: beat == 2 ? p : 0)
                }

                Text(calibrationNeeded && !subtitle.isEmpty ? subtitle : "换新墨盒后放上校准页按复印键即可对齐 · 也可按机身 × 键跳过")
                    .font(.system(size: 10))
                    .foregroundStyle(secondary)
                    .lineLimit(1)
            }
        }
    }

    private func alignmentStage(beat: Int, p: Double, eased: Double) -> some View {
        let auraColor: Color = beat == 0 ? cyan : (beat == 1 ? Color(red: 0.36, green: 0.56, blue: 1.0) : mint)
        return ZStack {
            // Soft vibe-motion ambient glow shifting with narrative beat.
            RadialGradient(
                colors: [auraColor.opacity(0.28), auraColor.opacity(0.02), .clear],
                center: UnitPoint(x: beat == 0 ? 0.28 : (beat == 1 ? 0.50 : 0.74), y: 0.48),
                startRadius: 6,
                endRadius: 145
            )

            Canvas { ctx, size in
                let cx = size.width * 0.5
                let cy = size.height * 0.54

                // Stylized HP DeskJet 4900 body.
                let bodyRect = CGRect(x: cx - 78, y: cy - 10, width: 156, height: 42)
                ctx.fill(Path(roundedRect: bodyRect, cornerRadius: 10), with: .color(.white.opacity(0.11)))
                ctx.stroke(Path(roundedRect: bodyRect, cornerRadius: 10), with: .color(.white.opacity(0.24)), lineWidth: 1)

                // Flatbed glass surface on top of chassis.
                let glassRect = CGRect(x: cx - 64, y: cy - 13, width: 102, height: 5)
                ctx.fill(Path(roundedRect: glassRect, cornerRadius: 2), with: .color(cyan.opacity(beat == 1 ? 0.55 : 0.22)))

                // Hinged scanner lid (opens smoothly in beat 1 first half, closes before scan beam).
                let lidOpen: Double = {
                    guard beat == 1 else { return 0 }
                    if p < 0.30 { return easeInOut(p / 0.30) }
                    if p < 0.58 { return 1.0 }
                    if p < 0.76 { return 1.0 - easeInOut((p - 0.58) / 0.18) }
                    return 0
                }()
                var lidCtx = ctx
                lidCtx.translateBy(x: cx - 68, y: cy - 14)
                lidCtx.rotate(by: .degrees(-26 * lidOpen))
                let lidPath = Path(roundedRect: CGRect(x: 0, y: -6, width: 112, height: 6), cornerRadius: 3)
                lidCtx.fill(lidPath, with: .color(.white.opacity(0.22)))
                lidCtx.stroke(lidPath, with: .color(.white.opacity(0.38)), lineWidth: 0.8)

                // Front output paper slot.
                let slotRect = CGRect(x: cx - 54, y: cy + 12, width: 84, height: 5)
                ctx.fill(Path(roundedRect: slotRect, cornerRadius: 2.5), with: .color(.black.opacity(0.55)))

                // Right control deck + Copy button.
                let copyCenter = CGPoint(x: cx + 56, y: cy + 10)
                if beat == 2 {
                    for ring in 0..<2 {
                        let phase = (p * 1.6 + Double(ring) * 0.45).truncatingRemainder(dividingBy: 1.0)
                        let r = 7.0 + phase * 18.0
                        let ringRect = CGRect(x: copyCenter.x - r, y: copyCenter.y - r, width: r * 2, height: r * 2)
                        ctx.stroke(Path(ellipseIn: ringRect), with: .color(mint.opacity((1.0 - phase) * 0.75)), lineWidth: 1.5)
                    }
                }
                let btnRect = CGRect(x: copyCenter.x - 7, y: copyCenter.y - 7, width: 14, height: 14)
                ctx.fill(Path(ellipseIn: btnRect), with: .color(beat == 2 ? mint : .white.opacity(0.22)))
                ctx.stroke(Path(ellipseIn: btnRect), with: .color(.white.opacity(0.55)), lineWidth: 0.9)

                // Beat 0: Alignment sheet ejects from slot & lifts/flips face-down.
                if beat == 0 {
                    let eject = easeInOut(min(1, p / 0.55))
                    let lift = p > 0.55 ? easeInOut((p - 0.55) / 0.45) : 0
                    let sheetX = cx - 44 + eject * 4
                    let sheetY = cy + 14 + eject * 14 - lift * 36
                    let flipScale = 1.0 - lift * 0.35
                    drawAlignmentSheet(ctx: ctx, center: CGPoint(x: sheetX + 26, y: sheetY), scaleY: flipScale, faceDown: lift > 0.55)
                }

                // Beat 1: Sheet glides under lifted lid onto glass, then optical cyan laser sweeps across.
                if beat == 1 {
                    let place = p < 0.55 ? easeInOut(max(0, (p - 0.15) / 0.40)) : 1.0
                    let sheetAlpha = p < 0.72 ? 1.0 : max(0.0, 1.0 - (p - 0.72) / 0.12)
                    if sheetAlpha > 0.02 {
                        let sheetX = cx - 12 - (1.0 - place) * 40
                        let sheetY = cy - 28 + place * 12
                        var sCtx = ctx
                        sCtx.opacity = sheetAlpha
                        drawAlignmentSheet(ctx: sCtx, center: CGPoint(x: sheetX, y: sheetY), scaleY: 0.52, faceDown: true)
                    }
                    if p >= 0.72 {
                        let scan = easeInOut((p - 0.72) / 0.28)
                        let beamX = cx - 60 + scan * 94
                        let trail = CGRect(x: max(cx - 62, beamX - 24), y: cy - 15, width: 24, height: 8)
                        ctx.fill(Path(roundedRect: trail, cornerRadius: 3), with: .linearGradient(
                            Gradient(colors: [.clear, cyan.opacity(0.55)]),
                            startPoint: CGPoint(x: trail.minX, y: trail.midY),
                            endPoint: CGPoint(x: trail.maxX, y: trail.midY)
                        ))
                        let beam = CGRect(x: beamX - 1.5, y: cy - 17, width: 3, height: 12)
                        ctx.fill(Path(roundedRect: beam, cornerRadius: 1.5), with: .color(cyan))
                    }
                }
            }

            // Beat 2 floating completion micro-pill.
            if beat == 2 && p > 0.35 {
                let show = easeInOut(min(1, (p - 0.35) / 0.25))
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 10))
                    Text("自动光学对齐").font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(mint)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(mint.opacity(0.16), in: Capsule())
                .overlay(Capsule().strokeBorder(mint.opacity(0.45), lineWidth: 0.8))
                .offset(x: 42, y: -32 + (1 - show) * 8)
                .opacity(show)
            }

            // Corner kinetic tag.
            HStack(spacing: 4) {
                Text(beat == 0 ? "01 取出校准页" : beat == 1 ? "02 正面朝下放玻璃" : "03 按机身复印键")
                    .font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.88))
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.white.opacity(0.10), in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(8)
        }
    }

    private func drawAlignmentSheet(ctx: GraphicsContext, center: CGPoint, scaleY: Double, faceDown: Bool) {
        let w = 48.0
        let h = max(8.0, 28.0 * scaleY)
        let rect = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(faceDown ? Color.white.opacity(0.82) : Color.white))
        ctx.stroke(Path(roundedRect: rect, cornerRadius: 3), with: .color(.black.opacity(0.18)), lineWidth: 0.7)
        if !faceDown && h > 14 {
            let colors: [Color] = [cyan, magenta, yellow, Color(red: 0.12, green: 0.16, blue: 0.22)]
            for (idx, col) in colors.enumerated() {
                let bar = CGRect(x: rect.minX + 6 + Double(idx) * 9.5, y: rect.minY + 6, width: 6.5, height: h - 12)
                ctx.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(col))
            }
        }
    }

    private var qualityTimeline: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1.0 : 1.0 / 24.0)) { context in
            let cycle = 6.0
            let t = reduceMotion ? 2.5 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
            let tier = min(2, Int(t / 2.0))
            let p = (t - Double(tier) * 2.0) / 2.0
            let tiers: [(String, String, String, Color)] = [
                ("草稿 · 300 dpi", "极速省墨 -30%", "适合讲义草稿", cyan),
                ("正常 · 600 dpi", "默认彩打 · 4× 清晰度", "日常论文/PPT", mint),
                ("最佳 · 1200 dpi", "喷头物理极限", "细线彩图/照片", magenta),
            ]
            let current = tiers[tier]

            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RadialGradient(
                        colors: [current.3.opacity(0.24), .clear],
                        center: UnitPoint(x: 0.22 + Double(tier) * 0.28, y: 0.5),
                        startRadius: 8,
                        endRadius: 130
                    )
                    HStack(spacing: 8) {
                        ForEach(0..<3, id: \.self) { idx in
                            let item = tiers[idx]
                            let active = idx == tier
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 4) {
                                    Circle().fill(item.3).frame(width: 6, height: 6)
                                    Text(idx == 0 ? "草稿" : idx == 1 ? "正常" : "最佳")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                                Text(idx == 0 ? "300 dpi" : idx == 1 ? "600 dpi" : "1200 dpi")
                                    .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                                    .foregroundStyle(item.3)
                                Text(item.2)
                                    .font(.system(size: 9))
                                    .foregroundStyle(.white.opacity(0.68))
                                    .lineLimit(1)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.white.opacity(active ? 0.14 : 0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(active ? item.3.opacity(0.75) : .white.opacity(0.08), lineWidth: 1)
                            )
                            .scaleEffect(active ? 1.03 : 0.97)
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .frame(height: 112)
                .background(stageBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack(spacing: 6) {
                    stepPill(index: 1, text: "默认彩打 600dpi", active: tier == 1, done: false, progress: tier == 1 ? p : 0)
                    stepPill(index: 2, text: "黑白纯黑省彩墨", active: tier == 0, done: false, progress: tier == 0 ? p : 0)
                    stepPill(index: 3, text: "1200dpi 极限", active: tier == 2, done: false, progress: tier == 2 ? p : 0)
                }

                Text("在 ⌘P 打印弹窗「质量」选择草稿/正常/最佳 · 勾选黑白自动走纯黑墨盒")
                    .font(.system(size: 10))
                    .foregroundStyle(secondary)
                    .lineLimit(1)
            }
        }
    }

    private func stepPill(index: Int, text: String, active: Bool, done: Bool, progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Text("\(index)")
                    .font(.system(size: 8.5, weight: .bold)).monospacedDigit()
                    .foregroundStyle(active || done ? .white : secondary)
                    .frame(width: 13, height: 13)
                    .background(done ? mint : (active ? cyan : .primary.opacity(0.12)), in: Circle())
                Text(text)
                    .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? .primary : secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            GeometryReader { geo in
                Capsule().fill(.primary.opacity(0.10)).overlay(alignment: .leading) {
                    Capsule().fill(done ? mint : cyan)
                        .frame(width: geo.size.width * max(0, min(1, progress)))
                }
            }
            .frame(height: 2.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func easeInOut(_ x: Double) -> Double {
        let clamped = max(0, min(1, x))
        return clamped < 0.5 ? 2 * clamped * clamped : 1 - pow(-2 * clamped + 2, 2) / 2
    }
}
