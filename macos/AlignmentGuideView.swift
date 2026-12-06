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
    var previewTime: Double? = nil
    var initialMode: Mode = .alignment

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @SwiftUI.State private var mode: Mode = .alignment
    @SwiftUI.State private var timelineOrigin: Double = Date.timeIntervalSinceReferenceDate
    @SwiftUI.State private var phaseOffset: Double = 0

    // MARK: - Authentic HP DeskJet Ultra 4926 + Editorial Studio Palette

    private var dark: Bool { colorScheme == .dark }
    private var cardBg: Color { dark ? Color(red: 0.086, green: 0.106, blue: 0.142) : Color(red: 0.955, green: 0.962, blue: 0.976) }
    private var stageTop: Color { dark ? Color(red: 0.082, green: 0.098, blue: 0.129) : Color(red: 0.962, green: 0.956, blue: 0.944) }
    private var stageBottom: Color { dark ? Color(red: 0.052, green: 0.064, blue: 0.088) : Color(red: 0.910, green: 0.900, blue: 0.880) }
    private var deskSurface: Color { dark ? Color(red: 0.112, green: 0.132, blue: 0.168) : Color(red: 0.868, green: 0.856, blue: 0.834) }
    private var gridStroke: Color { dark ? Color.white.opacity(0.036) : Color(red: 0.25, green: 0.22, blue: 0.18).opacity(0.048) }
    private var secondary: Color { dark ? Color(red: 0.65, green: 0.71, blue: 0.79) : Color(red: 0.34, green: 0.38, blue: 0.44) }
    private var hpBlue: Color { Color(red: 0.00, green: 0.588, blue: 0.839) }
    private var hpBlueDeep: Color { Color(red: 0.00, green: 0.425, blue: 0.690) }
    private var inkBlack: Color { Color(red: 0.118, green: 0.137, blue: 0.173) }
    private var emerald: Color { dark ? Color(red: 0.21, green: 0.84, blue: 0.61) : Color(red: 0.06, green: 0.58, blue: 0.39) }
    private var amber: Color { dark ? Color(red: 0.98, green: 0.72, blue: 0.32) : Color(red: 0.72, green: 0.43, blue: 0.04) }
    private var coralMark: Color { Color(red: 0.89, green: 0.32, blue: 0.28) }
    private var magenta: Color { Color(red: 0.86, green: 0.24, blue: 0.54) }
    private var copyYellow: Color { Color(red: 0.95, green: 0.77, blue: 0.16) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            headerRow

            if (previewTime != nil ? initialMode : mode) == .alignment {
                alignmentTimeline
            } else {
                qualityTimeline
            }
        }
        .padding(11)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(calibrationNeeded ? amber.opacity(0.45) : (dark ? Color.white.opacity(0.11) : Color.black.opacity(0.09)), lineWidth: 1)
        )
        .onAppear {
            if initialMode != .alignment { mode = initialMode }
        }
        .onChange(of: calibrationNeeded) { needed in
            if needed {
                mode = .alignment
                jumpToBeat(0)
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            if calibrationNeeded {
                HStack(spacing: 4) {
                    Circle().fill(amber).frame(width: 6, height: 6)
                    Text("需对齐").font(.system(size: 9.5, weight: .bold)).foregroundStyle(amber)
                }
                .padding(.horizontal, 6.5).padding(.vertical, 2.5)
                .background(amber.opacity(0.16), in: Capsule())
            }
            Text(calibrationNeeded ? (title.isEmpty ? "HP 4926 喷头光学对齐" : title) : "HP 4926 校准与画质指南")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                ForEach(Mode.allCases, id: \.self) { item in
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            mode = item
                            jumpToBeat(0)
                        }
                    } label: {
                        Text(item.title)
                            .font(.system(size: 9.5, weight: mode == item ? .semibold : .medium))
                            .foregroundStyle(mode == item ? Color.white : secondary)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(
                                mode == item ? hpBlue.opacity(dark ? 0.82 : 0.94) : Color.clear,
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
    }

    // MARK: - Beat 0/1/2 Deterministic State Evaluation (Disney 12 Principles)

    private struct AlignmentPose {
        let cycleTime: Double     // 0..<9.0
        let beat: Int             // 0, 1, 2
        let beatProgress: Double  // 0...1
        let lidAngle: Double      // 0 (closed) ... 1 (fully open)
        let chassisDrop: Double   // contact cushion on lid close (pt)
        let sheetVisible: Bool
        let sheetX: Double        // relative to printer center
        let sheetY: Double        // relative to printer center
        let sheetRotation: Double // degrees in screen plane
        let sheetScaleX: Double   // foreshortening & 3D flip
        let sheetScaleY: Double
        let sheetFaceDown: Bool
        let sheetLift: Double     // 0 (resting) ... 1 (high arc)
        let sheetAlpha: Double
        let sheetClipSlot: Bool
        let cornerLock: Double    // 0...1 front-right corner guide highlight
        let copyPress: Double     // 0...1 tactile left-column Copy button depression
        let copyRipple: Double    // 0...1 radial confirmation ripple on left Copy button
        let scanProgress: Double  // -1 (off) or 0...1 optical CIS light bar sweep
        let alignedGlow: Double   // 0...1 final emerald alignment lock badge
        let badgeLift: Double     // 0...1 damped badge entrance
    }

    private func evaluateAlignment(at rawTime: Double) -> AlignmentPose {
        let cycle = 9.0
        let t = ((rawTime.truncatingRemainder(dividingBy: cycle)) + cycle).truncatingRemainder(dividingBy: cycle)
        let beat = min(2, Int(t / 3.0))
        let p = (t - Double(beat) * 3.0) / 3.0

        // Hinged scanner lid kinematics (overshoot open -> gravity-accelerated close)
        let lidAngle: Double = {
            if t < 2.86 { return 0 }
            if t < 3.62 {
                return easeOutBack((t - 2.86) / 0.76, overshoot: 0.72)
            }
            if t < 5.08 { return 1.0 + sin((t - 3.62) * 3.0) * 0.006 }
            if t < 5.66 {
                return max(0, 1.0 - easeInCubic((t - 5.08) / 0.58))
            }
            return 0
        }()

        // Chassis landing cushion on lid close (t = 5.66s)
        let chassisDrop: Double = {
            let dt = t - 5.66
            guard dt >= 0 && dt < 0.34 else { return 0 }
            return sin(dt * 32.0) * exp(-dt * 14.0) * 1.8
        }()

        // Alignment sheet kinematics across Beat 0 -> Beat 1
        var sheetVisible = false
        var sheetX = 8.0
        var sheetY = 26.0
        var sheetRot = 0.0
        var sheetSX = 1.0
        var sheetSY = 0.72
        var sheetFaceDown = false
        var sheetLift = 0.0
        var sheetAlpha = 1.0
        var sheetClipSlot = false

        if t < 1.55 {
            // Beat 0A: Eject out of center-front white output tray + readable hero hold
            sheetVisible = true
            sheetClipSlot = t < 1.02
            let eject = easeOutQuint(clamp((t - 0.16) / 0.86, 0, 1))
            let settle = t > 0.92 ? exp(-(t - 0.92) * 11.0) * sin((t - 0.92) * 24.0) * 1.3 : 0
            sheetX = 10.0
            sheetY = 12.0 + eject * 21.0 + settle
            sheetSX = 0.94 + eject * 0.08
            sheetSY = 0.42 + eject * 0.40
            sheetLift = 0.06
            sheetFaceDown = false
        } else if t < 2.95 {
            // Beat 0B: Anticipation dip -> curved arc lift -> true 3D foreshortened flip face-down
            sheetVisible = true
            let u = (t - 1.55) / 1.40
            let dip = u < 0.14 ? sin((u / 0.14) * .pi) * 3.6 : 0.0
            let arc = easeInOutCubic(clamp((u - 0.10) / 0.90, 0, 1))
            let flipU = easeInOutQuart(clamp((u - 0.26) / 0.56, 0, 1))
            let theta = flipU * .pi
            sheetFaceDown = theta > (.pi * 0.5)

            let apexLift = sin(arc * .pi) * 14.0
            sheetX = 10.0 + arc * 28.0
            sheetY = 33.0 + dip - arc * 48.0 - apexLift
            sheetRot = -sin(arc * .pi) * 6.0
            sheetSX = max(0.08, abs(cos(theta)) * 1.02)
            sheetSY = 0.82 - arc * 0.22 + sin(theta) * 0.08
            sheetLift = 0.06 + arc * 0.72 + sin(arc * .pi) * 0.22
        } else if t < 5.55 {
            // Beat 1: Glide under open white lid -> dock flush against FRONT-RIGHT glass corner (+42)
            sheetVisible = true
            let travelU = easeInOutCubic(clamp((t - 3.35) / 1.15, 0, 1))
            let arcH = sin(travelU * .pi) * 9.0
            // Glass right corner sits at cx + 76; half-sheet docked width ~ 33 -> center docks at +42.5
            sheetX = 38.0 + travelU * 4.5
            sheetY = -15.0 + travelU * 9.0 - arcH
            sheetRot = (1.0 - travelU) * -2.8
            sheetSX = 1.02 - travelU * 0.12
            sheetSY = 0.60 - travelU * 0.25
            sheetFaceDown = true
            sheetLift = max(0.0, (1.0 - travelU) * 0.78)
            if t > 5.28 {
                sheetAlpha = max(0.0, 1.0 - (t - 5.28) / 0.24)
            }
        }

        // Front-right corner guide highlight (cause & effect: locks right when sheet docks!)
        let cornerLock: Double = {
            if t < 3.40 || t > 5.38 { return 0 }
            if t < 4.46 {
                return 0.28 + 0.14 * sin((t - 3.40) * 6.0)
            }
            if t < 5.15 {
                let u = clamp((t - 4.46) / 0.18, 0, 1)
                return 0.42 + 0.58 * easeOutBack(u, overshoot: 0.6)
            }
            return max(0, 1.0 - (t - 5.15) / 0.23)
        }()

        // Beat 2A: Tactile press on LEFT-COLUMN front Copy button
        let copyPress: Double = {
            if t < 6.32 || t > 6.90 { return 0 }
            if t < 6.52 { return easeInQuad((t - 6.32) / 0.20) }
            return max(0, 1.0 - easeOutBack((t - 6.52) / 0.38, overshoot: 0.45))
        }()

        let copyRipple: Double = {
            guard t >= 6.48 && t < 7.42 else { return 0 }
            return easeOutCubic((t - 6.48) / 0.94)
        }()

        // Beat 2B: Real Optical CIS Scan Bar sweep across right flatbed
        let scanProgress: Double = {
            guard t >= 6.84 && t <= 8.06 else { return -1 }
            return easeInOutSine((t - 6.84) / 1.22)
        }()

        // Beat 2C: Emerald Optical Alignment Lock badge
        let alignedGlow: Double = {
            guard t >= 7.98 && t < 8.95 else { return 0 }
            if t < 8.26 { return easeOutCubic((t - 7.98) / 0.28) }
            if t < 8.72 { return 1.0 }
            return max(0, 1.0 - (t - 8.72) / 0.23)
        }()

        let badgeLift: Double = {
            guard t >= 8.02 && t < 8.95 else { return 0 }
            return easeOutBack(clamp((t - 8.02) / 0.32, 0, 1), overshoot: 0.8)
        }()

        return AlignmentPose(
            cycleTime: t, beat: beat, beatProgress: p,
            lidAngle: lidAngle, chassisDrop: chassisDrop,
            sheetVisible: sheetVisible, sheetX: sheetX, sheetY: sheetY,
            sheetRotation: sheetRot, sheetScaleX: sheetSX, sheetScaleY: sheetSY,
            sheetFaceDown: sheetFaceDown, sheetLift: sheetLift, sheetAlpha: sheetAlpha,
            sheetClipSlot: sheetClipSlot, cornerLock: cornerLock,
            copyPress: copyPress, copyRipple: copyRipple,
            scanProgress: scanProgress, alignedGlow: alignedGlow, badgeLift: badgeLift
        )
    }

    // MARK: - Alignment Timeline & Canvas Stage

    private var alignmentTimeline: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.5 : 1.0 / 60.0)) { context in
            let elapsed = previewTime ?? (reduceMotion ? 4.65 : (context.date.timeIntervalSinceReferenceDate - timelineOrigin + phaseOffset))
            let pose = evaluateAlignment(at: elapsed)

            VStack(alignment: .leading, spacing: 8) {
                alignmentStage(pose: pose)
                    .frame(height: 148)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08), lineWidth: 0.8)
                    )

                HStack(spacing: 6) {
                    stepPill(index: 1, text: "取下校准页", active: pose.beat == 0, done: pose.beat > 0, progress: pose.beat == 0 ? pose.beatProgress : (pose.beat > 0 ? 1 : 0)) {
                        jumpToBeat(0)
                    }
                    stepPill(index: 2, text: "正面朝下靠右前角", active: pose.beat == 1, done: pose.beat > 1, progress: pose.beat == 1 ? pose.beatProgress : (pose.beat > 1 ? 1 : 0)) {
                        jumpToBeat(1)
                    }
                    stepPill(index: 3, text: "按左侧复印键", active: pose.beat == 2, done: false, progress: pose.beat == 2 ? pose.beatProgress : 0) {
                        jumpToBeat(2)
                    }
                }

                Text(calibrationNeeded && !subtitle.isEmpty ? subtitle : "点击步骤可定位 · 蓝黑校准块朝下贴紧右前角 ◢ 按左侧竖排复印键对齐")
                    .font(.system(size: 9.8))
                    .foregroundStyle(secondary)
                    .lineLimit(1)
            }
        }
    }

    private func alignmentStage(pose: AlignmentPose) -> some View {
        ZStack {
            // 1. Studio Editorial Backdrop
            LinearGradient(colors: [stageTop, stageBottom], startPoint: .top, endPoint: .bottom)

            // 2. Soft Overhead Studio Keylight shifting with narrative focus (Beat 2 highlights LEFT control strip!)
            let lightX = pose.beat == 0 ? 0.52 : (pose.beat == 1 ? 0.60 : 0.30)
            RadialGradient(
                colors: [
                    (dark ? Color.white.opacity(0.07) : Color.white.opacity(0.65)),
                    (pose.beat == 2 && pose.alignedGlow > 0.1 ? emerald.opacity(0.12 * pose.alignedGlow) : hpBlue.opacity(dark ? 0.09 : 0.05)),
                    .clear
                ],
                center: UnitPoint(x: lightX, y: 0.26),
                startRadius: 8,
                endRadius: 175
            )

            Canvas { ctx, size in
                drawStudioBackdrop(ctx: ctx, size: size)

                let cx = size.width * 0.50
                let cy = size.height * 0.58 + pose.chassisDrop

                // Authentic HP DeskJet Ultra 4926 body: rear paper stack + soft white rounded tub + grey top deck + LEFT vertical button strip
                drawPrinter4926Chassis(ctx: ctx, cx: cx, cy: cy, pose: pose)

                // Sheet resting on right flatbed glass during Beat 1 (drawn BEFORE closing lid)
                if pose.sheetVisible && pose.beat >= 1 {
                    drawAlignmentSheet(
                        ctx: ctx,
                        center: CGPoint(x: cx + pose.sheetX, y: cy + pose.sheetY),
                        pose: pose
                    )
                }

                // Matte ceramic-white rounded scanner lid on the RIGHT 76% (with centered subtle hp logo!)
                drawScannerLid(ctx: ctx, cx: cx, cy: cy, lidOpen: pose.lidAngle)

                // Optical CIS scan beam shining along closed lid seam in Beat 2
                if pose.scanProgress >= 0 {
                    drawOpticalScanBeam(ctx: ctx, cx: cx, cy: cy, progress: pose.scanProgress)
                }

                // Sheet emerging from center-front white output tray & flipping in Beat 0
                if pose.sheetVisible && pose.beat == 0 {
                    if pose.sheetClipSlot {
                        var clipped = ctx
                        clipped.clip(to: Path(CGRect(x: 0, y: cy + 16, width: size.width, height: size.height)))
                        drawAlignmentSheet(
                            ctx: clipped,
                            center: CGPoint(x: cx + pose.sheetX, y: cy + pose.sheetY),
                            pose: pose
                        )
                    } else {
                        drawAlignmentSheet(
                            ctx: ctx,
                            center: CGPoint(x: cx + pose.sheetX, y: cy + pose.sheetY),
                            pose: pose
                        )
                    }
                }

                // Tactile touch cue descending onto the LEFT-SIDE vertical Copy button in Beat 2
                if pose.beat == 2 && pose.cycleTime >= 6.08 && pose.cycleTime <= 7.05 {
                    drawCopyTouchCue(ctx: ctx, cx: cx, cy: cy, pose: pose)
                }
            }

            // 3. Restrained Editorial Beat Caption (Top-Left)
            HStack(spacing: 5) {
                Text(pose.beat == 0 ? "01" : pose.beat == 1 ? "02" : "03")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(pose.beat == 2 && pose.alignedGlow > 0.3 ? emerald : hpBlue)
                Text(pose.beat == 0 ? "取出蓝黑校准页 · 翻转朝下" : pose.beat == 1 ? "紧贴扫描玻璃右前角 ◢" : "合盖按左侧复印键 · 光学扫描")
                    .font(.system(size: 9.8, weight: .semibold))
                    .foregroundStyle(dark ? Color.white.opacity(0.90) : inkBlack.opacity(0.88))
            }
            .padding(.horizontal, 8.5).padding(.vertical, 4)
            .background(
                (dark ? Color.black.opacity(0.42) : Color.white.opacity(0.84)),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08), lineWidth: 0.7))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(8)

            // 4. Contextual Callout
            if pose.beat == 0 && pose.cycleTime > 0.85 && pose.cycleTime < 1.80 {
                let show = min(1.0, (pose.cycleTime - 0.85) / 0.22) * min(1.0, (1.80 - pose.cycleTime) / 0.22)
                editorialMicroBadge(text: "蓝黑校准块", tint: hpBlue, icon: "doc.plaintext")
                    .opacity(show)
                    .offset(x: 92, y: 34 + (1 - show) * 6)
            } else if pose.beat == 1 && pose.cornerLock > 0.55 {
                let show = clamp((pose.cornerLock - 0.55) / 0.45, 0, 1)
                editorialMicroBadge(text: "对齐右前角 ◢", tint: hpBlue, icon: "arrow.down.right.square")
                    .opacity(show)
                    .offset(x: 102, y: -50 + (1 - show) * 6)
            } else if pose.beat == 2 && pose.copyPress > 0.15 && pose.alignedGlow < 0.05 {
                let show = clamp(pose.copyPress / 0.6, 0, 1)
                editorialMicroBadge(text: "按左侧复印键", tint: hpBlue, icon: "hand.tap")
                    .opacity(show)
                    .offset(x: -94, y: 34 + (1 - show) * 6)
            } else if pose.beat == 2 && pose.alignedGlow > 0.02 {
                editorialMicroBadge(text: "喷头已光学对齐", tint: emerald, icon: "checkmark.circle.fill")
                    .opacity(pose.alignedGlow)
                    .offset(x: 86, y: -42 + (1 - pose.badgeLift) * 10)
            }
        }
    }

    private func editorialMicroBadge(text: String, tint: Color, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
            Text(text).font(.system(size: 9.5, weight: .semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8).padding(.vertical, 3.5)
        .background(dark ? Color(red: 0.07, green: 0.09, blue: 0.13).opacity(0.92) : Color.white.opacity(0.95), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.45), lineWidth: 0.8))
        .shadow(color: Color.black.opacity(dark ? 0.35 : 0.10), radius: 5, y: 2)
    }

    // MARK: - Authentic HP DeskJet Ultra 4926 Drawing Primitives

    private func drawStudioBackdrop(ctx: GraphicsContext, size: CGSize) {
        var grid = Path()
        let step: CGFloat = 18
        var x: CGFloat = step
        while x < size.width {
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x, y: size.height))
            x += step
        }
        var y: CGFloat = step
        while y < size.height {
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
            y += step
        }
        ctx.stroke(grid, with: .color(gridStroke), lineWidth: 0.5)

        let horizonY = size.height * 0.72
        let deskRect = CGRect(x: 0, y: horizonY, width: size.width, height: size.height - horizonY)
        ctx.fill(Path(deskRect), with: .color(deskSurface.opacity(dark ? 0.52 : 0.72)))
        var seam = Path()
        seam.move(to: CGPoint(x: 0, y: horizonY))
        seam.addLine(to: CGPoint(x: size.width, y: horizonY))
        ctx.stroke(seam, with: .color(dark ? Color.white.opacity(0.06) : Color.black.opacity(0.08)), lineWidth: 0.7)
    }

    private func drawPrinter4926Chassis(ctx: GraphicsContext, cx: Double, cy: Double, pose: AlignmentPose) {
        // 1. Soft grounded contact shadow beneath the rounded white tub shell
        let shadowRect = CGRect(x: cx - 84, y: cy + 29, width: 168, height: 13)
        ctx.fill(Path(ellipseIn: shadowRect), with: .color(Color.black.opacity(dark ? 0.46 : 0.15)))

        // 2. Signature Angled Rear Paper Input Tray + Standing White A4 Stack (behind rear rim)
        var rearSupport = Path()
        rearSupport.move(to: CGPoint(x: cx - 32, y: cy - 17))
        rearSupport.addLine(to: CGPoint(x: cx + 52, y: cy - 17))
        rearSupport.addLine(to: CGPoint(x: cx + 48, y: cy - 35))
        rearSupport.addLine(to: CGPoint(x: cx - 28, y: cy - 35))
        rearSupport.closeSubpath()
        ctx.fill(rearSupport, with: .linearGradient(
            Gradient(colors: [Color(red: 0.72, green: 0.74, blue: 0.77), Color(red: 0.62, green: 0.64, blue: 0.68)]),
            startPoint: CGPoint(x: cx, y: cy - 35),
            endPoint: CGPoint(x: cx, y: cy - 17)
        ))

        // White A4 paper stack standing in rear input tray
        var paperStack = Path()
        paperStack.move(to: CGPoint(x: cx - 24, y: cy - 17))
        paperStack.addLine(to: CGPoint(x: cx + 44, y: cy - 17))
        paperStack.addLine(to: CGPoint(x: cx + 41, y: cy - 41))
        paperStack.addLine(to: CGPoint(x: cx - 21, y: cy - 41))
        paperStack.closeSubpath()
        ctx.fill(paperStack, with: .linearGradient(
            Gradient(colors: [Color(red: 0.99, green: 0.99, blue: 0.985), Color(red: 0.91, green: 0.92, blue: 0.93)]),
            startPoint: CGPoint(x: cx, y: cy - 41),
            endPoint: CGPoint(x: cx, y: cy - 17)
        ))
        ctx.stroke(paperStack, with: .color(Color.black.opacity(dark ? 0.28 : 0.12)), lineWidth: 0.7)

        // 3. Signature Soft-White Tapered Rounded Bathtub Lower Shell (exact 4926 boat silhouette!)
        var tub = Path()
        tub.move(to: CGPoint(x: cx - 93, y: cy + 5))
        tub.addLine(to: CGPoint(x: cx + 93, y: cy + 5))
        tub.addQuadCurve(to: CGPoint(x: cx + 80, y: cy + 33), control: CGPoint(x: cx + 91, y: cy + 28))
        tub.addQuadCurve(to: CGPoint(x: cx + 66, y: cy + 36), control: CGPoint(x: cx + 75, y: cy + 36))
        tub.addLine(to: CGPoint(x: cx - 66, y: cy + 36))
        tub.addQuadCurve(to: CGPoint(x: cx - 80, y: cy + 33), control: CGPoint(x: cx - 75, y: cy + 36))
        tub.addQuadCurve(to: CGPoint(x: cx - 93, y: cy + 5), control: CGPoint(x: cx - 91, y: cy + 28))
        tub.closeSubpath()
        ctx.fill(tub, with: .linearGradient(
            Gradient(colors: [
                Color(red: 0.945, green: 0.950, blue: 0.958),
                Color(red: 0.875, green: 0.882, blue: 0.894),
                Color(red: 0.805, green: 0.814, blue: 0.828),
            ],),
            startPoint: CGPoint(x: cx, y: cy + 5),
            endPoint: CGPoint(x: cx, y: cy + 36)
        ))
        ctx.stroke(tub, with: .color(Color.black.opacity(dark ? 0.34 : 0.16)), lineWidth: 0.85)

        // Subtle front model label strip on front-left white shoulder ("HP DeskJet 4926")
        let labelPill = CGRect(x: cx - 83, y: cy + 10.5, width: 22, height: 3.5)
        ctx.fill(Path(roundedRect: labelPill, cornerRadius: 1.4), with: .color(Color(red: 0.72, green: 0.74, blue: 0.77)))

        // 4. Front Recessed Output Paper Cavity + Fold-Down White Output Tray + Extendable Catcher Tongue
        let cavity = CGRect(x: cx - 44, y: cy + 14, width: 98, height: 17)
        ctx.fill(Path(roundedRect: cavity, cornerRadius: 3.5), with: .linearGradient(
            Gradient(colors: [Color(red: 0.42, green: 0.44, blue: 0.48), Color(red: 0.24, green: 0.26, blue: 0.30)]),
            startPoint: CGPoint(x: cx, y: cavity.minY),
            endPoint: CGPoint(x: cx, y: cavity.maxY)
        ))
        // Inner dark paper exit slot slit
        let slotSlit = CGRect(x: cx - 39, y: cy + 16, width: 88, height: 4.5)
        ctx.fill(Path(roundedRect: slotSlit, cornerRadius: 2), with: .color(Color(red: 0.13, green: 0.14, blue: 0.17)))

        // White fold-down output tray + central paper catcher extender arm (exact 4926 photo #2!)
        var tray = Path()
        tray.move(to: CGPoint(x: cx - 43, y: cy + 28))
        tray.addLine(to: CGPoint(x: cx + 53, y: cy + 28))
        tray.addLine(to: CGPoint(x: cx + 57, y: cy + 36))
        tray.addLine(to: CGPoint(x: cx - 47, y: cy + 36))
        tray.closeSubpath()
        ctx.fill(tray, with: .linearGradient(
            Gradient(colors: [Color(red: 0.97, green: 0.975, blue: 0.98), Color(red: 0.89, green: 0.90, blue: 0.915)]),
            startPoint: CGPoint(x: cx, y: cy + 28),
            endPoint: CGPoint(x: cx, y: cy + 36)
        ))
        ctx.stroke(tray, with: .color(Color.black.opacity(0.14)), lineWidth: 0.65)

        // Central narrow white paper catcher extender tongue
        var extender = Path()
        extender.move(to: CGPoint(x: cx + 2, y: cy + 34.5))
        extender.addLine(to: CGPoint(x: cx + 18, y: cy + 34.5))
        extender.addLine(to: CGPoint(x: cx + 21, y: cy + 42.5))
        extender.addLine(to: CGPoint(x: cx + 4, y: cy + 42.5))
        extender.closeSubpath()
        ctx.fill(extender, with: .color(Color(red: 0.95, green: 0.96, blue: 0.97)))
        ctx.stroke(extender, with: .color(Color.black.opacity(0.15)), lineWidth: 0.6)

        // 5. Cool Dove-Grey Top Deck (exact HP DeskJet 4926 signature grey top bezel!)
        var topDeck = Path()
        topDeck.move(to: CGPoint(x: cx - 80, y: cy - 18))
        topDeck.addLine(to: CGPoint(x: cx + 80, y: cy - 18))
        topDeck.addQuadCurve(to: CGPoint(x: cx + 88, y: cy - 11), control: CGPoint(x: cx + 86, y: cy - 17))
        topDeck.addLine(to: CGPoint(x: cx + 93, y: cy + 6))
        topDeck.addQuadCurve(to: CGPoint(x: cx + 86, y: cy + 9), control: CGPoint(x: cx + 92, y: cy + 9))
        topDeck.addLine(to: CGPoint(x: cx - 86, y: cy + 9))
        topDeck.addQuadCurve(to: CGPoint(x: cx - 93, y: cy + 6), control: CGPoint(x: cx - 92, y: cy + 9))
        topDeck.addLine(to: CGPoint(x: cx - 88, y: cy - 11))
        topDeck.addQuadCurve(to: CGPoint(x: cx - 80, y: cy - 18), control: CGPoint(x: cx - 86, y: cy - 17))
        topDeck.closeSubpath()
        ctx.fill(topDeck, with: .linearGradient(
            Gradient(colors: [Color(red: 0.64, green: 0.66, blue: 0.69), Color(red: 0.56, green: 0.58, blue: 0.62)]),
            startPoint: CGPoint(x: cx, y: cy - 18),
            endPoint: CGPoint(x: cx, y: cy + 9)
        ))
        // Crisp white outer rim lip wrapping around the grey top deck (visible in Photo #1 & #2!)
        ctx.stroke(topDeck, with: .color(Color(red: 0.95, green: 0.96, blue: 0.97)), lineWidth: 1.5)

        // 6. LEFT-SIDE VERTICAL CONTROL PANEL COLUMN (faithful to Photo #2 & #3!)
        drawLeftControlColumn(ctx: ctx, cx: cx, cy: cy, pose: pose)

        // 7. RIGHT-SIDE RECESSED SMOKED FLATBED SCANNER GLASS (revealed when white lid lifts)
        var glassPath = Path()
        glassPath.move(to: CGPoint(x: cx - 50, y: cy - 15))
        glassPath.addLine(to: CGPoint(x: cx + 74, y: cy - 15))
        glassPath.addLine(to: CGPoint(x: cx + 78, y: cy + 4))
        glassPath.addLine(to: CGPoint(x: cx - 52, y: cy + 4))
        glassPath.closeSubpath()
        ctx.fill(glassPath, with: .linearGradient(
            Gradient(colors: [Color(red: 0.10, green: 0.14, blue: 0.20), Color(red: 0.16, green: 0.22, blue: 0.29)]),
            startPoint: CGPoint(x: cx - 52, y: cy - 15),
            endPoint: CGPoint(x: cx + 78, y: cy + 4)
        ))
        ctx.stroke(glassPath, with: .color(Color.white.opacity(0.22)), lineWidth: 0.7)

        // Diagonal optical glass reflection sheen
        var sheen = Path()
        sheen.move(to: CGPoint(x: cx - 18, y: cy - 15))
        sheen.addLine(to: CGPoint(x: cx + 8, y: cy - 15))
        sheen.addLine(to: CGPoint(x: cx - 6, y: cy + 4))
        sheen.addLine(to: CGPoint(x: cx - 30, y: cy + 4))
        sheen.closeSubpath()
        ctx.fill(sheen, with: .color(Color.white.opacity(0.08)))

        // 8. FRONT-RIGHT CORNER ALIGNMENT GUIDE MARK (◢ + L-bracket at front-right of glass!)
        let cornerX = cx + 76.5
        let cornerY = cy + 3.2
        var lGuide = Path()
        lGuide.move(to: CGPoint(x: cornerX - 13, y: cornerY))
        lGuide.addLine(to: CGPoint(x: cornerX, y: cornerY))
        lGuide.addLine(to: CGPoint(x: cornerX - 2.2, y: cornerY - 10))
        let guideColor = pose.cornerLock > 0.05 ? hpBlue.opacity(0.45 + 0.55 * pose.cornerLock) : Color.white.opacity(0.32)
        ctx.stroke(lGuide, with: .color(guideColor), style: StrokeStyle(lineWidth: pose.cornerLock > 0.5 ? 2.2 : 1.3, lineCap: .round, lineJoin: .round))

        var tri = Path()
        tri.move(to: CGPoint(x: cornerX + 2.5, y: cornerY + 2.5))
        tri.addLine(to: CGPoint(x: cornerX - 3.5, y: cornerY + 2.5))
        tri.addLine(to: CGPoint(x: cornerX + 2.0, y: cornerY - 3.0))
        tri.closeSubpath()
        ctx.fill(tri, with: .color(pose.cornerLock > 0.4 ? coralMark : hpBlue.opacity(0.75)))

        if pose.cornerLock > 0.45 {
            let glowR = 5.0 + pose.cornerLock * 7.0
            let glowRect = CGRect(x: cornerX - glowR, y: cornerY - glowR, width: glowR * 2, height: glowR * 2)
            ctx.fill(Path(ellipseIn: glowRect), with: .color(hpBlue.opacity(0.24 * pose.cornerLock)))
        }
    }

    /// Authentic HP DeskJet Ultra 4926 LEFT-SIDE vertical control column (from Photo #2 & #3):
    /// Top-to-bottom along the slanted left grey deck:
    /// Power LED (white) -> Mini Sage LCD -> Red X / Resume / Wi-Fi (blue LED) -> CMY Color Copy -> Black Copy
    private func drawLeftControlColumn(ctx: GraphicsContext, cx: Double, cy: Double, pose: AlignmentPose) {
        // Slanted recessed vertical pill bezel along left edge of cool-grey deck
        var panel = Path()
        panel.move(to: CGPoint(x: cx - 79, y: cy - 15.5))
        panel.addLine(to: CGPoint(x: cx - 64, y: cy - 15.5))
        panel.addLine(to: CGPoint(x: cx - 69.5, y: cy + 6.0))
        panel.addLine(to: CGPoint(x: cx - 85.5, y: cy + 6.0))
        panel.closeSubpath()
        ctx.fill(panel, with: .color(Color(red: 0.68, green: 0.70, blue: 0.73)))
        ctx.stroke(panel, with: .color(Color.black.opacity(0.26)), lineWidth: 0.65)

        // Helper mapping normalized t (0 = rear/top .. 1 = front/bottom) along left slanted axis
        func colPt(_ u: Double) -> CGPoint {
            CGPoint(x: (cx - 71.5) - u * 6.0, y: (cy - 14.0) + u * 18.2)
        }

        // 1. Power button (top/rear) — soft glowing white ring
        let pwr = colPt(0.04)
        ctx.fill(Path(ellipseIn: CGRect(x: pwr.x - 2.3, y: pwr.y - 1.5, width: 4.6, height: 3.0)), with: .color(.white.opacity(0.95)))

        // 2. Mini rectangular monochrome LCD display
        let lcdCenter = colPt(0.23)
        var lcd = Path()
        lcd.move(to: CGPoint(x: lcdCenter.x - 4.2, y: lcdCenter.y - 2.4))
        lcd.addLine(to: CGPoint(x: lcdCenter.x + 4.4, y: lcdCenter.y - 2.4))
        lcd.addLine(to: CGPoint(x: lcdCenter.x + 3.4, y: lcdCenter.y + 2.6))
        lcd.addLine(to: CGPoint(x: lcdCenter.x - 5.2, y: lcdCenter.y + 2.6))
        lcd.closeSubpath()
        ctx.fill(lcd, with: .color(pose.alignedGlow > 0.3 ? Color(red: 0.16, green: 0.38, blue: 0.30) : Color(red: 0.33, green: 0.36, blue: 0.35)))
        ctx.stroke(lcd, with: .color(Color.black.opacity(0.35)), lineWidth: 0.5)

        // 3. Cancel (red ×) + Resume + Wi-Fi (blue LED) compact middle buttons
        let xPt = colPt(0.45)
        ctx.fill(Path(ellipseIn: CGRect(x: xPt.x - 2.3, y: xPt.y - 1.5, width: 4.6, height: 3.0)), with: .color(Color(red: 0.61, green: 0.63, blue: 0.66)))
        ctx.stroke(Path(ellipseIn: CGRect(x: xPt.x - 1.0, y: xPt.y - 0.7, width: 2.0, height: 1.4)), with: .color(coralMark), lineWidth: 0.9)

        let wifiPt = colPt(0.60)
        ctx.fill(Path(ellipseIn: CGRect(x: wifiPt.x - 2.3, y: wifiPt.y - 1.5, width: 4.6, height: 3.0)), with: .color(Color(red: 0.61, green: 0.63, blue: 0.66)))
        // Crisp glowing blue Wi-Fi status dot right beside Wi-Fi button (exact Photo #3 detail!)
        ctx.fill(Path(ellipseIn: CGRect(x: wifiPt.x - 5.2, y: wifiPt.y - 0.9, width: 2.0, height: 2.0)), with: .color(Color(red: 0.15, green: 0.58, blue: 1.0)))

        // 4. COLOR COPY BUTTON (CMY tri-color ring! Second from bottom-front)
        let colorCopyCenter = colPt(0.77)
        let cPressY = pose.beat == 2 ? pose.copyPress * 1.4 : 0.0
        let cPt = CGPoint(x: colorCopyCenter.x, y: colorCopyCenter.y + cPressY)

        if pose.copyRipple > 0.01 && pose.copyRipple < 0.98 {
            let r = 5.5 + pose.copyRipple * 18.0
            let rr = CGRect(x: cPt.x - r, y: cPt.y - r * 0.72, width: r * 2, height: r * 1.44)
            ctx.stroke(Path(ellipseIn: rr), with: .color(hpBlue.opacity((1.0 - pose.copyRipple) * 0.78)), lineWidth: 1.5)
        }

        let cRect = CGRect(x: cPt.x - 4.4, y: cPt.y - 2.7, width: 8.8, height: 5.4)
        ctx.fill(Path(ellipseIn: cRect), with: .color(pose.beat == 2 && pose.alignedGlow > 0.3 ? emerald : Color(red: 0.80, green: 0.82, blue: 0.85)))
        // Authentic Cyan / Magenta / Yellow tri-color ring arcs around Color Copy button!
        var cyanArc = Path()
        cyanArc.addArc(center: cPt, radius: 3.6, startAngle: .degrees(140), endAngle: .degrees(260), clockwise: false)
        var magArc = Path()
        magArc.addArc(center: cPt, radius: 3.6, startAngle: .degrees(260), endAngle: .degrees(20), clockwise: false)
        var yelArc = Path()
        yelArc.addArc(center: cPt, radius: 3.6, startAngle: .degrees(20), endAngle: .degrees(140), clockwise: false)
        ctx.stroke(cyanArc, with: .color(hpBlue), lineWidth: 1.25)
        ctx.stroke(magArc, with: .color(magenta), lineWidth: 1.25)
        ctx.stroke(yelArc, with: .color(copyYellow), lineWidth: 1.25)

        // 5. BLACK COPY BUTTON (very bottom-front, bold charcoal ring!)
        let blkPt = colPt(0.95)
        let bRect = CGRect(x: blkPt.x - 4.2, y: blkPt.y - 2.5, width: 8.4, height: 5.0)
        ctx.fill(Path(ellipseIn: bRect), with: .color(Color(red: 0.76, green: 0.78, blue: 0.81)))
        ctx.stroke(Path(ellipseIn: bRect), with: .color(Color(red: 0.20, green: 0.22, blue: 0.26)), lineWidth: 1.3)
    }

    private func drawScannerLid(ctx: GraphicsContext, cx: Double, cy: Double, lidOpen: Double) {
        let hingeY = cy - 16.5
        let leftX = cx - 55.0
        let rightX = cx + 78.0

        let openHeight = lidOpen * 35.0
        let closedDepth = (1.0 - lidOpen) * 21.5
        let frontY = lidOpen > 0.02 ? (hingeY - openHeight) : (hingeY + closedDepth)
        let topTaper = lidOpen * 6.5

        if lidOpen > 0.04 && lidOpen < 0.98 {
            var lidShadow = Path()
            lidShadow.move(to: CGPoint(x: leftX + 4, y: hingeY + 2))
            lidShadow.addLine(to: CGPoint(x: rightX - 2, y: hingeY + 2))
            lidShadow.addLine(to: CGPoint(x: rightX - 6, y: hingeY + 2 + (1 - lidOpen) * 16))
            lidShadow.addLine(to: CGPoint(x: leftX + 8, y: hingeY + 2 + (1 - lidOpen) * 16))
            lidShadow.closeSubpath()
            ctx.fill(lidShadow, with: .color(Color.black.opacity(0.18 * (1.0 - lidOpen))))
        }

        if lidOpen > 0.02 {
            // Lifted white lid showing recessed white foam document pad
            var lid = Path()
            lid.move(to: CGPoint(x: leftX, y: hingeY))
            lid.addLine(to: CGPoint(x: rightX, y: hingeY))
            lid.addLine(to: CGPoint(x: rightX - topTaper, y: frontY))
            lid.addLine(to: CGPoint(x: leftX + topTaper, y: frontY))
            lid.closeSubpath()
            ctx.fill(lid, with: .linearGradient(
                Gradient(colors: [Color(red: 0.92, green: 0.925, blue: 0.935), Color(red: 0.985, green: 0.988, blue: 0.992)]),
                startPoint: CGPoint(x: cx, y: hingeY),
                endPoint: CGPoint(x: cx, y: frontY)
            ))
            ctx.stroke(lid, with: .color(Color.black.opacity(dark ? 0.34 : 0.16)), lineWidth: 0.85)

            if openHeight > 14 {
                var pad = Path()
                pad.move(to: CGPoint(x: leftX + 12, y: hingeY - 4))
                pad.addLine(to: CGPoint(x: rightX - 10, y: hingeY - 4))
                pad.addLine(to: CGPoint(x: rightX - topTaper - 8, y: frontY + 5))
                pad.addLine(to: CGPoint(x: leftX + topTaper + 10, y: frontY + 5))
                pad.closeSubpath()
                ctx.fill(pad, with: .color(Color.white.opacity(0.86)))
                ctx.stroke(pad, with: .color(Color.black.opacity(0.08)), lineWidth: 0.6)
            }
        } else {
            // Closed pure matte-white rounded scanner lid (exact Photo #1 & #2 look!)
            var lid = Path()
            lid.move(to: CGPoint(x: leftX + 4, y: hingeY))
            lid.addLine(to: CGPoint(x: rightX - 4, y: hingeY))
            lid.addQuadCurve(to: CGPoint(x: rightX + 3, y: hingeY + closedDepth - 4), control: CGPoint(x: rightX + 2, y: hingeY + 4))
            lid.addQuadCurve(to: CGPoint(x: rightX - 3, y: hingeY + closedDepth), control: CGPoint(x: rightX + 2, y: hingeY + closedDepth))
            lid.addLine(to: CGPoint(x: leftX + 1, y: hingeY + closedDepth))
            lid.addQuadCurve(to: CGPoint(x: leftX - 4, y: hingeY + closedDepth - 4), control: CGPoint(x: leftX - 4, y: hingeY + closedDepth))
            lid.addQuadCurve(to: CGPoint(x: leftX + 4, y: hingeY), control: CGPoint(x: leftX - 1, y: hingeY + 3))
            lid.closeSubpath()
            ctx.fill(lid, with: .linearGradient(
                Gradient(colors: [Color(red: 0.985, green: 0.988, blue: 0.992), Color(red: 0.915, green: 0.922, blue: 0.932)]),
                startPoint: CGPoint(x: cx, y: hingeY),
                endPoint: CGPoint(x: cx, y: hingeY + closedDepth)
            ))
            ctx.stroke(lid, with: .color(Color.black.opacity(dark ? 0.30 : 0.16)), lineWidth: 0.85)

            // Signature subtle grey circular "hp" mark centered on the white lid (exact Photo #2!)
            let logoCx = (leftX + rightX) * 0.5
            let logoCy = hingeY + closedDepth * 0.48
            ctx.fill(Path(ellipseIn: CGRect(x: logoCx - 6.5, y: logoCy - 3.8, width: 13.0, height: 7.6)),
                     with: .color(Color(red: 0.62, green: 0.64, blue: 0.68)))
            let hpText = ctx.resolve(Text("hp").font(.system(size: 6.5, weight: .bold, design: .rounded)).italic().foregroundColor(.white))
            ctx.draw(hpText, at: CGPoint(x: logoCx, y: logoCy), anchor: .center)
        }
    }

    private func drawOpticalScanBeam(ctx: GraphicsContext, cx: Double, cy: Double, progress: Double) {
        let minX = cx - 53.0
        let maxX = cx + 75.0
        let beamX = minX + progress * (maxX - minX)

        let seamTrailW = min(38.0, beamX - minX)
        if seamTrailW > 1 {
            let seamRect = CGRect(x: beamX - seamTrailW, y: cy + 2.5, width: seamTrailW, height: 4.2)
            ctx.fill(Path(roundedRect: seamRect, cornerRadius: 2), with: .linearGradient(
                Gradient(colors: [.clear, hpBlue.opacity(0.65), Color(red: 0.72, green: 0.96, blue: 1.0)]),
                startPoint: CGPoint(x: seamRect.minX, y: seamRect.midY),
                endPoint: CGPoint(x: seamRect.maxX, y: seamRect.midY)
            ))
            let washRect = CGRect(x: beamX - seamTrailW * 0.85, y: cy - 15.5, width: seamTrailW * 0.85, height: 19.5)
            ctx.fill(Path(roundedRect: washRect, cornerRadius: 2), with: .linearGradient(
                Gradient(colors: [.clear, hpBlue.opacity(0.18), hpBlue.opacity(0.36)]),
                startPoint: CGPoint(x: washRect.minX, y: washRect.midY),
                endPoint: CGPoint(x: washRect.maxX, y: washRect.midY)
            ))
        }
        let bar = CGRect(x: beamX - 1.4, y: cy - 15.5, width: 2.8, height: 22.0)
        ctx.fill(Path(roundedRect: bar, cornerRadius: 1.4), with: .color(hpBlue.opacity(0.90)))
        let hotspot = CGRect(x: beamX - 5.5, y: cy + 2.0, width: 11, height: 5.0)
        ctx.fill(Path(ellipseIn: hotspot), with: .color(Color(red: 0.75, green: 0.97, blue: 1.0).opacity(0.95)))
    }

    private func drawCopyTouchCue(ctx: GraphicsContext, cx: Double, cy: Double, pose: AlignmentPose) {
        // Targets the LEFT-SIDE Copy button (colPt(0.77))
        let target = CGPoint(x: (cx - 71.5) - 0.77 * 6.0, y: (cy - 14.0) + 0.77 * 18.2 + pose.copyPress * 1.4)
        let entry = easeOutCubic(clamp((pose.cycleTime - 6.08) / 0.24, 0, 1))
        let exit = clamp((7.05 - pose.cycleTime) / 0.22, 0, 1)
        let alpha = min(entry, exit)
        guard alpha > 0.01 else { return }

        let lift = (1.0 - entry) * 14.0 + (1.0 - pose.copyPress) * 4.5
        let ringCenter = CGPoint(x: target.x, y: target.y - lift)
        let r = 8.0 - pose.copyPress * 1.6

        var c = ctx
        c.opacity = alpha
        c.fill(Path(ellipseIn: CGRect(x: ringCenter.x - r, y: ringCenter.y - r, width: r * 2, height: r * 2)),
               with: .color(hpBlue.opacity(0.20 + 0.24 * pose.copyPress)))
        c.stroke(Path(ellipseIn: CGRect(x: ringCenter.x - r, y: ringCenter.y - r, width: r * 2, height: r * 2)),
                 with: .color(hpBlue.opacity(0.92)), lineWidth: 1.5)
    }

    /// Authentic HP DeskJet 4926 blue & black calibration sheet
    private func drawAlignmentSheet(ctx: GraphicsContext, center: CGPoint, pose: AlignmentPose) {
        let baseW = 72.0
        let baseH = 50.0
        let w = max(4.0, baseW * pose.sheetScaleX)
        let h = max(10.0, baseH * pose.sheetScaleY)

        var sCtx = ctx
        sCtx.opacity = pose.sheetAlpha

        if pose.sheetLift > 0.02 {
            let shadowOffY = 3.0 + pose.sheetLift * 14.0
            let shadowScale = 1.0 - pose.sheetLift * 0.08
            let sw = w * shadowScale
            let sh = h * shadowScale * 0.72
            let sRect = CGRect(x: center.x - sw / 2, y: center.y + shadowOffY - sh / 2, width: sw, height: sh)
            sCtx.fill(Path(roundedRect: sRect, cornerRadius: 3),
                      with: .color(Color.black.opacity((dark ? 0.36 : 0.16) * (1.0 - pose.sheetLift * 0.45))))
        }

        sCtx.translateBy(x: center.x, y: center.y)
        sCtx.rotate(by: .degrees(pose.sheetRotation))

        let rect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        let paperFill = pose.sheetFaceDown
            ? Color(red: 0.965, green: 0.960, blue: 0.946)
            : Color(red: 0.996, green: 0.994, blue: 0.988)
        sCtx.fill(Path(roundedRect: rect, cornerRadius: 2.2), with: .color(paperFill))
        sCtx.stroke(Path(roundedRect: rect, cornerRadius: 2.2), with: .color(Color.black.opacity(0.22)), lineWidth: 0.7)

        guard w > 12 else { return }

        var inkCtx = sCtx
        inkCtx.opacity = pose.sheetFaceDown ? 0.11 : 0.95

        let padX = w * 0.08
        let padY = h * 0.10
        let innerW = w - padX * 2
        let innerH = h - padY * 2

        let regW = max(1.6, innerW * 0.045)
        for row in 0..<4 {
            let ry = rect.minY + padY + Double(row) * (innerH / 3.7)
            let rh = max(1.8, innerH * 0.13)
            inkCtx.fill(Path(CGRect(x: rect.minX + padX, y: ry, width: regW, height: rh)), with: .color(inkBlack))
            inkCtx.fill(Path(CGRect(x: rect.maxX - padX - regW, y: ry, width: regW, height: rh)), with: .color(inkBlack))
        }

        let contentX = rect.minX + padX + regW + w * 0.045
        let contentW = innerW - (regW + w * 0.045) * 2
        let topBarY = rect.minY + padY
        let topBarH = max(2.2, innerH * 0.14)
        for i in 0..<5 {
            let bx = contentX + Double(i) * (contentW / 5.0)
            let bw = (contentW / 5.0) * 0.78
            let col = i % 2 == 0 ? hpBlue : inkBlack
            inkCtx.fill(Path(CGRect(x: bx, y: topBarY, width: bw, height: topBarH)), with: .color(col))
        }

        let rowY1 = topBarY + topBarH + innerH * 0.11
        let rowY2 = rowY1 + innerH * 0.25
        let blockH = max(2.4, innerH * 0.17)
        let colStep = contentW / 5.0
        for colIdx in 0..<5 {
            let bx = contentX + Double(colIdx) * colStep
            let bw = colStep * 0.74
            inkCtx.fill(Path(CGRect(x: bx, y: rowY1, width: bw, height: blockH)), with: .color(hpBlue.opacity(0.88)))
            inkCtx.fill(Path(CGRect(x: bx + bw * 0.42, y: rowY1, width: max(0.8, bw * 0.18), height: blockH)), with: .color(hpBlueDeep))
            inkCtx.fill(Path(CGRect(x: bx, y: rowY2, width: bw, height: blockH)), with: .color(inkBlack.opacity(0.90)))
            inkCtx.fill(Path(CGRect(x: bx + bw * 0.2, y: rowY2 + blockH * 0.44, width: bw * 0.6, height: max(0.7, blockH * 0.14))), with: .color(.white.opacity(0.85)))
        }

        let footY = rect.maxY - padY - max(1.8, innerH * 0.10)
        inkCtx.fill(Path(CGRect(x: contentX, y: footY, width: contentW * 0.62, height: max(1.3, innerH * 0.06))), with: .color(hpBlueDeep.opacity(0.72)))

        var arrow = Path()
        let ax = rect.maxX - padX - regW - 1
        let ay = rect.maxY - padY
        arrow.move(to: CGPoint(x: ax, y: ay))
        arrow.addLine(to: CGPoint(x: ax - 4.5, y: ay))
        arrow.addLine(to: CGPoint(x: ax, y: ay - 4.5))
        arrow.closeSubpath()
        sCtx.fill(arrow, with: .color(pose.sheetFaceDown ? hpBlue.opacity(0.82) : coralMark.opacity(0.92)))
    }

    // MARK: - Tab 2: Editorial Print Quality & Optical Loupe Demo

    private var qualityTimeline: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.5 : 1.0 / 60.0)) { context in
            let cycle = 7.5
            let elapsed = previewTime ?? (reduceMotion ? 3.2 : (context.date.timeIntervalSinceReferenceDate - timelineOrigin + phaseOffset))
            let t = ((elapsed.truncatingRemainder(dividingBy: cycle)) + cycle).truncatingRemainder(dividingBy: cycle)
            let tier = min(2, Int(t / 2.5))
            let p = (t - Double(tier) * 2.5) / 2.5

            let loupePos: Double = {
                let seg = t / 2.5
                let i = min(2, Int(seg))
                let local = seg - Double(i)
                if local < 0.72 { return Double(i) }
                let glide = easeInOutCubic((local - 0.72) / 0.28)
                if i < 2 { return Double(i) + glide }
                return 2.0 * (1.0 - glide)
            }()

            VStack(alignment: .leading, spacing: 8) {
                qualityStage(tier: tier, loupePos: loupePos)
                    .frame(height: 148)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08), lineWidth: 0.8)
                    )

                HStack(spacing: 6) {
                    stepPill(index: 1, text: "草稿 300 dpi", active: tier == 0, done: false, progress: tier == 0 ? p : 0) {
                        jumpToQualityTier(0)
                    }
                    stepPill(index: 2, text: "默认彩打 600", active: tier == 1, done: false, progress: tier == 1 ? p : 0) {
                        jumpToQualityTier(1)
                    }
                    stepPill(index: 3, text: "最佳 1200 dpi", active: tier == 2, done: false, progress: tier == 2 ? p : 0) {
                        jumpToQualityTier(2)
                    }
                }

                Text("默认彩色 600 dpi · 打印弹窗选「黑白」自动走纯黑墨盒 (KGray) 零耗彩墨")
                    .font(.system(size: 9.8))
                    .foregroundStyle(secondary)
                    .lineLimit(1)
            }
        }
    }

    private func qualityStage(tier: Int, loupePos: Double) -> some View {
        let accents: [Color] = [hpBlue, emerald, magenta]
        let names = ["草稿 · 300 dpi", "正常 · 600 dpi (默认)", "最佳 · 1200 dpi"]
        let notes = ["极速省墨 -30% · 适合讲义草稿", "默认彩打 · 4× 清晰度 · 论文/PPT", "物理喷头极限 · 细线彩图/照片"]

        return ZStack {
            LinearGradient(colors: [stageTop, stageBottom], startPoint: .top, endPoint: .bottom)

            Canvas { ctx, size in
                drawStudioBackdrop(ctx: ctx, size: size)

                let marginX: CGFloat = 14
                let gap: CGFloat = 8
                let cardW = (size.width - marginX * 2 - gap * 2) / 3.0
                let cardY: CGFloat = 34
                let cardH: CGFloat = 78

                for i in 0..<3 {
                    let dist = abs(loupePos - Double(i))
                    let focus = max(0.0, 1.0 - min(1.0, dist))
                    let rect = CGRect(
                        x: marginX + CGFloat(i) * (cardW + gap),
                        y: cardY - CGFloat(focus) * 3.0,
                        width: cardW,
                        height: cardH + CGFloat(focus) * 4.0
                    )

                    ctx.fill(Path(roundedRect: rect, cornerRadius: 8),
                             with: .color(dark ? Color(red: 0.13, green: 0.16, blue: 0.21) : Color(red: 0.995, green: 0.992, blue: 0.985)))
                    ctx.stroke(Path(roundedRect: rect, cornerRadius: 8),
                               with: .color(focus > 0.4 ? accents[i].opacity(0.82) : (dark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))),
                               lineWidth: focus > 0.4 ? 1.4 : 0.8)

                    let swatch = CGRect(x: rect.minX + 8, y: rect.minY + 10, width: rect.width - 16, height: 24)
                    ctx.fill(Path(roundedRect: swatch, cornerRadius: 4),
                             with: .color(dark ? Color.black.opacity(0.28) : Color(red: 0.94, green: 0.93, blue: 0.91)))

                    let cols = i == 0 ? 7 : (i == 1 ? 11 : 16)
                    let rows = i == 0 ? 2 : (i == 1 ? 3 : 4)
                    let dotR: CGFloat = i == 0 ? 1.55 : (i == 1 ? 1.15 : 0.82)
                    let padS: CGFloat = 4
                    for r in 0..<rows {
                        for c in 0..<cols {
                            let dx = swatch.minX + padS + (swatch.width - padS * 2) * (CGFloat(c) / CGFloat(max(1, cols - 1)))
                            let dy = swatch.minY + padS + (swatch.height - padS * 2) * (CGFloat(r) / CGFloat(max(1, rows - 1)))
                            let dotCol: Color = (c + r) % 4 == 0 ? hpBlue : ((c + r) % 4 == 1 ? magenta : ((c + r) % 4 == 2 ? amber : (dark ? Color.white.opacity(0.85) : inkBlack)))
                            ctx.fill(Path(ellipseIn: CGRect(x: dx - dotR, y: dy - dotR, width: dotR * 2, height: dotR * 2)),
                                     with: .color(dotCol.opacity(0.55 + 0.45 * focus)))
                        }
                    }

                    let line1 = CGRect(x: rect.minX + 8, y: swatch.maxY + 8, width: rect.width * 0.44, height: 3.5)
                    let line2 = CGRect(x: rect.minX + 8, y: swatch.maxY + 15, width: rect.width * 0.52, height: 2.5)
                    let line3 = CGRect(x: rect.minX + 8, y: swatch.maxY + 21, width: rect.width * 0.36, height: 2.5)
                    ctx.fill(Path(roundedRect: line1, cornerRadius: 1.5), with: .color(accents[i].opacity(0.85)))
                    ctx.fill(Path(roundedRect: line2, cornerRadius: 1.2), with: .color(dark ? Color.white.opacity(0.28) : inkBlack.opacity(0.26)))
                    ctx.fill(Path(roundedRect: line3, cornerRadius: 1.2), with: .color(dark ? Color.white.opacity(0.16) : inkBlack.opacity(0.16)))

                    let dpiTag = i == 0 ? "300" : (i == 1 ? "600" : "1200")
                    let resolved = ctx.resolve(
                        Text(dpiTag)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(focus > 0.4 ? accents[i] : secondary.opacity(0.65))
                    )
                    ctx.draw(resolved, at: CGPoint(x: rect.maxX - 8, y: rect.maxY - 12), anchor: .trailing)
                }

                let loupeX = marginX + cardW * 0.5 + CGFloat(loupePos) * (cardW + gap)
                let loupeCenter = CGPoint(x: loupeX, y: cardY + 22)
                let lr: CGFloat = 15.5
                ctx.fill(Path(ellipseIn: CGRect(x: loupeCenter.x - lr, y: loupeCenter.y - lr, width: lr * 2, height: lr * 2)),
                         with: .color(accents[tier].opacity(0.10)))
                ctx.stroke(Path(ellipseIn: CGRect(x: loupeCenter.x - lr, y: loupeCenter.y - lr, width: lr * 2, height: lr * 2)),
                           with: .color(accents[tier].opacity(0.92)), lineWidth: 1.8)
            }

            HStack(spacing: 6) {
                Circle().fill(accents[tier]).frame(width: 6, height: 6)
                Text(names[tier])
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(dark ? Color.white.opacity(0.92) : inkBlack)
                Spacer()
                Text("KGray 纯黑省彩墨")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Text(notes[tier])
                .font(.system(size: 9.8, weight: .medium))
                .foregroundStyle(dark ? Color.white.opacity(0.82) : inkBlack.opacity(0.78))
                .padding(.horizontal, 9).padding(.vertical, 3.5)
                .background((dark ? Color.black.opacity(0.35) : Color.white.opacity(0.82)), in: Capsule())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 8)
        }
    }

    // MARK: - Interactive Step Pills & Math Helpers

    private func jumpToBeat(_ beat: Int) {
        timelineOrigin = Date.timeIntervalSinceReferenceDate
        phaseOffset = Double(beat) * 3.0 + 0.02
    }

    private func jumpToQualityTier(_ tier: Int) {
        timelineOrigin = Date.timeIntervalSinceReferenceDate
        phaseOffset = Double(tier) * 2.5 + 0.02
    }

    private func stepPill(index: Int, text: String, active: Bool, done: Bool, progress: Double, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 3.5) {
                    Text("\(index)")
                        .font(.system(size: 8.5, weight: .bold)).monospacedDigit()
                        .foregroundStyle(active || done ? .white : secondary)
                        .frame(width: 13.5, height: 13.5)
                        .background(done ? emerald : (active ? hpBlue : .primary.opacity(0.11)), in: Circle())
                    Text(text)
                        .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? .primary : secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                GeometryReader { geo in
                    Capsule().fill(.primary.opacity(0.10)).overlay(alignment: .leading) {
                        Capsule().fill(done ? emerald : hpBlue)
                            .frame(width: geo.size.width * clamp(progress, 0, 1))
                    }
                }
                .frame(height: 2.5)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        max(lo, min(hi, v))
    }

    private func easeInQuad(_ x: Double) -> Double {
        let c = clamp(x, 0, 1)
        return c * c
    }

    private func easeInCubic(_ x: Double) -> Double {
        let c = clamp(x, 0, 1)
        return c * c * c
    }

    private func easeOutCubic(_ x: Double) -> Double {
        let c = clamp(x, 0, 1)
        return 1 - pow(1 - c, 3)
    }

    private func easeOutQuint(_ x: Double) -> Double {
        let c = clamp(x, 0, 1)
        return 1 - pow(1 - c, 5)
    }

    private func easeInOutCubic(_ x: Double) -> Double {
        let c = clamp(x, 0, 1)
        return c < 0.5 ? 4 * c * c * c : 1 - pow(-2 * c + 2, 3) / 2
    }

    private func easeInOutQuart(_ x: Double) -> Double {
        let c = clamp(x, 0, 1)
        return c < 0.5 ? 8 * c * c * c * c : 1 - pow(-2 * c + 2, 4) / 2
    }

    private func easeInOutSine(_ x: Double) -> Double {
        let c = clamp(x, 0, 1)
        return -(cos(.pi * c) - 1) / 2
    }

    private func easeOutBack(_ x: Double, overshoot: Double = 1.2) -> Double {
        let c = clamp(x, 0, 1)
        let c1 = overshoot
        let c3 = c1 + 1
        return 1 + c3 * pow(c - 1, 3) + c1 * pow(c - 1, 2)
    }
}
