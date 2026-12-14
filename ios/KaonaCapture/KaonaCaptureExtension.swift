import ExtensionKit
import Foundation
import LockedCameraCapture
import SwiftUI

/// What the Camera Control opens when the phone is locked.
///
/// iOS only lets an app be chosen for the Camera Control - Settings, Camera,
/// Camera Control, Launch Camera - if it ships one of these. Without it the
/// button could only ever open Apple's camera, which is what it did.
///
/// With the phone unlocked, the button opens Lumière itself. Locked, the system
/// runs this instead, in a sealed process that cannot read the photo library or
/// the app's own files - so it does not try to be a second camera. It offers to
/// unlock and continue in the app, where the looks, the RAW pipeline and the
/// gallery are.
@main
struct KaonaCaptureExtension: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            LockedKaonaView(session: session)
        }
    }
}

struct LockedKaonaView: View {
    let session: LockedCameraCaptureSession
    @State private var opening = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(.white.opacity(0.85))
                Text("Kaona")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                Text("Unlock to shoot with your looks.")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.6))
                Button {
                    opening = true
                    Task {
                        let activity = NSUserActivity(activityType: NSUserActivityTypeLockedCameraCapture)
                        try? await session.openApplication(for: activity)
                        opening = false
                    }
                } label: {
                    Text(opening ? "Opening…" : "Open Kaona")
                        .font(.headline)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 12)
                        .background(.white, in: Capsule())
                        .foregroundStyle(.black)
                }
                .disabled(opening)
                .padding(.top, 8)
            }
        }
    }
}
