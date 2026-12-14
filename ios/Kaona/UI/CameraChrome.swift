import SwiftUI

/// The horizon line.
///
/// Takes the sensor as an `@ObservedObject` rather than reading it through the
/// view model. That is not a style choice: `LevelSensor` is a nested observable,
/// and SwiftUI only ever subscribes to the object it is handed - which is why the
/// line sat still while the sensor was reporting perfectly good angles. Scoping
/// the subscription here also means thirty updates a second redraw one thin line
/// instead of the whole screen.
struct LevelIndicator: View {
    @ObservedObject var sensor: LevelSensor

    var body: some View {
        if sensor.isAvailable {
            ZStack {
                // Fixed reference: where level actually is.
                marks(color: .white.opacity(0.28), thickness: 1)

                // The horizon as the phone currently holds it.
                marks(color: sensor.isLevel ? .yellow : .white.opacity(0.85),
                      thickness: sensor.isLevel ? 2 : 1)
                    .rotationEffect(.degrees(-sensor.roll))
                    .animation(.linear(duration: 0.06), value: sensor.roll)
            }
            .allowsHitTesting(false)
        }
    }

    /// Two arms with a gap between them, so the centre of the frame stays clear.
    private func marks(color: Color, thickness: CGFloat) -> some View {
        HStack(spacing: 46) {
            Rectangle().fill(color).frame(width: 58, height: thickness)
            Rectangle().fill(color).frame(width: 58, height: thickness)
        }
    }
}

/// Four corner brackets, the shape every camera has used for an AF box.
///
/// Corners rather than a closed rectangle: they mark the area without drawing a
/// line through the subject you are trying to look at.
struct FocusBracket: Shape {
    var arm: CGFloat = 15

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let a = min(arm, min(rect.width, rect.height) / 2)

        path.move(to: CGPoint(x: rect.minX, y: rect.minY + a))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + a, y: rect.minY))

        path.move(to: CGPoint(x: rect.maxX - a, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + a))

        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - a))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - a, y: rect.maxY))

        path.move(to: CGPoint(x: rect.minX + a, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - a))

        return path
    }
}

/// The exposure compensation scale, drawn as a ruler rather than a slider.
///
/// A slider says "somewhere between the ends". A ruler says "one third of a stop
/// under", which is the language exposure compensation is actually spoken in, and
/// it is why every camera that has this control draws it this way.
///
/// The range shown is deliberately narrower than the hardware allows. An iPhone
/// reports something like eight stops either way; a scale that wide makes the
/// third of a stop you actually want impossible to place with a thumb.
struct ExposureScale: View {
    @Binding var value: Float
    let hardwareRange: ClosedRange<Float>

    @State private var lastDetent: Float?

    private var range: ClosedRange<Float> {
        max(-2, hardwareRange.lowerBound)...min(2, hardwareRange.upperBound)
    }

    /// A third of a stop, the increment every camera with this control uses.
    private static let step: Float = 1.0 / 3.0

    /// Zero pulls harder than the other notches.
    ///
    /// Not a gimmick: neutral exposure is the value a photographer returns to far
    /// more often than any other, and on a scale two stops wide a thumb cannot
    /// place it reliably without help. Widening its catch to half a step means it
    /// is found rather than aimed at.
    private func snap(_ raw: Float) -> Float {
        if abs(raw) < Self.step * 0.5 { return 0 }
        return (raw / Self.step).rounded() * Self.step
    }

