import SwiftUI

/// Out-of-paper alert drawn over the live camera frame.
/// `pulse` runs 0...1 and is driven by the caller's timeline.
struct PaperEmptyAlert: View {
    var pulse: Double

    // Keep in sync with PaperEmptyOverlay in windows/ICTHubPrinter.Setup/PrintMonitorWindow.xaml.
    static let crimson = Color(red: 0.94, green: 0.16, blue: 0.22)       // #F02938 wash
    static let brightRed = Color(red: 1.0, green: 0.27, blue: 0.26)      // #FF4542 frame
    static let deepRed = Color(red: 0.55, green: 0.07, blue: 0.12)       // #8C1220 shadows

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

            // A single white warning glyph and plain text: no disc, gloss or halo.
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: Self.deepRed.opacity(0.6), radius: 6, y: 1)
                    .scaleEffect(1.0 + pulse * 0.05)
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
    }
}
