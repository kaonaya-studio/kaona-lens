import SwiftUI

/// The gestures of the Kaona suite (Kaona Kit 1.0.0), in SwiftUI with the
/// kit's durations and curves - kaona-os docs/kaona-studio/kit/README.md,
/// "La version native". Each one ends by itself: nothing runs at rest, and with
/// Reduce Motion on the result is simply shown.
enum KaonaMotion {
    /// swap: the old text leaves in 336 ms, the new one arrives in 420 ms, 60 ms later.
    static let swapOut = Animation.timingCurve(0.22, 0.8, 0.22, 1, duration: 0.336)
    static let swapIn = Animation.timingCurve(0.22, 0.8, 0.22, 1, duration: 0.42).delay(0.06)
    /// check: the stroke drawn from end to end.
    static let check = Animation.timingCurve(0.65, 0, 0.35, 1, duration: 0.32)
    /// ring: a graduation that lights up, with the kit's slight overshoot.
    static let tick = Animation.timingCurve(0.3, 1.5, 0.5, 1, duration: 0.18)
}

// MARK: - swap

private struct SwapState: ViewModifier {
    let blur: CGFloat
    let rise: CGFloat

    func body(content: Content) -> some View {
        content.blur(radius: blur).offset(y: rise)
    }
}

extension AnyTransition {
    /// The kit's `swap` (Uppwind `s1·d2`): the old text blurs and rises 0.45 em,
    /// the new one comes out of the blur from 0.45 em lower. `em` is the font size.
    ///
    /// Scaled to the text, for a small label: the kit's 6 px blur is for the
    /// web's titles, and on Lens's 11 pt look name it spread far past the
    /// letters - a grey smudge seen rising to the top of the screen (Lucas,
    /// 30 Nov 2026). So the blur is 0.2 em (about 2 pt there), and the old
    /// name is gone in 180 ms, before its blur can be seen travelling.
    static func kaonaSwap(em: CGFloat) -> AnyTransition {
        let rest = SwapState(blur: 0, rise: 0)
        let blur = 0.2 * em
        return .asymmetric(
            insertion: AnyTransition.modifier(active: SwapState(blur: blur, rise: 0.45 * em), identity: rest)
                .combined(with: .opacity)
                .animation(KaonaMotion.swapIn),
            removal: AnyTransition.modifier(active: SwapState(blur: blur, rise: -0.45 * em), identity: rest)
                .animation(KaonaMotion.swapOut)
                .combined(with: AnyTransition.opacity.animation(.easeOut(duration: 0.18))))
    }
}

// MARK: - check

/// The kit's check mark: the path M5.5 12.5 L9.7 16.7 L18.5 7.3 in a square of
/// 24. Never the character U+2713.
private struct CheckPath: Shape {
    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 24
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 5.5 * k, y: rect.minY + 12.5 * k))
        path.addLine(to: CGPoint(x: rect.minX + 9.7 * k, y: rect.minY + 16.7 * k))
        path.addLine(to: CGPoint(x: rect.minX + 18.5 * k, y: rect.minY + 7.3 * k))
        return path
    }
}

/// A check mark that draws itself when it appears (320 ms).
struct KaonaCheck: View {
    var size: CGFloat = 18
    @State private var drawn: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CheckPath()
            .trim(from: 0, to: drawn)
            .stroke(style: StrokeStyle(lineWidth: 2.4 * size / 24, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .onAppear {
                if reduceMotion {
                    drawn = 1
                } else {
                    withAnimation(KaonaMotion.check) { drawn = 1 }
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - ring

/// The kit's ring of graduations (Uppwind `s4·a5`), as a progress: one more
/// graduation lights up - and lengthens from the outer edge - as the work goes on.
struct KaonaRing: View {
    let fraction: Double
    var size: CGFloat = 22
    var ticks = 30
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let lit = Int((min(max(fraction, 0), 1) * Double(ticks)).rounded(.down))
        ZStack {
            ForEach(0..<ticks, id: \.self) { index in
                Capsule()
                    .fill(index < lit ? Color.yellow : Color.white.opacity(0.22))
                    .frame(width: max(1.2, size / 18), height: size * 0.2)
                    .scaleEffect(x: 1, y: index < lit ? 1.55 : 1, anchor: .top)
                    .frame(width: size, height: size, alignment: .top)
                    .rotationEffect(.degrees(Double(index) * 360 / Double(ticks)))
            }
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : KaonaMotion.tick, value: lit)
        .accessibilityHidden(true)
    }
}

// The photograph that flies to the gallery: KaonaMotion12.swift (flyTo, 1.2.0).
