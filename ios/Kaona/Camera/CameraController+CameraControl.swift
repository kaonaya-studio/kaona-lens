import AVFoundation
import CoreLocation
import CoreImage
import QuartzCore
import UIKit

// MARK: - Camera Control

/// The button on the side of the phone, beyond the shutter press.
///
/// A light press opens an overlay above the button; sliding along it changes
/// whatever is chosen there. Zoom and exposure are Apple's own controls, which
/// already know each lens's range; look and intensity are this app's, since they
/// are what it is for. All of it works with the phone at the eye, without
/// reaching across the glass.
extension CameraController: AVCaptureSessionControlsDelegate {

    /// Replaces the app's own entries, and re-installs everything.
    func setCameraControls(_ controls: [AVCaptureControl]) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.extraCameraControls = controls
            guard let camera = self.device else { return }
            self.session.beginConfiguration()
            self.installCameraControls(for: camera)
            self.session.commitConfiguration()
        }
    }

    /// Inside a configuration block. Controls belong to the session, not to the
    /// device, so a rebuilt session for another lens would otherwise keep a zoom
    /// slider still bound to the camera that was closed.
    func installCameraControls(for camera: AVCaptureDevice) {
        guard session.supportsControls else { return }
        for control in session.controls { session.removeControl(control) }

        let zoom = AVCaptureSystemZoomSlider(device: camera) { [weak self, weak camera] _ in
            // Read back from the device rather than trusting the argument's
            // units: the interface counts from the main lens, the device from
            // its widest.
            guard let self, let camera else { return }
            let ui = camera.videoZoomFactor / max(self.zoomBase, 0.001)
            DispatchQueue.main.async { self.currentZoom = ui }
        }
        let bias = AVCaptureSystemExposureBiasSlider(device: camera) { [weak self] value in
            DispatchQueue.main.async { self?.onCameraControlBias?(value) }
        }

        var added = 0
        for control in [zoom, bias] + extraCameraControls where session.canAddControl(control) {
            session.addControl(control)
            added += 1
        }
        session.setControlsDelegate(self, queue: controlsQueue)
        Diagnostics.log("camera control: \(added) controls installed (room for \(session.maxControlsCount))")
    }

    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}
