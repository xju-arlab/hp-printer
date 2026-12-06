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

    // MARK: - Editorial Palette (Tactile Studio Paper + Industrial HP Hardware)

    private var dark: Bool { colorScheme == .dark }
    private var cardBg: Color { dark ? Color(red: 0.086, green: 0.106, blue: 0.142) : Color(red: 0.955, green: 0.962, blue: 0.976) }
    private var stageTop: Color { dark ? Color(red: 0.082, green: 0.098, blue: 0.129) : Color(red: 0.962, green: 0.954, blue: 0.938) }
    private var stageBottom: Color { dark ? Color(red: 0.052, green: 0.064, blue: 0.088) : Color(red: 0.908, green: 0.896, blue: 0.872) }
    private var deskSurface: Color { dark ? Color(red: 0.112, green: 0.132, blue: 0.168) : Color(red: 0.862, green: 0.846, blue: 0.818) }
    private var gridStroke: Color { dark ? Color.white.opacity(0.036) : Color(red: 0.25, green: 0.22, blue: 0.18).opacity(0.048) }
    private var secondary: Color { dark ? Color(red: 0.65, green: 0.71, blue: 0.79) : Color(red: 0.34, green: 0.38, blue: 0.44) }
    private var hpBlue: Color { Color(red: 0.00, green: 0.588, blue: 0.839) }
    private var hpBlueDeep: Color { Color(red: 0.00, green: 0.425, blue: 0.690) }
    private var inkBlack: Color { Color(red: 0.118, green: 0.137, blue: 0.173) }
    private var emerald: Color { dark ? Color(red: 0.21, green: 0.84, blue: 0.61) : Color(red: 0.06, green: 0.58, blue: 0.39) }
    private var amber: Color { dark ? Color(red: 0.98, green: 0.72, blue: 0.32) : Color(red: 0.72, green: 0.43, blue: 0.04) }
    private var coralMark: Color { Color(red: 0.91, green: 0.34, blue: 0.28) }
    private var magenta: Color { Color(red: 0.86, green: 0.24, blue: 0.54) }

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
            Text(calibrationNeeded ? (title.isEmpty ? "HP 4900 喷头光学对齐" : title) : "HP 4900 校准与画质指南")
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
        let lidAngle: Double      // 0 (closed) ... 1 (fully open ~44deg)
        let chassisDrop: Double   // contact cushion on lid close (pt)
        let sheetVisible: Bool
        let sheetX: Double        // relative to printer center
        let sheetY: Double        // relative to printer center
        let sheetRotation: Double // degrees in screen plane
        let sheetScaleX: Double   // foreshortening & flip
        let sheetScaleY: Double
        let sheetFaceDown: Bool
        let sheetLift: Double     // 0 (resting) ... 1 (high arc) -> drives shadow separation
        let sheetAlpha: Double
        let sheetClipSlot: Bool   // mask upper portion while emerging from output slot
        let cornerLock: Double    // 0...1 front-right corner guide highlight
        let copyPress: Double     // 0...1 tactile button depression
        let copyRipple: Double    // 0...1 radial confirmation ripple
        let scanProgress: Double  // -1 (off) or 0...1 optical CIS light bar sweep
        let alignedGlow: Double   // 0...1 final emerald alignment lock badge
        let badgeLift: Double     // 0...1 damped badge entrance
    }

    private func evaluateAlignment(at rawTime: Double) -> AlignmentPose {
        let cycle = 9.0
        let t = ((rawTime.truncatingRemainder(dividingBy: cycle)) + cycle).truncatingRemainder(dividingBy: cycle)
        let beat = min(2, Int(t / 3.0))
        let p = (t - Double(beat) * 3.0) / 3.0

        // --- Lid kinematics (opens with overshoot in Beat 1, gravity-accelerates closed with cushion) ---
        let lidAngle: Double = {
            if t < 2.86 { return 0 }
            if t < 3.62 {
                // Smooth anticipation + crisp open with tiny spring overshoot
                let u = (t - 2.86) / 0.76
                return easeOutBack(u, overshoot: 0.75)
            }
            if t < 5.08 { return 1.0 + sin((t - 3.62) * 3.0) * 0.006 }
            if t < 5.66 {
                // Accelerating gravity close
                let u = (t - 5.08) / 0.58
                return max(0, 1.0 - easeInCubic(u))
            }
            return 0
        }()

        // Chassis landing cushion when lid closes at t = 5.66s (Disney Squash/Contact)
        let chassisDrop: Double = {
            let dt = t - 5.66
            guard dt >= 0 && dt < 0.34 else { return 0 }
            let env = exp(-dt * 14.0)
            return sin(dt * 32.0) * env * 1.9
        }()

        // --- Alignment Sheet Kinematics (Continuous across Beat 0 -> Beat 1) ---
        var sheetVisible = false
        var sheetX = -22.0
        var sheetY = 30.0
        var sheetRot = 0.0
        var sheetSX = 1.0
        var sheetSY = 0.72
        var sheetFaceDown = false
        var sheetLift = 0.0
        var sheetAlpha = 1.0
        var sheetClipSlot = false

        if t < 1.55 {
            // Beat 0A: Eject smoothly out of front output tray + readable hero hold showing real HP blue/black pattern
            sheetVisible = true
            sheetClipSlot = t < 1.02
            let eject = easeOutQuint(clamp((t - 0.16) / 0.86, 0, 1))
            // Subtle trailing-edge overshoot settle
            let settle = t > 0.92 ? exp(-(t - 0.92) * 11.0) * sin((t - 0.92) * 24.0) * 1.4 : 0
            sheetX = -24.0
            sheetY = 10.0 + eject * 22.0 + settle
            sheetSX = 0.96 + eject * 0.08
            sheetSY = 0.44 + eject * 0.42
            sheetLift = 0.06
            sheetFaceDown = false
        } else if t < 2.95 {
            // Beat 0B: Anticipation dip -> Graceful curved arc lift -> True 3D foreshortened flip face-down
            sheetVisible = true
            let u = (t - 1.55) / 1.40
            // Anticipation dip in first 12%
            let dip = u < 0.14 ? sin((u / 0.14) * .pi) * 3.8 : 0.0
            let arc = easeInOutCubic(clamp((u - 0.10) / 0.90, 0, 1))
            // Flip happens cleanly during mid-air apex (0.28..0.82)
            let flipU = easeInOutQuart(clamp((u - 0.26) / 0.56, 0, 1))
            let theta = flipU * .pi
            let cosTheta = cos(theta)
            sheetFaceDown = theta > (.pi * 0.5)

            // Arc path lifts sheet high and slightly right toward flatbed
            let apexLift = sin(arc * .pi) * 14.0
            sheetX = -24.0 + arc * 42.0
            sheetY = 32.0 + dip - arc * 48.0 - apexLift
            sheetRot = -sin(arc * .pi) * 6.5
            // True 3D horizontal flip with slight perspective stretch near 90deg
            sheetSX = max(0.08, abs(cosTheta) * 1.04)
            sheetSY = 0.86 - arc * 0.22 + sin(theta) * 0.08
            sheetLift = 0.06 + arc * 0.72 + sin(arc * .pi) * 0.22
        } else if t < 5.55 {
            // Beat 1: Glide under open lid -> dock flush against FRONT-RIGHT corner guide -> lid closes over it
            sheetVisible = true
            let travelU = easeInOutCubic(clamp((t - 3.35) / 1.15, 0, 1))
            // Slight arc descent into glass bed
            let arcH = sin(travelU * .pi) * 9.0
            sheetX = 18.0 - travelU * 4.5 // docks precisely flush at front-right glass corner (+13.5)
            sheetY = -16.0 + travelU * 9.5 - arcH
            sheetRot = (1.0 - travelU) * -3.0
            sheetSX = 1.04 - travelU * 0.14
            sheetSY = 0.64 - travelU * 0.28
            sheetFaceDown = true
            sheetLift = max(0.0, (1.0 - travelU) * 0.78)
            // Once lid sweeps past halfway closed, sheet smoothly tucks beneath lid
            if t > 5.28 {
                sheetAlpha = max(0.0, 1.0 - (t - 5.28) / 0.24)
            }
        }

        // Front-right corner guide glow (causes-and-effect: triggers 0.06s after sheet docks!)
        let cornerLock: Double = {
            if t < 3.40 || t > 5.38 { return 0 }
            if t < 4.46 {
                // Subtle invitation pulse while sheet approaches
                return 0.28 + 0.14 * sin((t - 3.40) * 6.0)
            }
            if t < 5.15 {
                // Crisp locked confirmation!
                let u = clamp((t - 4.46) / 0.18, 0, 1)
                return 0.42 + 0.58 * easeOutBack(u, overshoot: 0.6)
            }
            return max(0, 1.0 - (t - 5.15) / 0.23)
        }()

        // Beat 2A: Tactile Copy Button press (anticipation hover -> crisp down -> spring release)
        let copyPress: Double = {
            if t < 6.32 || t > 6.90 { return 0 }
            if t < 6.52 { return easeInQuad((t - 6.32) / 0.20) }
            return max(0, 1.0 - easeOutBack((t - 6.52) / 0.38, overshoot: 0.45))
        }()

        let copyRipple: Double = {
            guard t >= 6.48 && t < 7.42 else { return 0 }
            return easeOutCubic((t - 6.48) / 0.94)
        }()

        // Beat 2B: Real Optical CIS Scan Bar sweep across glass bed
        let scanProgress: Double = {
            guard t >= 6.84 && t <= 8.06 else { return -1 }
            return easeInOutSine((t - 6.84) / 1.22)
        }()

        // Beat 2C: Emerald Optical Alignment Lock badge (delayed 3 frames behind scan completion)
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
                    stepPill(index: 3, text: "按机身复印键", active: pose.beat == 2, done: false, progress: pose.beat == 2 ? pose.beatProgress : 0) {
                        jumpToBeat(2)
                    }
                }

                Text(calibrationNeeded && !subtitle.isEmpty ? subtitle : "点击步骤可定位 · 蓝黑校准块朝下贴紧玻璃右前角 ◢ 按复印键自动对齐")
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

            // 2. Soft Overhead Studio Keylight shifting subtly with narrative focus
            let lightX = pose.beat == 0 ? 0.44 : (pose.beat == 1 ? 0.50 : 0.66)
            RadialGradient(
                colors: [
                    (dark ? Color.white.opacity(0.07) : Color.white.opacity(0.65)),
                    (pose.beat == 2 && pose.alignedGlow > 0.1 ? emerald.opacity(0.11 * pose.alignedGlow) : hpBlue.opacity(dark ? 0.08 : 0.05)),
                    .clear
                ],
                center: UnitPoint(x: lightX, y: 0.24),
                startRadius: 8,
                endRadius: 175
            )

            Canvas { ctx, size in
                drawStudioBackdrop(ctx: ctx, size: size)

                let cx = size.width * 0.50
                let cy = size.height * 0.59 + pose.chassisDrop

                // Printer chassis + flatbed scanner bed + rear hinge
                drawPrinterChassis(ctx: ctx, cx: cx, cy: cy, pose: pose)

                // If sheet is on the glass bed during Beat 1, draw it ON the glass BEFORE the closing lid covers it
                if pose.sheetVisible && pose.beat >= 1 {
                    drawAlignmentSheet(
                        ctx: ctx,
                        center: CGPoint(x: cx + pose.sheetX, y: cy + pose.sheetY),
                        pose: pose
                    )
                }

                // Hinged scanner lid (covers flatbed when closed; opens upward cleanly with foam underside)
                drawScannerLid(ctx: ctx, cx: cx, cy: cy, lidOpen: pose.lidAngle)

                // Real optical CIS scan bar glow shining along the closed lid seam & translucent top edge in Beat 2
                if pose.scanProgress >= 0 {
                    drawOpticalScanBeam(ctx: ctx, cx: cx, cy: cy, progress: pose.scanProgress)
                }

                // In Beat 0, sheet emerges from the FRONT output tray & flips in foreground above the chassis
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

                // Tactile finger/touch cue descending on Copy button in Beat 2
                if pose.beat == 2 && pose.cycleTime >= 6.08 && pose.cycleTime <= 7.05 {
                    drawCopyTouchCue(ctx: ctx, cx: cx, cy: cy, pose: pose)
                }
            }

            // 3. Restrained Editorial Beat Caption (Top-Left)
            HStack(spacing: 5) {
                Text(pose.beat == 0 ? "01" : pose.beat == 1 ? "02" : "03")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(pose.beat == 2 && pose.alignedGlow > 0.3 ? emerald : hpBlue)
                Text(pose.beat == 0 ? "取出蓝黑校准页 · 翻转朝下" : pose.beat == 1 ? "紧贴扫描玻璃右前角 ◢" : "合盖按复印键 · 光学扫描")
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

            // 4. Contextual Callout: Beat 0 Real Sheet Note / Beat 1 Corner Lock / Beat 2 Aligned Badge
            if pose.beat == 0 && pose.cycleTime > 0.85 && pose.cycleTime < 1.80 {
                let show = min(1.0, (pose.cycleTime - 0.85) / 0.22) * min(1.0, (1.80 - pose.cycleTime) / 0.22)
                editorialMicroBadge(text: "蓝黑校准块", tint: hpBlue, icon: "doc.plaintext")
                    .opacity(show)
                    .offset(x: 82, y: 36 + (1 - show) * 6)
            } else if pose.beat == 1 && pose.cornerLock > 0.55 {
                let show = clamp((pose.cornerLock - 0.55) / 0.45, 0, 1)
                editorialMicroBadge(text: "对齐右前角 ◢", tint: hpBlue, icon: "arrow.down.right.square")
                    .opacity(show)
                    .offset(x: 80, y: -38 + (1 - show) * 6)
            } else if pose.beat == 2 && pose.alignedGlow > 0.02 {
                editorialMicroBadge(text: "喷头已光学对齐", tint: emerald, icon: "checkmark.circle.fill")
                    .opacity(pose.alignedGlow)
                    .offset(x: 78, y: -42 + (1 - pose.badgeLift) * 10)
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

    // MARK: - Architectural Drawing Primitives

    private func drawStudioBackdrop(ctx: GraphicsContext, size: CGSize) {
        // Subtle technical blueprint hairlines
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

        // Grounded tabletop horizon plane
        let horizonY = size.height * 0.72
        let deskRect = CGRect(x: 0, y: horizonY, width: size.width, height: size.height - horizonY)
        ctx.fill(Path(deskRect), with: .color(deskSurface.opacity(dark ? 0.52 : 0.72)))
        var seam = Path()
        seam.move(to: CGPoint(x: 0, y: horizonY))
        seam.addLine(to: CGPoint(x: size.width, y: horizonY))
        ctx.stroke(seam, with: .color(dark ? Color.white.opacity(0.06) : Color.black.opacity(0.08)), lineWidth: 0.7)
    }

    private func drawPrinterChassis(ctx: GraphicsContext, cx: Double, cy: Double, pose: AlignmentPose) {
        // 1. Soft grounded contact shadow beneath HP DeskJet 4900
        let shadowRect = CGRect(x: cx - 96, y: cy + 25, width: 192, height: 15)
        ctx.fill(Path(ellipseIn: shadowRect), with: .color(Color.black.opacity(dark ? 0.45 : 0.14)))

        // 2. Lower Charcoal Core Base (HP DeskJet 4900 iconic two-tone industrial design)
        let baseRect = CGRect(x: cx - 88, y: cy + 4, width: 176, height: 28)
        ctx.fill(Path(roundedRect: baseRect, cornerRadius: 8), with: .linearGradient(
            Gradient(colors: [Color(red: 0.21, green: 0.24, blue: 0.29), Color(red: 0.13, green: 0.15, blue: 0.19)]),
            startPoint: CGPoint(x: cx, y: baseRect.minY),
            endPoint: CGPoint(x: cx, y: baseRect.maxY)
        ))

        // 3. Matte Ceramic-White Upper Shell Deck (3/4 angled trapezoid)
        var upperDeck = Path()
        upperDeck.move(to: CGPoint(x: cx - 82, y: cy - 18))
        upperDeck.addLine(to: CGPoint(x: cx + 82, y: cy - 18))
        upperDeck.addLine(to: CGPoint(x: cx + 92, y: cy + 10))
        upperDeck.addLine(to: CGPoint(x: cx - 92, y: cy + 10))
        upperDeck.closeSubpath()
        ctx.fill(upperDeck, with: .linearGradient(
            Gradient(colors: [Color(red: 0.965, green: 0.960, blue: 0.948), Color(red: 0.878, green: 0.870, blue: 0.854)]),
            startPoint: CGPoint(x: cx, y: cy - 18),
            endPoint: CGPoint(x: cx, y: cy + 10)
        ))
        ctx.stroke(upperDeck, with: .color(Color.black.opacity(dark ? 0.35 : 0.14)), lineWidth: 0.9)

        // Front ivory fascia bezel lip
        let fascia = CGRect(x: cx - 92, y: cy + 7, width: 184, height: 9)
        ctx.fill(Path(roundedRect: fascia, cornerRadius: 4), with: .linearGradient(
            Gradient(colors: [Color(red: 0.94, green: 0.93, blue: 0.91), Color(red: 0.83, green: 0.82, blue: 0.80)]),
            startPoint: CGPoint(x: cx, y: fascia.minY),
            endPoint: CGPoint(x: cx, y: fascia.maxY)
        ))

        // 4. Recessed Smoked-Glass Flatbed Scanner Window (visible when lid opens, plus subtle rim)
        var glassPath = Path()
        glassPath.move(to: CGPoint(x: cx - 68, y: cy - 15))
        glassPath.addLine(to: CGPoint(x: cx + 44, y: cy - 15))
        glassPath.addLine(to: CGPoint(x: cx + 48, y: cy + 3))
        glassPath.addLine(to: CGPoint(x: cx - 72, y: cy + 3))
        glassPath.closeSubpath()
        ctx.fill(glassPath, with: .linearGradient(
            Gradient(colors: [Color(red: 0.10, green: 0.14, blue: 0.20), Color(red: 0.15, green: 0.21, blue: 0.28)]),
            startPoint: CGPoint(x: cx - 70, y: cy - 15),
            endPoint: CGPoint(x: cx + 46, y: cy + 3)
        ))
        ctx.stroke(glassPath, with: .color(Color.white.opacity(0.22)), lineWidth: 0.7)

        // Subtle diagonal optical glass reflection sheen
        var sheen = Path()
        sheen.move(to: CGPoint(x: cx - 44, y: cy - 15))
        sheen.addLine(to: CGPoint(x: cx - 22, y: cy - 15))
        sheen.addLine(to: CGPoint(x: cx - 36, y: cy + 3))
        sheen.addLine(to: CGPoint(x: cx - 56, y: cy + 3))
        sheen.closeSubpath()
        ctx.fill(sheen, with: .color(Color.white.opacity(0.08)))

        // 5. FRONT-RIGHT CORNER ALIGNMENT GUIDE MARK (◢ + crisp L-bracket on flatbed rim!)
        let cornerX = cx + 47.0
        let cornerY = cy + 2.5
        var lGuide = Path()
        lGuide.move(to: CGPoint(x: cornerX - 13, y: cornerY))
        lGuide.addLine(to: CGPoint(x: cornerX, y: cornerY))
        lGuide.addLine(to: CGPoint(x: cornerX - 2.2, y: cornerY - 10))
        let guideColor = pose.cornerLock > 0.05 ? hpBlue.opacity(0.45 + 0.55 * pose.cornerLock) : Color.white.opacity(0.32)
        ctx.stroke(lGuide, with: .color(guideColor), style: StrokeStyle(lineWidth: pose.cornerLock > 0.5 ? 2.2 : 1.3, lineCap: .round, lineJoin: .round))

        // Miniature engraved alignment triangle at front-right rim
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

        // 6. Front Output Paper Slot Cavity (centered-left under fascia)
        let slotRect = CGRect(x: cx - 64, y: cy + 16, width: 82, height: 7)
        ctx.fill(Path(roundedRect: slotRect, cornerRadius: 3), with: .color(Color(red: 0.07, green: 0.08, blue: 0.11)))
        // Output tray extender lip
        let trayLip = CGRect(x: cx - 56, y: cy + 25, width: 66, height: 3.5)
        ctx.fill(Path(roundedRect: trayLip, cornerRadius: 1.8), with: .color(Color(red: 0.34, green: 0.37, blue: 0.42)))

        // 7. Right Control Deck: Mini LCD Status Strip + Tactile Copy Button (with real 2-page Copy glyph!)
        let deckRect = CGRect(x: cx + 52, y: cy - 11, width: 32, height: 18)
        ctx.fill(Path(roundedRect: deckRect, cornerRadius: 4), with: .color(Color(red: 0.16, green: 0.19, blue: 0.24)))
        ctx.stroke(Path(roundedRect: deckRect, cornerRadius: 4), with: .color(Color.white.opacity(0.14)), lineWidth: 0.6)

        // Status LED dot on control deck
        let ledColor: Color = pose.alignedGlow > 0.25 ? emerald : (pose.scanProgress >= 0 ? hpBlue : Color(red: 0.45, green: 0.82, blue: 0.96))
        let ledRect = CGRect(x: deckRect.minX + 5, y: deckRect.minY + 4, width: 3.6, height: 3.6)
        ctx.fill(Path(ellipseIn: ledRect), with: .color(ledColor))

        // Tactile Copy Button (depresses cleanly on Beat 2!)
        let copyCenter = CGPoint(x: deckRect.maxX - 10, y: deckRect.midY + 1 + pose.copyPress * 1.8)
        if pose.copyRipple > 0.01 && pose.copyRipple < 0.98 {
            let r = 6.5 + pose.copyRipple * 18.0
            let rr = CGRect(x: copyCenter.x - r, y: copyCenter.y - r, width: r * 2, height: r * 2)
            ctx.stroke(Path(ellipseIn: rr), with: .color(hpBlue.opacity((1.0 - pose.copyRipple) * 0.72)), lineWidth: 1.5)
        }
        // Button base shadow (disappears when pressed down)
        if pose.copyPress < 0.8 {
            let baseBtn = CGRect(x: copyCenter.x - 6.8, y: copyCenter.y - 5.2 + (1.0 - pose.copyPress) * 1.4, width: 13.6, height: 11.6)
            ctx.fill(Path(roundedRect: baseBtn, cornerRadius: 5.5), with: .color(Color.black.opacity(0.45)))
        }
        let btnRect = CGRect(x: copyCenter.x - 6.5, y: copyCenter.y - 5.8, width: 13.0, height: 11.6)
        let btnFill: Color = pose.beat == 2 ? (pose.alignedGlow > 0.3 ? emerald : hpBlue) : Color(red: 0.30, green: 0.34, blue: 0.40)
        ctx.fill(Path(roundedRect: btnRect, cornerRadius: 5.5), with: .color(btnFill))
        ctx.stroke(Path(roundedRect: btnRect, cornerRadius: 5.5), with: .color(Color.white.opacity(0.55)), lineWidth: 0.7)

        // Authentic HP Copy button icon (two overlapping mini pages)
        let pBack = CGRect(x: copyCenter.x - 3.0, y: copyCenter.y - 3.2, width: 4.0, height: 4.8)
        let pFront = CGRect(x: copyCenter.x - 1.0, y: copyCenter.y - 1.6, width: 4.0, height: 4.8)
        ctx.stroke(Path(roundedRect: pBack, cornerRadius: 0.8), with: .color(.white.opacity(0.85)), lineWidth: 0.8)
        ctx.fill(Path(roundedRect: pFront, cornerRadius: 0.8), with: .color(btnFill))
        ctx.stroke(Path(roundedRect: pFront, cornerRadius: 0.8), with: .color(.white), lineWidth: 0.9)
    }

    private func drawScannerLid(ctx: GraphicsContext, cx: Double, cy: Double, lidOpen: Double) {
        // Rear hinge pivot along back edge of flatbed (cy - 17)
        let hingeY = cy - 17.0
        let leftX = cx - 76.0
        let rightX = cx + 48.0

        // When closed (lidOpen = 0), lid lies flat covering glass (y: cy-17 .. cy+5).
        // When open (lidOpen = 1), lid swings upward around rear hinge showing white foam underside!
        let openHeight = lidOpen * 34.0
        let closedDepth = (1.0 - lidOpen) * 21.0
        let frontY = lidOpen > 0.02 ? (hingeY - openHeight) : (hingeY + closedDepth)
        let topTaper = lidOpen * 7.0

        // Soft cast shadow onto glass while lid is partially open
        if lidOpen > 0.04 && lidOpen < 0.98 {
            var lidShadow = Path()
            lidShadow.move(to: CGPoint(x: leftX + 4, y: hingeY + 2))
            lidShadow.addLine(to: CGPoint(x: rightX - 2, y: hingeY + 2))
            lidShadow.addLine(to: CGPoint(x: rightX - 6, y: hingeY + 2 + (1 - lidOpen) * 16))
            lidShadow.addLine(to: CGPoint(x: leftX + 8, y: hingeY + 2 + (1 - lidOpen) * 16))
            lidShadow.closeSubpath()
            ctx.fill(lidShadow, with: .color(Color.black.opacity(0.18 * (1.0 - lidOpen))))
        }

        var lid = Path()
        if lidOpen > 0.02 {
            // Underside view of lifted scanner lid (with recessed white pressure foam mat!)
            lid.move(to: CGPoint(x: leftX, y: hingeY))
            lid.addLine(to: CGPoint(x: rightX, y: hingeY))
            lid.addLine(to: CGPoint(x: rightX - topTaper, y: frontY))
            lid.addLine(to: CGPoint(x: leftX + topTaper, y: frontY))
            lid.closeSubpath()
            ctx.fill(lid, with: .linearGradient(
                Gradient(colors: [Color(red: 0.92, green: 0.91, blue: 0.89), Color(red: 0.98, green: 0.975, blue: 0.96)]),
                startPoint: CGPoint(x: cx, y: hingeY),
                endPoint: CGPoint(x: cx, y: frontY)
            ))
            ctx.stroke(lid, with: .color(Color.black.opacity(dark ? 0.35 : 0.16)), lineWidth: 0.9)

            // Recessed white document cushion pad inside lid
            if openHeight > 14 {
                var pad = Path()
                pad.move(to: CGPoint(x: leftX + 12, y: hingeY - 4))
                pad.addLine(to: CGPoint(x: rightX - 10, y: hingeY - 4))
                pad.addLine(to: CGPoint(x: rightX - topTaper - 8, y: frontY + 5))
                pad.addLine(to: CGPoint(x: leftX + topTaper + 10, y: frontY + 5))
                pad.closeSubpath()
                ctx.fill(pad, with: .color(Color.white.opacity(0.82)))
                ctx.stroke(pad, with: .color(Color.black.opacity(0.08)), lineWidth: 0.6)
            }
        } else {
            // Closed top ceramic-white lid flush over flatbed
            lid.move(to: CGPoint(x: leftX, y: hingeY))
            lid.addLine(to: CGPoint(x: rightX, y: hingeY))
            lid.addLine(to: CGPoint(x: rightX + 3, y: hingeY + closedDepth))
            lid.addLine(to: CGPoint(x: leftX - 3, y: hingeY + closedDepth))
            lid.closeSubpath()
            ctx.fill(lid, with: .linearGradient(
                Gradient(colors: [Color(red: 0.98, green: 0.975, blue: 0.965), Color(red: 0.895, green: 0.888, blue: 0.875)]),
                startPoint: CGPoint(x: cx, y: hingeY),
                endPoint: CGPoint(x: cx, y: hingeY + closedDepth)
            ))
            ctx.stroke(lid, with: .color(Color.black.opacity(dark ? 0.30 : 0.14)), lineWidth: 0.8)

            // Subtle HP industrial accent groove on closed lid
            var groove = Path()
            groove.move(to: CGPoint(x: leftX + 6, y: hingeY + closedDepth - 2))
            groove.addLine(to: CGPoint(x: rightX - 4, y: hingeY + closedDepth - 2))
            ctx.stroke(groove, with: .color(Color.black.opacity(0.09)), lineWidth: 0.7)
        }
    }

    private func drawOpticalScanBeam(ctx: GraphicsContext, cx: Double, cy: Double, progress: Double) {
        let minX = cx - 72.0
        let maxX = cx + 44.0
        let beamX = minX + progress * (maxX - minX)

        // Subtle luminous cyan optical glow leaking through the flatbed lid rim seam (just like a real HP scanner!)
        let seamTrailW = min(38.0, beamX - minX)
        if seamTrailW > 1 {
            let seamRect = CGRect(x: beamX - seamTrailW, y: cy + 1.5, width: seamTrailW, height: 4.5)
            ctx.fill(Path(roundedRect: seamRect, cornerRadius: 2), with: .linearGradient(
                Gradient(colors: [.clear, hpBlue.opacity(0.65), Color(red: 0.72, green: 0.96, blue: 1.0)]),
                startPoint: CGPoint(x: seamRect.minX, y: seamRect.midY),
                endPoint: CGPoint(x: seamRect.maxX, y: seamRect.midY)
            ))
            // Soft X-ray optical sweep wash across the lid surface
            let washRect = CGRect(x: beamX - seamTrailW * 0.85, y: cy - 16, width: seamTrailW * 0.85, height: 19)
            ctx.fill(Path(roundedRect: washRect, cornerRadius: 2), with: .linearGradient(
                Gradient(colors: [.clear, hpBlue.opacity(0.18), hpBlue.opacity(0.36)]),
                startPoint: CGPoint(x: washRect.minX, y: washRect.midY),
                endPoint: CGPoint(x: washRect.maxX, y: washRect.midY)
            ))
        }
        // Bright CIS optical sensor head line + seam halo
        let bar = CGRect(x: beamX - 1.4, y: cy - 16, width: 2.8, height: 22.5)
        ctx.fill(Path(roundedRect: bar, cornerRadius: 1.4), with: .color(hpBlue.opacity(0.90)))
        let hotspot = CGRect(x: beamX - 5.5, y: cy + 1.2, width: 11, height: 5.2)
        ctx.fill(Path(ellipseIn: hotspot), with: .color(Color(red: 0.75, green: 0.97, blue: 1.0).opacity(0.95)))
    }

    private func drawCopyTouchCue(ctx: GraphicsContext, cx: Double, cy: Double, pose: AlignmentPose) {
        let target = CGPoint(x: cx + 74, y: cy - 1 + pose.copyPress * 1.8)
        let entry = easeOutCubic(clamp((pose.cycleTime - 6.08) / 0.24, 0, 1))
        let exit = clamp((7.05 - pose.cycleTime) / 0.22, 0, 1)
        let alpha = min(entry, exit)
        guard alpha > 0.01 else { return }

        let lift = (1.0 - entry) * 14.0 + (1.0 - pose.copyPress) * 4.5
        let ringCenter = CGPoint(x: target.x, y: target.y - lift)
        let r = 8.5 - pose.copyPress * 1.8

        var c = ctx
        c.opacity = alpha
        c.fill(Path(ellipseIn: CGRect(x: ringCenter.x - r, y: ringCenter.y - r, width: r * 2, height: r * 2)),
               with: .color(hpBlue.opacity(0.18 + 0.22 * pose.copyPress)))
        c.stroke(Path(ellipseIn: CGRect(x: ringCenter.x - r, y: ringCenter.y - r, width: r * 2, height: r * 2)),
                 with: .color(hpBlue.opacity(0.88)), lineWidth: 1.4)
    }

    /// Renders an authentic miniature HP DeskJet 4900 Alignment Sheet:
    /// Printed side: Left/right jet-black margin registration blocks + top cyan/black header band +
    /// 3 rows of HP blue & black vertical calibration bar grids + bottom-right orientation arrow.
    /// Face-down side: Clean matte white A4 stock with subtle 10% translucent ghost of the blue/black blocks!
    private func drawAlignmentSheet(ctx: GraphicsContext, center: CGPoint, pose: AlignmentPose) {
        let baseW = 74.0
        let baseH = 52.0
        let w = max(4.0, baseW * pose.sheetScaleX)
        let h = max(10.0, baseH * pose.sheetScaleY)

        var sCtx = ctx
        sCtx.opacity = pose.sheetAlpha

        // Dynamic height-coupled drop shadow (separates & softens as sheet lifts!)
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
        // Warm A4 paper stock (front bright white; back slightly warmer matte)
        let paperFill = pose.sheetFaceDown
            ? Color(red: 0.965, green: 0.960, blue: 0.946)
            : Color(red: 0.996, green: 0.994, blue: 0.988)
        sCtx.fill(Path(roundedRect: rect, cornerRadius: 2.2), with: .color(paperFill))
        sCtx.stroke(Path(roundedRect: rect, cornerRadius: 2.2), with: .color(Color.black.opacity(0.22)), lineWidth: 0.7)

        // When sheet is nearly edge-on during 3D flip, show crisp paper thickness edge only
        guard w > 12 else { return }

        // Draw authentic HP DeskJet 4900 blue & black calibration pattern
        // (100% opaque on front face; subtle 11% paper bleed-through ghost when face-down!)
        var inkCtx = sCtx
        inkCtx.opacity = pose.sheetFaceDown ? 0.11 : 0.95

        let padX = w * 0.08
        let padY = h * 0.10
        let innerW = w - padX * 2
        let innerH = h - padY * 2

        // 1. Left & Right Margin Black Registration Anchor Columns (iconic HP optical scanner anchors)
        let regW = max(1.6, innerW * 0.045)
        for row in 0..<4 {
            let ry = rect.minY + padY + Double(row) * (innerH / 3.7)
            let rh = max(1.8, innerH * 0.13)
            inkCtx.fill(Path(CGRect(x: rect.minX + padX, y: ry, width: regW, height: rh)), with: .color(inkBlack))
            inkCtx.fill(Path(CGRect(x: rect.maxX - padX - regW, y: ry, width: regW, height: rh)), with: .color(inkBlack))
        }

        // 2. Top Calibration Header Strip (alternating HP Blue & Black reference bars)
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

        // 3. Core Calibration Matrix: 2 rows × 5 columns of HP Cyan/Blue & Black fine alignment blocks
        let rowY1 = topBarY + topBarH + innerH * 0.11
        let rowY2 = rowY1 + innerH * 0.25
        let blockH = max(2.4, innerH * 0.17)
        let colStep = contentW / 5.0
        for colIdx in 0..<5 {
            let bx = contentX + Double(colIdx) * colStep
            let bw = colStep * 0.74
            // Row 1: HP Cyan/Blue calibration squares with crisp inner vertical alignment hairline
            inkCtx.fill(Path(CGRect(x: bx, y: rowY1, width: bw, height: blockH)), with: .color(hpBlue.opacity(0.88)))
            inkCtx.fill(Path(CGRect(x: bx + bw * 0.42, y: rowY1, width: max(0.8, bw * 0.18), height: blockH)), with: .color(hpBlueDeep))
            // Row 2: Jet Black bi-directional alignment blocks
            inkCtx.fill(Path(CGRect(x: bx, y: rowY2, width: bw, height: blockH)), with: .color(inkBlack.opacity(0.90)))
            inkCtx.fill(Path(CGRect(x: bx + bw * 0.2, y: rowY2 + blockH * 0.44, width: bw * 0.6, height: max(0.7, blockH * 0.14))), with: .color(.white.opacity(0.85)))
        }

        // 4. Bottom Orientation Bar + Corner Alignment Arrow (tells user which corner docks!)
        let footY = rect.maxY - padY - max(1.8, innerH * 0.10)
        inkCtx.fill(Path(CGRect(x: contentX, y: footY, width: contentW * 0.62, height: max(1.3, innerH * 0.06))), with: .color(hpBlueDeep.opacity(0.72)))

        // Crisp directional corner triangle (visible faintly through back, plus a subtle corner crease cue when face-down!)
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

            // Smooth optical loupe position gliding between the 3 DPI specimen zones (with dwell holds!)
            let loupePos: Double = {
                let seg = t / 2.5
                let i = min(2, Int(seg))
                let local = seg - Double(i)
                // Hold 70% on current specimen, then glide cleanly with Hermite curve to next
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

                    // Tactile white paper specimen card
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 8),
                             with: .color(dark ? Color(red: 0.13, green: 0.16, blue: 0.21) : Color(red: 0.995, green: 0.992, blue: 0.985)))
                    ctx.stroke(Path(roundedRect: rect, cornerRadius: 8),
                               with: .color(focus > 0.4 ? accents[i].opacity(0.82) : (dark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))),
                               lineWidth: focus > 0.4 ? 1.4 : 0.8)

                    // Top color swatch strip showing DPI dot density visually!
                    let swatch = CGRect(x: rect.minX + 8, y: rect.minY + 10, width: rect.width - 16, height: 24)
                    ctx.fill(Path(roundedRect: swatch, cornerRadius: 4),
                             with: .color(dark ? Color.black.opacity(0.28) : Color(red: 0.94, green: 0.93, blue: 0.91)))

                    // Procedural halftone dot grid illustrating 300 / 600 / 1200 dpi density!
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

                    // Bottom specimen typography lines + crisp DPI stamp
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

                // Moving optical loupe ring gliding smoothly across the 3 specimen cards
                let loupeX = marginX + cardW * 0.5 + CGFloat(loupePos) * (cardW + gap)
                let loupeCenter = CGPoint(x: loupeX, y: cardY + 22)
                let lr: CGFloat = 15.5
                ctx.fill(Path(ellipseIn: CGRect(x: loupeCenter.x - lr, y: loupeCenter.y - lr, width: lr * 2, height: lr * 2)),
                         with: .color(accents[tier].opacity(0.10)))
                ctx.stroke(Path(ellipseIn: CGRect(x: loupeCenter.x - lr, y: loupeCenter.y - lr, width: lr * 2, height: lr * 2)),
                           with: .color(accents[tier].opacity(0.92)), lineWidth: 1.8)
            }

            // Top editorial label strip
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

            // Bottom detail caption inside stage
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
