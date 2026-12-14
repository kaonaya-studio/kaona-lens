import AppIntents
import SwiftUI
import WidgetKit

/// The Control Centre button, the round one you drag in from the gallery -
/// alongside the flashlight and the camera. It can also be bound to the Action
/// button or placed on the Lock Screen, since iOS treats all three the same way.
///
/// What it does is open the app. That limit is not laziness: Control Centre runs
/// this code in an extension with no camera access and no foreground, so nothing
/// can photograph from here. Leica's button behaves the same way for the same
/// reason. Firing the shutter automatically on arrival would need an App Group to
/// carry the request across the process boundary, which in turn needs an
/// entitlement the current wildcard provisioning profile does not grant.
@main
struct KaonaControlBundle: WidgetBundle {
    var body: some Widget {
        KaonaCaptureControl()
    }
}

struct KaonaCaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lucasmoreau.kaona.capture") {
            ControlWidgetButton(action: KaonaCaptureIntent()) {
                Label("Kaona", systemImage: "camera.aperture")
            }
        }
        .displayName("Kaona")
        .description("Open Kaona ready to shoot.")
    }
}
