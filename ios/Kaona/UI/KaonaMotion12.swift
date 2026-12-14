import SwiftUI

/// The second wave of the suite's gestures (Kaona Kit 1.2.0), in SwiftUI with
/// the kit's durations and curves - kaona-os docs/kaona-studio/kit/README.md,
/// "Les briques 1.2.0 en natif" (copied in vendor/kaona-kit/1.3.0/README.md).
///
/// As in 1.0.0, each gesture sets its final state at once and the movement only
/// starts from the old look; each ends by itself, nothing runs at rest, and
/// with Reduce Motion on the result is simply shown.
extension KaonaMotion {
    /// flyTo: 600 ms.
    static let flyCurve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.45, y: 0),
                                           endControlPoint: UnitPoint(x: 0.35, y: 1))
    static let flyDuration = 0.6
    /// pill: 340 ms, with the kit's slight overshoot.
    static let pill = Animation.timingCurve(0.3, 1.25, 0.5, 1, duration: 0.34)
    /// hud: in 240 ms; it stays 1.3 s after the last change.
    static let hudIn = Animation.timingCurve(0.22, 0.8, 0.22, 1, duration: 0.24)
    static let hudOut = Animation.easeOut(duration: 0.2)
    static let hudStays: Duration = .milliseconds(1300)
}

/// The kit's colours, in Kaona Lens's own: the accent is the app's yellow
/// (`--kaona-like` defaults to the accent - Lucas, 27 Nov 2026), and the kit's
/// green for a confirmed action (`--kaona-yes`).
enum KaonaColor {
    static let accent = Color.yellow
    static let like = accent
    static let yes = Color(red: 0x34 / 255, green: 0xC7 / 255, blue: 0x59 / 255)
}

// MARK: - like

/// The heart, its ring and its six sparks, as one value the keyframes move.
private struct LikeBurst {
    var heart: CGFloat = 1
    var ring: CGFloat = 0.4
    var ringOpacity: Double = 0
    var spread: CGFloat = 0
    var sparkOpacity: Double = 0
}

/// The kit's `like` (Uppwind `s5·a3`, `s8·d1`) for a photograph's favourite:
/// the heart sets at once; when it is filled it presses down and springs back
/// (460 ms, 1 → 0.72 → 1.22 → 1), a ring opens (0.4 → 1.5) and six sparks leave
/// 60° apart, to 0.85 × the button's size (520 ms). Unliking only empties it.
///
/// The heart (the library's favourite) with `drop`; Lens's star takes it too,
/// silent (`symbol: "star"`, `sound: false`). `plays: false` gives a tap with
/// no movement, no sound and no tap, for a heart that first asks.
struct KaonaLikeButton: View {
    let isOn: Bool
    var size: CGFloat = 20
    var symbol = "heart"
    var sound = true
    var plays = true
    var label: LocalizedStringKey = "Favorite"
    let action: () -> Void
    /// Counts the likes, so the burst plays once per like and never at rest.
    @State private var likes = 0
    /// Counts the hand's likes, for the tap: with or without the movement, and
    /// never when a page brings a heart that is already full.
    @State private var taps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            if !isOn, plays {
                // Not counted with Reduce Motion: then nothing is replayed.
                if !reduceMotion { likes += 1 }
                taps += 1
                if sound { KaonaSounds.play(.drop) }
            }
            action()
        } label: {
            Image(systemName: isOn ? symbol + ".fill" : symbol)
                .foregroundStyle(isOn ? KaonaColor.like : .white)
                .frame(width: size * 1.6, height: size * 1.6)
                .keyframeAnimator(initialValue: LikeBurst(), trigger: likes) { content, burst in
                    content
                        .scaleEffect(burst.heart)
                        .background {
                            ZStack {
                                Circle()
                                    .stroke(KaonaColor.like, lineWidth: 1.5)
                                    .frame(width: size, height: size)
                                    .scaleEffect(burst.ring)
                                    .opacity(burst.ringOpacity)
                                ForEach(0..<6, id: \.self) { index in
                                    let angle = Double(index) * .pi / 3 - .pi / 2
                                    Circle()
                                        .fill(KaonaColor.like)
                                        .frame(width: 3.5, height: 3.5)
                                        .offset(x: cos(angle) * burst.spread * size * 0.85,
                                                y: sin(angle) * burst.spread * size * 0.85)
                                        .opacity(burst.sparkOpacity)
                                }
                            }
                        }
                } keyframes: { _ in
                    // 460 ms for the heart; 520 ms for the ring and the sparks.
                    KeyframeTrack(\.heart) {
                        MoveKeyframe(1)
                        CubicKeyframe(0.72, duration: 0.12)
                        CubicKeyframe(1.22, duration: 0.17)
                        CubicKeyframe(1, duration: 0.17)
                    }
                    KeyframeTrack(\.ring) {
                        MoveKeyframe(0.4)
                        LinearKeyframe(1.5, duration: 0.52, timingCurve: .easeOut)
                    }
                    KeyframeTrack(\.ringOpacity) {
                        MoveKeyframe(0.7)
                        LinearKeyframe(0, duration: 0.52, timingCurve: .easeOut)
                    }
                    KeyframeTrack(\.spread) {
                        MoveKeyframe(0.35)
                        LinearKeyframe(1, duration: 0.52, timingCurve: .easeOut)
                    }
                    KeyframeTrack(\.sparkOpacity) {
                        MoveKeyframe(1)
                        LinearKeyframe(1, duration: 0.2)
                        LinearKeyframe(0, duration: 0.32, timingCurve: .easeOut)
                    }
                }
        }
        // The light tap on each like, with or without the movement.
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - the star as a check

