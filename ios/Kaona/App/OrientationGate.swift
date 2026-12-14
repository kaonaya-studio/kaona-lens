import SwiftUI
import UIKit

/// Decides which way up the app is allowed to be, per mode.
///
/// The app was declared portrait-only, and for photography that was right: a
/// viewfinder calibrated against a fixed sensor rotation has no meaningful
/// landscape mode, and every layout in the photo screen assumes a tall window.
///
/// Video is the opposite. Nobody shoots widescreen footage holding the phone
/// upright, and both of the apps this one is measured against - Blackmagic and
/// Cinema P3 - are built landscape-first. Locking video to portrait means the
/// preview cannot show the shape being recorded, which was exactly the complaint.
///
/// So the restriction becomes conditional rather than absolute. The photo screen
/// keeps the guarantee it was written under; the video screen is let go.
final class OrientationGate {
    static let shared = OrientationGate()

    private(set) var mask: UIInterfaceOrientationMask = .portrait

    /// Opens or closes landscape, and asks the window to follow immediately.
    ///
    /// The request matters as much as the mask. Changing what is *allowed* does not
    /// move a window that is already settled, so leaving video mode while lying on
    /// your side would strand the photo screen in a landscape it was never laid out
    /// for.
    func allowLandscape(_ allow: Bool) {
        mask = allow ? [.portrait, .landscapeLeft, .landscapeRight] : .portrait

        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first
        else { return }

        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        if !allow {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { error in
                Diagnostics.log("orientation: could not return to portrait - \(error.localizedDescription)")
            }
        }
    }
}

/// UIKit is still the only place that answers the orientation question.
///
/// SwiftUI has no equivalent of `supportedInterfaceOrientationsFor`, so an app
/// delegate is attached for this one method rather than for any lifecycle work.
final class KaonaAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?)
        -> UIInterfaceOrientationMask {
        OrientationGate.shared.mask
    }
}
