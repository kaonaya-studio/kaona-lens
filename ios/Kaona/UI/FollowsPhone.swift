import SwiftUI

/// Turns a control to stay upright when the phone is turned.
///
/// The photo screen is laid out in portrait and stays that way - a viewfinder
/// whose layout jumps around as the phone turns is worse than one whose labels
/// turn in place. So, as in Apple's camera, the screen holds still and each
/// control rotates about its own centre to read the right way up.
///
/// Off in video mode, where the whole interface turns instead.
struct FollowsPhone: ViewModifier {
    @ObservedObject var sensor: LevelSensor
    let active: Bool

    func body(content: Content) -> some View {
        content
            // Against the phone's turn: turned clockwise (facing 90), the
            // screen's up has gone to the right, so a label must turn back
            // anticlockwise to read upright.
            .rotationEffect(.degrees(active ? -sensor.facing : 0))
            .animation(.spring(duration: 0.3), value: sensor.facing)
    }
}

extension View {
    func followsPhone(_ sensor: LevelSensor, active: Bool = true) -> some View {
        modifier(FollowsPhone(sensor: sensor, active: active))
    }
}
