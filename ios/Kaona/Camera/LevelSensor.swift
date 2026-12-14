import Combine
import CoreMotion
import Foundation

/// Reads how far the phone is rolled off horizontal, for the level line.
///
/// Gravity rather than the gyroscope: a gyroscope integrates and drifts, whereas
/// the gravity vector is an absolute reference that cannot wander. `atan2` of its
/// x and y components is the roll angle directly, with no accumulated error.
final class LevelSensor: ObservableObject {

    /// Degrees off horizontal. Negative is anticlockwise.
    @Published private(set) var roll: Double = 0
    /// Within the tolerance a photographer would call straight.
    @Published private(set) var isLevel = false

    /// Which way up the phone is held, as the angle the controls turn by to stay
    /// upright: 0 in portrait, 90 on its left side, -90 on its right.
    ///
    /// From gravity rather than from `UIDevice.orientation`, which stops reporting
    /// anything but portrait as soon as the rotation lock is on - and a camera's
    /// controls should turn whether or not the home screen is allowed to.
    @Published private(set) var facing: Double = 0

    /// How fast the phone is turning, in radians per second.
    ///
    /// Deliberately not `@Published`: it is read at the instant a night shot
    /// begins, and publishing it would invalidate the interface twenty times a
    /// second to report a number nothing displays.
    ///
    /// The *steadiest* quarter of the last two seconds, and that is the third
    /// answer this property has given. It began as a running peak, which turned
    /// out to be measuring the tap on the shutter button. The upper quartile
    /// fixed the tap and left something subtler: a reading of 0.987 rad/s -
    /// fifty-six degrees a second - taken moments before a stack during which
    /// Vision measured the scene drifting past at four pixels a second. The phone
    /// was not shaking. It was being *aimed*.
    ///
    /// What has to be predicted is how still the hand will be over the next three
    /// seconds, while its owner is deliberately holding it still. The worst
    /// quarter of the two seconds before the shutter answers a different question
    /// - how bad did it just get while you were raising the phone - and answering
    /// it cost half the light of that exposure.
    ///
    /// Erring low is safe here in a way it was not before: the exposure ceiling
    /// can no longer exceed the frame period, so an over-optimistic reading buys
    /// a full duty cycle rather than an unbounded smear.
    var shake: Double { percentile(0.25) }

    /// The worst quarter, reported alongside so the two can be compared against
    /// the drift Vision measures. That comparison is what caught this.
    var shakePeak: Double { percentile(0.75) }

    private func percentile(_ fraction: Double) -> Double {
        let sorted = samples.sorted()
        guard !sorted.isEmpty else { return 0 }
        let index = Int((Double(sorted.count - 1) * fraction).rounded())
        return sorted[min(max(index, 0), sorted.count - 1)]
    }
    /// Two seconds at twenty a second.
    private var samples: [Double] = []
    private let sampleLimit = 40

    /// One degree either side. Tighter reads as never satisfied in the hand;
    /// looser lets visibly crooked horizons pass.
    private let tolerance: Double = 1.0

    private let motion = CMMotionManager()

    var isAvailable: Bool { motion.isDeviceMotionAvailable }

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }

        // Twenty a second, and only published when the angle has actually moved.
        //
        // This ran at thirty and assigned on every single reading, and every
        // assignment to an @Published is a SwiftUI invalidation on the main
        // thread - the same thread that draws each viewfinder frame. A phone
        // resting in a hand produces a continuous dribble of hundredth-of-a-degree
        // changes, so the level was quietly redrawing the interface thirty times a
        // second to report movement no one could see, while frames were dropped
        // for want of that time.
        motion.deviceMotionUpdateInterval = 1.0 / 20.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let gravity = data?.gravity else { return }

            if let rate = data?.rotationRate {
                let speed = (rate.x * rate.x + rate.y * rate.y + rate.z * rate.z).squareRoot()
                self.samples.append(speed)
                if self.samples.count > self.sampleLimit { self.samples.removeFirst() }
            }

            // Portrait: gravity points down the screen, so x against -y is roll.
            let degrees = atan2(gravity.x, -gravity.y) * 180 / .pi

            // With a margin either way, so a phone held near the diagonal does not
            // flip its controls back and forth. Lying flat says nothing about
            // which way up it is, so the last answer stands.
            if abs(gravity.z) < 0.8 {
                var next = self.facing
                if gravity.x > 0.75 { next = 90 }
                else if gravity.x < -0.75 { next = -90 }
                else if -gravity.y > 0.75 { next = 0 }
                if next != self.facing { self.facing = next }
            }

            // A fifth of a degree is finer than the line can draw at this size.
            if abs(degrees - self.roll) > 0.2 {
                self.roll = degrees
            }
            // Level against whichever edge is down, so the line goes green in
            // landscape too rather than reading ninety degrees off.
            let level = abs(degrees - self.facing) <= self.tolerance
            if level != self.isLevel {
                self.isLevel = level
            }
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
    }
}