/// A five-pointed star in its frame, from the top point clockwise, so a trim
/// draws it as the check mark is drawn.
struct KaonaStarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.04)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * 0.45
        var path = Path()
        for index in 0..<10 {
            let radius = index.isMultiple(of: 2) ? outer : inner
            let angle = Double(index) * .pi / 5 - .pi / 2
            let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// The star with the kit's `check` (320 ms, `cubic-bezier(0.65, 0, 0.35, 1)`):
/// starred, its outline draws itself from the top point round, and it fills as
/// the line closes. Silent, with the light tap. Unstarring only empties it;
/// with Reduce Motion the full star is simply shown.
struct KaonaStarCheckButton: View {
    let isOn: Bool
    var size: CGFloat = 20
    let action: () -> Void
    @State private var drawn: CGFloat = 1
    @State private var taps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            if !isOn {
                taps += 1
                if !reduceMotion {
                    // Emptied first, then drawn on the next turn: set together,
                    // SwiftUI would merge the two and nothing would move.
                    drawn = 0
                    DispatchQueue.main.async {
                        withAnimation(KaonaMotion.check) { drawn = 1 }
                    }
                }
            }
            action()
        } label: {
            ZStack {
                KaonaStarShape()
                    .fill(KaonaColor.like)
                    .opacity(isOn ? Double(max(0, drawn - 0.6) / 0.4) : 0)
                KaonaStarShape()
                    .trim(from: 0, to: isOn ? drawn : 1)
                    .stroke(isOn ? KaonaColor.like : .white,
                            style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
            .frame(width: size * 0.95, height: size * 0.95)
            .frame(width: size * 1.6, height: size * 1.6)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        .accessibilityLabel(Text("Favorite"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Lens's star, with the gesture chosen in `StarGesture`; a debug build lets
/// the star's menu (a long press) switch between the two, to choose on the
/// phone, and ask the heart's question again.
struct KaonaStarButton: View {
    let isOn: Bool
    var onResetHeart: () -> Void = {}
    let action: () -> Void
    @State private var gesture = StarGesture.current

    var body: some View {
        Group {
            switch gesture {
            case .like: KaonaLikeButton(isOn: isOn, symbol: "star", sound: false, action: action)
            case .check: KaonaStarCheckButton(isOn: isOn, action: action)
            }
        }
        #if DEBUG
        .contextMenu {
            Button("like") { choose(.like) }
            Button("check") { choose(.check) }
            Button("reset heart") { onResetHeart() }
        }
        #endif
    }

    private func choose(_ chosen: StarGesture) {
        gesture = chosen
        StarGesture.current = chosen
    }
}

// MARK: - flyTo + bump

/// Where the photograph is on its way to the gallery button: how far along
/// (`t`, on the kit's curve), and the button's own jump once it lands.
struct GalleryFlight {
    var t: CGFloat = 1
    var opacity: Double = 1
    var bump: CGFloat = 1
}

extension View {
    /// The kit's `flyTo` (Uppwind `s2·m1`, `s11·b7`): the photograph leaves the
    /// viewfinder three times the button's size, flies a parabola - 30 points
    /// plus a quarter of the distance high, 120 at most - and shrinks to the
    /// button in 600 ms; on arrival the button jumps (`bump`, 420 ms,
    /// 1 → 1.2 → 0.96 → 1). Played once per `trigger`, after the capture, never
    /// during it. `start` is the viewfinder's middle, from the button.
    func galleryFlight(trigger: String?, from start: CGSize, enabled: Bool) -> some View {
        let distance = (start.width * start.width + start.height * start.height).squareRoot()
        let lift = min(120, 30 + 0.25 * distance)
        return keyframeAnimator(initialValue: GalleryFlight(), trigger: trigger) { content, flight in
            let t = flight.t
            content
                .scaleEffect((3 - 2 * t) * flight.bump)
                .offset(x: start.width * (1 - t),
                        y: start.height * (1 - t) - lift * 4 * t * (1 - t))
                .opacity(flight.opacity)
        } keyframes: { _ in
            // Disabled (Reduce Motion), every track stays where it rests.
            KeyframeTrack(\.t) {
                MoveKeyframe(enabled ? 0 : 1)
                LinearKeyframe(1, duration: KaonaMotion.flyDuration, timingCurve: KaonaMotion.flyCurve)
            }
            KeyframeTrack(\.opacity) {
                MoveKeyframe(enabled ? 0 : 1)
                LinearKeyframe(1, duration: 0.14)
            }
            KeyframeTrack(\.bump) {
                MoveKeyframe(1)
                LinearKeyframe(1, duration: KaonaMotion.flyDuration)
                LinearKeyframe(enabled ? 1.2 : 1, duration: 0.15, timingCurve: .easeOut)
                LinearKeyframe(enabled ? 0.96 : 1, duration: 0.14, timingCurve: .easeOut)
                LinearKeyframe(1, duration: 0.13, timingCurve: .easeOut)
            }
        }
    }
}

// MARK: - confirm

/// Where a Save or Export button is in the kit's `confirm` (Uppwind `s2·h3`,
/// `s4·d2`, `s6·c4`).
enum KaonaConfirmPhase: Equatable {
    case idle
    /// At work; with the share done so far when it is known, never made up.
    case working(Double?)
    case done
}

/// The kit's `confirm` around a button's label: while the work lasts a sheen
/// crosses it (1.1 s, the only thing that loops, and only then) and it fills
/// with the progress; done, it turns green and a check draws itself (320 ms);
/// a failure shakes it (420 ms: 0, -12, +10, -7, +4, 0). The sounds - `done`,
/// `error` - are played by whoever knows the outcome.
struct KaonaConfirmLabel<Label: View>: View {
    let phase: KaonaConfirmPhase
    /// Incremented on each failure.
    var failures = 0
    @ViewBuilder let label: () -> Label
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            label().opacity(phase == .done ? 0 : 1)
            if phase == .done {
                KaonaCheck(size: 18).foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 30)
        .background {
            ZStack(alignment: .leading) {
                Capsule().fill(phase == .done ? KaonaColor.yes : .white.opacity(0.12))
                if case let .working(fraction?) = phase {
                    Capsule()
                        .fill(KaonaColor.accent.opacity(0.35))
                        .scaleEffect(x: max(0.04, min(fraction, 1)), anchor: .leading)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: fraction)
                }
                if case .working = phase, !reduceMotion {
                    KaonaSheen()
                }
            }
            .clipShape(Capsule())
        }
        // Not replayed with Reduce Motion: the trigger does not move.
        .keyframeAnimator(initialValue: CGFloat(0), trigger: reduceMotion ? 0 : failures) { content, x in
            content.offset(x: x)
        } keyframes: { _ in
            KeyframeTrack {
                MoveKeyframe(0)
                LinearKeyframe(-12, duration: 0.07, timingCurve: .easeOut)
                LinearKeyframe(10, duration: 0.084, timingCurve: .easeOut)
                LinearKeyframe(-7, duration: 0.084, timingCurve: .easeOut)
                LinearKeyframe(4, duration: 0.084, timingCurve: .easeOut)
                LinearKeyframe(0, duration: 0.098, timingCurve: .easeOut)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(phase == .done ? .isSelected : [])
    }
}

/// The sheen that crosses a working button, 1.1 s, ease-in-out. It exists only
/// while the work does: removed, its animation goes with it.
private struct KaonaSheen: View {
    @State private var across = false

    var body: some View {
        GeometryReader { box in
            LinearGradient(colors: [.clear, .white.opacity(0.28), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: box.size.width * 0.5)
                .offset(x: across ? box.size.width : -box.size.width * 0.5)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { across = true }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - hud

/// What the HUD shows. Held outside the camera screen's state, so a finger on
/// a dial redraws the HUD and not the screen.
@MainActor
final class KaonaHUDCenter: ObservableObject {
    struct Shown: Equatable {
        var symbol: String
        /// 0...1 along the control's own range.
        var fraction: Double
        var text: String
    }

    @Published private(set) var shown: Shown?
    private var hide: Task<Void, Never>?

    /// Shows the HUD, or updates it; it goes 1.3 s after the last call.
    func show(symbol: String, fraction: Double, text: String) {
        shown = Shown(symbol: symbol, fraction: fraction.isFinite ? min(max(fraction, 0), 1) : 0, text: text)
        hide?.cancel()
        hide = Task { [weak self] in
            try? await Task.sleep(for: KaonaMotion.hudStays)
            guard !Task.isCancelled else { return }
            self?.shown = nil
        }
    }
}

/// The kit's `hud` (Uppwind `s6·b2`): the glass square with sixteen tiles, for
/// exposure, ISO and white balance while a dial moves. In 240 ms (scale
/// 0.94 → 1 and opacity), gone 1.3 s after the last change. Never in the way:
/// it takes no touches, and is hidden from VoiceOver - the dial itself reads
/// its value.
struct KaonaHUD: View {
    @ObservedObject var center: KaonaHUDCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let shown = center.shown {
                VStack(spacing: 7) {
                    Image(systemName: shown.symbol)
                        .font(.system(size: 24, weight: .medium))
                    Text(shown.text)
                        .font(.system(size: 11, weight: .semibold).monospaced())
                        .lineLimit(1)
                    HStack(spacing: 2) {
                        let lit = Int((shown.fraction * 16).rounded())
                        ForEach(0..<16, id: \.self) { index in
                            RoundedRectangle(cornerRadius: 1)
                                .fill(index < lit ? Color.white.opacity(0.94) : .white.opacity(0.2))
                                .frame(width: 3.5, height: 6)
                        }
                    }
                }
                .foregroundStyle(.white)
                .frame(width: 104, height: 96)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                .environment(\.colorScheme, .dark)
                .transition(reduceMotion ? .opacity
                            : .asymmetric(insertion: .scale(scale: 0.94).combined(with: .opacity)
                                            .animation(KaonaMotion.hudIn),
                                          removal: .opacity.animation(KaonaMotion.hudOut)))
            }
        }
        .animation(reduceMotion ? nil : KaonaMotion.hudOut, value: center.shown == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - pill

/// The kit's `pill` (Uppwind `s3·a3`, `s9·b5`) on the PHOTO / VIDEO switch: the
/// lit capsule slides from one to the other and stretches a little (340 ms).
///
/// Photo and video have each their own screen, and each its own switch, so the
/// switch that appears after a change starts its pill where the other one left
/// it; only the pill moves, never the screen.
struct KaonaModeSwitch: View {
    let isVideo: Bool
    let disabled: Bool
    let select: (Bool) -> Void
    @Namespace private var space
    /// The side the pill is drawn on, while it travels; nil at rest.
    @State private var lit: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The side the last switch on screen showed. Main thread only.
    nonisolated(unsafe) private static var lastShown: Bool?

    init(isVideo: Bool, disabled: Bool, select: @escaping (Bool) -> Void) {
        self.isVideo = isVideo
        self.disabled = disabled
        self.select = select
        // Drawn from the first frame where the other switch left it.
        let from = Self.lastShown
        _lit = State(initialValue: from != nil && from != isVideo ? from : nil)
    }

    var body: some View {
        let shown = lit ?? isVideo
        return HStack(spacing: 0) {
            ForEach([false, true], id: \.self) { video in
                Button {
                    select(video)
                } label: {
                    Text(video ? String(localized: "VIDEO") : String(localized: "PHOTO"))
                        .font(.system(size: 12, weight: .bold).monospaced())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background {
                            if shown == video {
                                Capsule()
                                    .fill(.white.opacity(0.9))
                                    .matchedGeometryEffect(id: "pill", in: space)
                            }
                        }
                        .foregroundStyle(shown == video ? .black : .white.opacity(0.6))
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .accessibilityAddTraits(isVideo == video ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.white.opacity(0.10), in: Capsule())
        // When this same switch stays on screen, only its pill moves.
        .animation(reduceMotion ? nil : KaonaMotion.pill, value: isVideo)
        .onAppear {
            Self.lastShown = isVideo
            guard lit != nil else { return }
            if reduceMotion {
                lit = nil
            } else {
                DispatchQueue.main.async {
                    withAnimation(KaonaMotion.pill) { lit = nil }
                }
            }
        }
        .onChange(of: isVideo) { _, now in
            Self.lastShown = now
        }
    }
}
