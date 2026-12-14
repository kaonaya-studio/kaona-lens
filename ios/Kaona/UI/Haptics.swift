import UIKit

/// Touch feedback for the controls that have no other confirmation.
///
/// A physical camera answers every input with a click. A glass one has to be told
/// to, and the places that need it are exactly the places where the eye is on the
/// subject rather than on the screen: the shutter, a lens change, a timer running
/// down.
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let selector = UISelectionFeedbackGenerator()

    /// Called before the gesture that will need it, so the Taptic engine is warm
    /// and the response lands immediately rather than a frame late.
    static func prepare() {
        light.prepare()
        medium.prepare()
        selector.prepare()
    }

    /// One notch on a dial. `UISelectionFeedbackGenerator` rather than an impact:
    /// it is the pattern iOS uses for pickers, and a thumb already knows what it
    /// means without being taught.
    static func detent() {
        selector.selectionChanged()
    }

    /// The notch that matters more than the others - here, zero compensation.
    static func homeDetent() {
        medium.impactOccurred(intensity: 0.55)
    }

    /// Light, as Kaona Kit asks for Kaona Lens's shutter (README, "La version
    /// native"): the shutter sound carries the moment, the tap only marks it.
    static func shutter() {
        light.impactOccurred(intensity: 1)
    }

    static func selection() {
        light.impactOccurred(intensity: 0.6)
    }

    static func tick() {
        light.impactOccurred(intensity: 0.4)
    }
}
