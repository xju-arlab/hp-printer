import SwiftUI

/// Out-of-paper alert drawn over the live camera frame.
/// `pulse` and `ringExpand` both run 0...1 and are driven by the caller's timeline.
struct PaperEmptyAlert: View {
    var pulse: Double
    var ringExpand: Double

    // Keep in sync with PaperEmptyOverlay in windows/ICTHubPrinter.Setup/PrintMonitorWindow.xaml.
    static let crimson = Color(red: 0.94, green: 0.16, blue: 0.22)       // #F02938 wash
    static let brightRed = Color(red: 1.0, green: 0.27, blue: 0.26)      // #FF4542 frame
    static let badgeTop = Color(red: 1.0, green: 0.44, blue: 0.40)       // #FF7066
    static let badgeBottom = Color(red: 0.89, green: 0.15, blue: 0.24)   // #E3263D
    static let deepRed = Color(red: 0.55, green: 0.07, blue: 0.12)       // #8C1220

    var body: some View {
        ZStack {
            // Breathing crimson wash with a deeper red edge, so the video stays readable.
            Self.crimson.opacity(0.11 + pulse * 0.20)
            RadialGradient(
                colors: [
                    Color.clear,
                    Self.crimson.opacity(0.14 + pulse * 0.24),
                    Color(red: 0.45, green: 0.03, blue: 0.06).opacity(0.32 + pulse * 0.22),
                ],
                center: .center,
                startRadius: 34,
                endRadius: 195
            )
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Self.brightRed.opacity(0.45 + pulse * 0.50), lineWidth: 2.2)

            VStack(spacing: 12) {
                badge
                caption
            }
        }
    }

    private var badge: some View {
        ZStack {
            // Expanding sonar halo.
            Circle()
                .strokeBorder(Color.white.opacity((1.0 - ringExpand) * 0.6), lineWidth: 1.6)
                .frame(width: 58 + ringExpand * 40, height: 58 + ringExpand * 40)

            // Glossy alert-red medallion with a soft red glow instead of a dark disc.
            Circle()
                .fill(LinearGradient(colors: [Self.badgeTop, Self.badgeBottom], startPoint: .top, endPoint: .bottom))
                .frame(width: 60, height: 60)
                .overlay(
                    Circle()
                        .fill(LinearGradient(colors: [Color.white.opacity(0.32), Color.white.opacity(0)],
                                             startPoint: .top, endPoint: .center))
                        .padding(2)
                )
                .overlay(Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 1.5))
                .shadow(color: Self.badgeBottom.opacity(0.35 + pulse * 0.35), radius: 10 + pulse * 6)

            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 27, weight: .bold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Self.badgeBottom, Color.white)
                .offset(y: -1.5)
                .scaleEffect(1.0 + pulse * 0.06)
        }
        .frame(width: 88, height: 74)
    }

    // Plain text, no backing card; a soft deep-red shadow keeps it legible over the video.
    private var caption: some View {
        VStack(spacing: 3) {
            Text("缺纸")
                .font(.system(size: 16, weight: .bold))
                .tracking(2)
                .foregroundStyle(.white)
            Text("请补纸后继续")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
        }
        .shadow(color: Self.deepRed.opacity(0.75), radius: 3, y: 1)
        .shadow(color: Self.deepRed.opacity(0.45), radius: 8)
    }
}