    /// Quarter-stop ticks, whole stops drawn taller and brighter.
    private var ticks: [Float] {
        let step: Float = 0.25
        var values: [Float] = []
        var v = range.lowerBound
        while v <= range.upperBound + 0.001 {
            values.append(v)
            v += step
        }
        return values
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let span = CGFloat(range.upperBound - range.lowerBound)
            let position = span > 0
                ? CGFloat(value - range.lowerBound) / span * width
                : width / 2

            ZStack(alignment: .topLeading) {
                VStack(spacing: 3) {
                    labels(width: width)
                    tickRow
                }

                // The red index. Taller than every tick so it reads at a glance.
                Rectangle()
                    .fill(.red)
                    .frame(width: 2, height: 16)
                    .position(x: position, y: 22)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard width > 0 else { return }
                        let ratio = min(max(drag.location.x / width, 0), 1)
                        let raw = range.lowerBound + Float(ratio) * Float(span)
                        let snapped = snap(raw)

                        // Fires on crossing a notch, not on every touch event, so
                        // the dial ticks the way a physical one does instead of
                        // buzzing continuously under a moving thumb.
                        if lastDetent == nil || abs(snapped - (lastDetent ?? 0)) > 0.001 {
                            abs(snapped) < 0.001 ? Haptics.homeDetent() : Haptics.detent()
                            lastDetent = snapped
                        }
                        value = snapped
                    }
                    .onEnded { _ in lastDetent = nil }
            )
        }
        .frame(height: 32)
        // Faded ends, so the scale dissolves into the chrome instead of stopping
        // against a hard edge.
        .mask(
            LinearGradient(stops: [
                .init(color: .clear, location: 0.00),
                .init(color: .black.opacity(0.25), location: 0.08),
                .init(color: .black, location: 0.30),
                .init(color: .black, location: 0.70),
                .init(color: .black.opacity(0.25), location: 0.92),
                .init(color: .clear, location: 1.00),
            ], startPoint: .leading, endPoint: .trailing)
        )
    }

    private func labels(width: CGFloat) -> some View {
        let span = CGFloat(range.upperBound - range.lowerBound)
        let whole = stride(from: ceil(range.lowerBound), through: range.upperBound, by: 1)
            .map { Float($0) }

        return ZStack(alignment: .leading) {
            ForEach(whole, id: \.self) { stop in
                Text(stop == 0 ? "0" : String(format: "%+.0f", stop))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 24)
                    .position(x: span > 0
                                ? CGFloat(stop - range.lowerBound) / span * width
                                : width / 2,
                              y: 6)
            }
        }
        .frame(height: 12)
    }

    private var tickRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(ticks.enumerated()), id: \.offset) { _, tick in
                let isWhole = abs(tick.rounded() - tick) < 0.01
                Rectangle()
                    .fill(.white.opacity(isWhole ? 0.65 : 0.30))
                    .frame(width: 1, height: isWhole ? 12 : 6)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 12)
    }
}

/// Thirds. Thin and dim on purpose - a grid you notice is a grid that competes
/// with the picture it is meant to help you arrange.
struct RuleOfThirdsGrid: View {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                for i in 1...2 {
                    let x = geo.size.width * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: geo.size.height))

                    let y = geo.size.height * CGFloat(i) / 3
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: geo.size.width, y: y))
                }
            }
            .stroke(.white.opacity(0.22), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
    }
}

/// A live RGB histogram.
///
/// Three channels rather than one luminance curve: a single curve hides the case
/// that matters most on a phone, where one channel clips well before the other two
/// and the result is a colour shift rather than a bright patch. Overlaid with
/// screen blending, so where all three agree the bar reads white.
///
/// Small and dim on purpose. It is a reference to glance at, not a thing to
/// compose around.
struct HistogramView: View {
    let data: HistogramData

    var body: some View {
        ZStack {
            channel(data.red, color: .red)
            channel(data.green, color: .green)
            channel(data.blue, color: .blue)
        }
        .frame(width: 96, height: 40)
        .padding(5)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 5))
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .stroke(.white.opacity(0.15), lineWidth: 0.5)
        )
        .allowsHitTesting(false)
    }

    private func channel(_ values: [Float], color: Color) -> some View {
        GeometryReader { geo in
            Path { path in
                guard values.count > 1 else { return }
                let step = geo.size.width / CGFloat(values.count - 1)
                path.move(to: CGPoint(x: 0, y: geo.size.height))
                for (index, value) in values.enumerated() {
                    let height = CGFloat(min(max(value, 0), 1)) * geo.size.height
                    path.addLine(to: CGPoint(x: CGFloat(index) * step,
                                             y: geo.size.height - height))
                }
                path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                path.closeSubpath()
            }
            .fill(color.opacity(0.55))
            .blendMode(.screen)
        }
    }
}
