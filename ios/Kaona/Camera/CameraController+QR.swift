import AVFoundation
import Foundation
import Vision

/// QR codes in the viewfinder, offered as a button rather than acted on.
///
/// Nothing opens by itself: a code is a link someone else chose, and pointing a
/// camera at a poster should not be enough to send the phone somewhere. The
/// button shows where it leads, and a tap opens it in the default browser.
///
/// Read with Vision from the viewfinder's own frames, not with the camera's
/// metadata output. That output was tried first and stopped the camera from
/// starting at all: with this app's session - photo output with ProRAW, frames
/// sized for the screen - `startRunning` failed with -11800 (underlying -12780)
/// and the viewfinder stayed black. Looking at four frames a second ourselves
/// costs a few milliseconds each and asks nothing of the session.
extension CameraController {

    /// Called with each viewfinder frame. Most are passed over.
    func searchForCode(in buffer: CVPixelBuffer) {
        guard SettingsStore.scanQRCodes, !isVideoMode else { return }
        codeFrameCounter &+= 1
        guard codeFrameCounter % 8 == 0 else { return }
        let start = codeLock.withLock { () -> Bool in
            if codeSearchBusy { return false }
            codeSearchBusy = true
            return true
        }
        guard start else { return }

        codeQueue.async { [weak self] in
            guard let self else { return }
            defer { self.codeLock.withLock { self.codeSearchBusy = false } }
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up)
            guard (try? handler.perform([request])) != nil,
                  let code = request.results?
                    .compactMap({ $0.payloadStringValue })
                    .first(where: { !$0.isEmpty })
            else { return }
            DispatchQueue.main.async { self.noteCode(code) }
        }
    }

    /// Main thread: shows the code, and hides it two seconds after it was last
    /// seen, so the button does not hang over the viewfinder once the camera
    /// has moved on.
    private func noteCode(_ code: String) {
        if detectedCode != code {
            detectedCode = code
            // Where it leads, not the whole link: the log is shared for
            // debugging, and a link can carry a token.
            let place = URL(string: code)?.host ?? "text, \(code.count) characters"
            Diagnostics.log("qr: code in view (\(place))")
        }
        codeExpiry?.cancel()
        let expiry = DispatchWorkItem { [weak self] in self?.detectedCode = nil }
        codeExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: expiry)
    }

    /// The link a code holds, if it holds one: with its scheme, or a bare
    /// "www.example.com" given https.
    static func link(in code: String) -> URL? {
        let text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme), url.host != nil {
            return url
        }
        if !text.contains(" "), text.contains("."), !text.contains("@"),
           let url = URL(string: "https://" + text), url.host != nil {
            return url
        }
        return nil
    }
}
