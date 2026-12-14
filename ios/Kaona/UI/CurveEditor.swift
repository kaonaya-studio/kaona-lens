import SwiftUI

/// A point curve you shape with a finger, as in Lightroom.
///
/// Drag a point to move it; touch the line anywhere else to add one there and
/// carry on dragging it; pull a point well off the top or bottom to remove it.
/// The two ends stay at the left and right edges - they are where black and white
/// go - but can be raised or lowered, which is how a faded black is made.
///
/// The line is drawn with the same function the LUT is baked from, so what the
/// curve shows is exactly what the photograph gets.
struct CurveEditor: View {
    @Binding var points: [LightroomPreset.Point]
    let colour: Color

    @State private var dragging: Int?
    @State private var removing = false

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                grid(size)

                // The curve, sampled across the width.
                Path { path in
                    let steps = 96
                    for i in 0...steps {
                        let x = Double(i) / Double(steps)
                        let y = LightroomPreset.evaluate(points, at: x)
                        let point = CGPoint(x: x * size.width, y: (1 - y) * size.height)
                        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }
                .stroke(colour, lineWidth: 2)

                ForEach(points.indices, id: \.self) { index in
                    Circle()
                        .fill(dragging == index ? colour : Color.black)
                        .overlay(Circle().stroke(colour, lineWidth: 2))
                        .frame(width: 14, height: 14)
                        .opacity(dragging == index && removing ? 0.3 : 1)
                        .position(position(of: points[index], in: size))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in drag(value, in: size) }
                    .onEnded { _ in endDrag() }
            )
        }
        .aspectRatio(1.7, contentMode: .fit)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func grid(_ size: CGSize) -> some View {
        Path { path in
            for i in 1..<4 {
                let x = size.width * CGFloat(i) / 4
                let y = size.height * CGFloat(i) / 4
                path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
            }
            path.move(to: CGPoint(x: 0, y: size.height))
            path.addLine(to: CGPoint(x: size.width, y: 0))
        }
        .stroke(Color.white.opacity(0.12), lineWidth: 1)
    }

    private func position(of point: LightroomPreset.Point, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x / 255 * size.width, y: (1 - point.y / 255) * size.height)
    }

    private func drag(_ value: DragGesture.Value, in size: CGSize) {
        if dragging == nil {
            // Grab the nearest point if the touch landed on one; otherwise add a
            // point on the curve where the finger is, and move that.
            let nearest = points.indices.min { a, b in
                distance(position(of: points[a], in: size), value.startLocation)
                    < distance(position(of: points[b], in: size), value.startLocation)
            }
            if let nearest,
               distance(position(of: points[nearest], in: size), value.startLocation) < 28 {
                dragging = nearest
            } else {
                let x = min(max(value.startLocation.x / size.width, 0), 1) * 255
                let y = LightroomPreset.evaluate(points, at: x / 255) * 255
                var added = points
                added.append(LightroomPreset.Point(x: x, y: y))
                added.sort { $0.x < $1.x }
                points = added
                dragging = added.firstIndex { $0.x == x }
            }
        }
        guard let index = dragging else { return }

        let isEnd = index == 0 || index == points.count - 1
        // Pulled well off the top or bottom: marked for removal, unless it is one of
        // the ends, which every curve needs.
        removing = !isEnd && (value.location.y < -30 || value.location.y > size.height + 30)

        var y = (1 - value.location.y / size.height) * 255
        y = min(max(y, 0), 255)
        var x = points[index].x
        if !isEnd {
            // Kept between its neighbours, so the curve stays a function.
            let low = points[index - 1].x + 2
            let high = points[index + 1].x - 2
            x = min(max(value.location.x / size.width * 255, low), high)
        }
        points[index] = LightroomPreset.Point(x: x, y: y)
    }

    private func endDrag() {
        if removing, let index = dragging, index > 0, index < points.count - 1 {
            points.remove(at: index)
        }
        dragging = nil
        removing = false
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}
