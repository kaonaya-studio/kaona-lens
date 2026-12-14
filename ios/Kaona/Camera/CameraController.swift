import AVFoundation
import CoreLocation
import CoreImage
import QuartzCore
import UIKit

/// What the gallery should know about a finished clip.
struct ClipInfo {
    var kind: String
    /// The real-time recording a slow motion was made from, kept for re-timing.
    var source: URL? = nil
    var plan: ClipPlan? = nil
    var sourceRate: Double? = nil
}

/// How a clip's time relates to the time it was filmed in.
enum VideoSpeed: String, CaseIterable {
    /// One second filmed, one second played.
    case normal = "1×"
    /// Filmed at 120 or 240 frames a second and played at thirty: four or eight
    /// times slower, baked into the file so it plays slowed everywhere.
    case slowMotion = "SLO-MO"
    /// One frame every so often, played at thirty a second.
    case timeLapse = "TIME-LAPSE"
}

/// Owns the capture session: live frames for the preview, ProRAW for the stills.
///
/// Two outputs run off one input. `AVCaptureVideoDataOutput` feeds the Metal
/// preview so the look is visible before the shutter; `AVCapturePhotoOutput`
/// delivers a DNG that `RenderPipeline.developNeutral` turns into the real base.
final class CameraController: NSObject, ObservableObject {

    enum Status: Equatable {
        case idle
        case denied
        case unavailable(String)
        case running
    }

    /// What the shutter will actually produce, surfaced so the UI can be honest
    /// about it rather than promising RAW on hardware that has none.
    enum CaptureFormat: Equatable {
        case appleProRAW
        case bayerRAW
        case processed

        var label: String {
            switch self {
            case .appleProRAW: return "ProRAW"
            case .bayerRAW: return "RAW"
            case .processed: return "HEIF"
            }
        }
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var captureFormat: CaptureFormat = .processed
    @Published var isCapturing = false
    /// Surfaced through the view model rather than left to rot. Three code paths
    /// write here - session setup, device locking, capture - and for a long time
    /// nothing read it, so every one of those failures was silent.
    @Published var lastError: String?

    func clearError() { lastError = nil }

    /// ISO / shutter bounds of the active format, for the manual sliders.
    /// Megapixels the sensor can deliver at full size, 0 while unknown. Drives
    /// the resolution toggle's label and whether it is offered at all.
    @Published private(set) var maxResolutionMP: Int = 0

    /// Lens buttons, expressed the way a photographer reads them: 0.5x, 1x, 2x, 5x.
    /// Built from what the hardware actually reports, never hard-coded.
    @Published private(set) var availableZooms: [CGFloat] = [1.0]
    @Published var currentZoom: CGFloat = 1.0
    /// The furthest the hardware will go, in the same multipliers the buttons use.
    /// Beyond the telephoto this is digital, which is why it is reachable only by
    /// pinching - a button promising 25x would imply an optic that is not there.
    @Published private(set) var maxZoom: CGFloat = 1.0

    /// Whether the open device can measure depth at all, so the bokeh control can
    /// be greyed out rather than silently doing nothing.
    @Published private(set) var hasDepth = false

    /// Which way the camera is pointing. The front one is a different device with
    /// different lenses, a different resolution and its own depth sensor, so almost
    /// everything published here changes when this does.
    @Published private(set) var position: AVCaptureDevice.Position = .back

    /// What the hardware will do with the flash, empty when it has none.
    @Published private(set) var flashModes: [AVCaptureDevice.FlashMode] = []
    /// Touched on the main thread, read on `sessionQueue` when building settings.
    @Published var flashMode: AVCaptureDevice.FlashMode = .off

    /// What the hardware will accept as exposure compensation, in stops.
    @Published private(set) var exposureBiasRange: ClosedRange<Float> = -2...2

    @Published var histogram: HistogramData?

    /// How far a stacked exposure has got, 0...1. Zero when none is running.
    @Published var longExposureProgress: Double = 0

    @Published private(set) var isoRange: ClosedRange<Float> = 50...800
    @Published private(set) var shutterRange: ClosedRange<Double> = (1.0 / 4000)...(1.0 / 4)

    /// Zebras are a viewfinder aid, so the flag lives here rather than in the
    /// render settings - putting it there would risk baking stripes into a file.
    var showsZebras = false
    var showsPeaking = false
    var showsHistogram = false

    /// Frames since the histogram was last computed. It needs a GPU-to-CPU
    /// readback, which stalls the video queue, so it runs a few times a second
    /// rather than thirty - a distribution does not change meaningfully in 200 ms.
    var framesSinceHistogram = 0

    /// Mean luminance of the most recent viewfinder frame, sampled cheaply.
    ///
    /// Exists to make the preview/still gap measurable. The viewfinder shows frames
    /// the ISP has already tone-mapped; the still is developed from raw with that
    /// boost switched off. Comparing the two means says, in one number, how far
    /// apart the thing you judged and the thing you got actually are.
    var lastPreviewMean: Float = 0
    var lastPreviewSpread: Float = 0

    /// A recent viewfinder frame, kept so the look picker can show each look on the
    /// scene actually in front of the camera rather than on a stock swatch.
    ///
    /// The `CIImage` retains its pixel buffer, so holding one costs a single frame
    /// out of the pool and stays valid however long it is kept.
    /// The source the look cards are drawn from: a detached, neutral, tiny frame.
    ///
    /// Written on the video queue and read on the queue that renders the cards, so
    /// it is guarded rather than merely `private(set)`.
    let lookCardLock = NSLock()
    var _lookCardFrame: CIImage?
    var lastPreviewFrame: CIImage? {
        get { lookCardLock.withLock { _lookCardFrame } }
        set { lookCardLock.withLock { _lookCardFrame = newValue } }
    }

    /// Set by the look picker while it is on screen. Nothing is held when it is not.
    var wantsLookCards = false {
        didSet {
            // Fill on the next frame rather than after twelve: opening the picker
            // onto eight blank squares for the best part of a second reads as the
            // app hesitating.
            if wantsLookCards { framesSinceLookCard = .max - 1 } else { lastPreviewFrame = nil }
        }
    }
    var framesSinceLookCard = 0
    var framesSincePreviewMean = 0
    var warnedAboutPreviewSpread = false
    /// Set from the main thread, acted on when the next frame arrives, so the clip
    /// begins on a real frame with a real timestamp rather than on a guess.
    var wantsRecordingStart = false
    /// Read and written only on the video queue, so the published copy is touched
    /// twice a second rather than thirty times.
    var recordedSecondsShadow: Double = 0

    /// Effective viewfinder rate, reported once every few seconds.
    ///
    /// The pipeline runs on every frame - grain kernel, two halation blurs, lens
    /// character, vignette - and whether that keeps up is not something to reason
    /// about from the code. A number costs two timestamps.
    var frameRateWindowStart: CFTimeInterval = 0
    var framesInWindow = 0

    /// Forces the rendered path even on hardware that can shoot RAW. Some frames
    /// are not worth a 70 MB DNG, and that is the photographer's call, not mine.
    @Published var prefersProcessed = false

    /// Set by the preview view. Called on the video queue, not the main thread.
    var onPreviewFrame: ((CIImage) -> Void)?
    /// Called on the main thread with everything the shutter produced.
    var onStillCaptured: ((StillResult) -> Void)?

    let session = AVCaptureSession()
    let sessionQueue = DispatchQueue(label: "com.lucasmoreau.kaona.session")
    /// Merging and developing a stack, which must not happen on `sessionQueue`.
    ///
    /// That queue is what AVCaptureSession is configured and driven from. A stacked
    /// still merges tens of 24-megapixel frames and then runs the whole colour
    /// pipeline over the result, which is seconds of work; doing it there blocks
    /// every subsequent lens change, exposure lock and session rebuild behind it,
    /// including the rebuild that restores the camera afterwards.
    let stackQueue = DispatchQueue(label: "com.lucasmoreau.kaona.stack",
                                           qos: .userInitiated)
    let videoQueue = DispatchQueue(label: "com.lucasmoreau.kaona.video",
                                          qos: .userInitiated)

    let videoOutput = AVCaptureVideoDataOutput()
    let audioOutput = AVCaptureAudioDataOutput()
    lazy var recorder = VideoRecorder(context: pipeline.ciContext,
                                              colorSpace: RenderPipeline.workingColorSpace)

    /// Whether the app is in video mode. Recording is a separate question.
    @Published private(set) var isVideoMode = false

    /// Rebuilds the session, because the microphone is attached only for video and
    /// inputs cannot be added to a running session without reconfiguring it.
    func setVideoMode(_ on: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, self.isVideoMode != on else { return }
            DispatchQueue.main.async {
                self.isVideoMode = on
                OrientationGate.shared.allowLandscape(on)
            }
            self.isVideoMode = on
            Diagnostics.log("mode: video " + (on ? "on" : "off"))
            self.rebuildSession()
            self.applyStabilisation()
        }
    }
    /// What the photographer chose, rather than what video mode assumes.
    ///
    /// Cinematic modes crop in and add latency, and there are shots that want
    /// neither - anything on a tripod, or a whip pan that a stabiliser fights.
    /// Blackmagic and Cinema P3 both expose this and both default it on.
    @Published var stabilisation: AVCaptureVideoStabilizationMode = .cinematicExtended {
        didSet {
            guard oldValue != stabilisation else { return }
            sessionQueue.async { [weak self] in self?.applyStabilisation() }
        }
    }

    /// Which stabilisation modes this format will actually accept.
    var availableStabilisation: [AVCaptureVideoStabilizationMode] {
        let all: [AVCaptureVideoStabilizationMode] = [.off, .standard, .cinematic, .cinematicExtended]
        guard let format = device?.activeFormat else { return [.off] }
        return all.filter { $0 == .off || format.isVideoStabilizationModeSupported($0) }
    }

    /// 24 for film cadence, 30 for everything else, 60 and 120 for slow motion.
    /// Changing it reselects the format, since not every format offers every rate.
    @Published var videoFrameRate: Int = 30
    /// Height in lines: 1080 or 2160.
    @Published var videoHeight: Int = 2160
    /// What this device will actually give at the chosen height, discovered rather
    /// than assumed - 4K120 does not exist on most formats and asking for it
    /// silently gets something else.
    @Published private(set) var availableFrameRates: [Int] = [24, 30]
    @Published var isRecording = false
    @Published var recordedSeconds: Double = 0
    /// Handed the finished clip's file URL.
    /// A finished clip, and what the gallery should know about it.
    var onClipRecorded: ((URL, ClipInfo) -> Void)?
    let photoOutput = AVCapturePhotoOutput()
    var device: AVCaptureDevice?

    let pipeline: RenderPipeline
    var settingsProvider: () -> RenderPipeline.Settings

    /// Full-size stills instead of the 12 MP ProRAW default. Touched only on
    /// `sessionQueue`, which is also where `makePhotoSettings` reads it.
    /// The `videoZoomFactor` that corresponds to "1x". On a virtual device the
    /// ultra-wide sits at factor 1.0, so the main camera starts higher up - 2.0 on
    /// a triple camera. Every UI multiplier is scaled through this.
    var zoomBase: CGFloat = 1.0

    /// Whether this device has an ultra-wide to make a macro with.
    @Published private(set) var macroAvailable = false
    /// Forced macro: the ultra-wide, locked, cropped to a 1x framing.
    @Published private(set) var isMacro = false
    /// Computed while attaching, handed to the main thread once configured.
    var availableZoomsSnapshot: [CGFloat] = [1.0]

    /// Touched only on `videoQueue`, which is where frames arrive.
    var activeAccumulator: LongExposureAccumulator?
    var longExposureStart: CFTimeInterval = 0
    /// The photographer's own exposure compensation, put back when night mode ends.
    var savedBias: Float = 0
    /// The per-frame exposure ceiling before night mode imposed one.
    var savedMaxExposureDuration: CMTime?
    /// The frame pacing before night mode changed it.
    var savedMinFrameDuration: CMTime?
    var savedMaxFrameDuration: CMTime?
    var longExposureDuration: Double = 0

    var wantsMaxResolution = false
    /// The exposure the photographer set by hand, nil in auto. Kept here rather
    /// than only sent to the device, so a session rebuilt for another lens or a
    /// flip of camera comes back in manual instead of quietly metering again.
    var manualTarget: (iso: Float, seconds: Double)?
    var defaultPhotoDimensions = CMVideoDimensions(width: 0, height: 0)
    var maxPhotoDimensions = CMVideoDimensions(width: 0, height: 0)

    /// Delegates are retained per capture; `AVCapturePhotoOutput` does not keep them.
    var inFlight: [Int64: PhotoCaptureDelegate] = [:]
    /// Bracket collectors, kept alive for the length of their capture.
    var stacking: [Int64: StackedStillCollector] = [:]
    /// Forces the bare wide angle open, which is the only device here that
    /// accepts a commanded exposure.
    var forcesWideAngle = false
    /// Macro: the bare ultra-wide, cropped to a 1x framing.
    var forcesUltraWide = false
    var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    /// The app's own Camera Control entries - look and intensity - which the
    /// view model builds, since it owns what they control.
    var extraCameraControls: [AVCaptureControl] = []
    let controlsQueue = DispatchQueue(label: "com.lucasmoreau.kaona.controls")
    /// Told when the Camera Control moves the exposure, so the on-screen scale
    /// follows what the button did.
    var onCameraControlBias: ((Float) -> Void)?
    var rotationObservation: NSKeyValueObservation?
    /// The first bracketed frame's metadata, which stands for the whole stack.
    var stackMetadata: [String: Any] = [:]
    var stackLocation: CLLocation?

    /// Asked at the moment of the press. Set by the view model, which owns the
    /// location manager; nil when nobody has asked for positions at all.
    var locationProvider: (() -> CLLocation?)?

    init(pipeline: RenderPipeline, settingsProvider: @escaping () -> RenderPipeline.Settings) {
        self.pipeline = pipeline
        self.settingsProvider = settingsProvider
        super.init()
    }

    // MARK: - Lifecycle

    func start() {
        #if DEBUG
        // No camera to ask for: the Simulator would only put up the request.
        if Demo.isOn {
            configureAndRun()
            return
        }
        #endif
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.configureAndRun()
                } else {
                    DispatchQueue.main.async { self.status = .denied }
                }
            }
        default:
            status = .denied
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    /// How focus behaves: Auto keeps refocusing - a tap moves where it looks,
    /// and once the scene changes it goes back to the whole frame, as Apple's
    /// camera does - while Lock focuses where tapped and stays there.
    enum FocusMode: String { case auto, lock }
    @Published var focusMode = FocusMode(rawValue: UserDefaults.standard.string(forKey: "kaona.focusMode") ?? "")
        ?? .auto {
        didSet {
            UserDefaults.standard.set(focusMode.rawValue, forKey: "kaona.focusMode")
            Diagnostics.log("focus: \(focusMode.rawValue)")
            if focusMode == .auto { resetFocusToCentre() }
        }
    }

    /// Normal, slow motion or time-lapse.
    @Published var videoSpeed: VideoSpeed = .normal
    /// Seconds between the frames a time-lapse keeps.
    @Published var timeLapseInterval: Double = SettingsStore.timeLapseInterval {
        didSet { UserDefaults.standard.set(timeLapseInterval, forKey: SettingsStore.timeLapseKey) }
    }
    /// How many times slower slow motion plays.
    @Published var slowFactor: Int = SettingsStore.slowFactor
    /// Normal speed for a moment at each end of a slow-motion clip.
    @Published var slowRamp: Bool = SettingsStore.slowRamp {
        didSet { UserDefaults.standard.set(slowRamp, forKey: SettingsStore.slowRampKey) }
    }
    /// The viewfinder's adaptive base, followed smoothly as the scene changes.
    var liveAdaptive: AdaptiveCorrection?
    var framesSinceAdaptive = 0
    /// Set while a night or long exposure is armed: the viewfinder is lifted
    /// as the stacked photograph will be, so what it shows is what comes out.
    var previewsNightLift = false
    /// The lift the viewfinder shows, eased towards the scene's as it changes.
    var previewLift: Float = 1
    var framesSinceLift = 0
    /// A slow-motion clip being slowed after the take.
    @Published var isRenderingSlowMotion = false
    /// Frames that reached the recorder during the take, to compare with the
    /// rate asked for.
    var framesDuringTake = 0
    /// Where the clip's own clock starts, and the time-lapse's bookkeeping.
    var speedOrigin: CMTime?
    var lastKeptTime: CMTime?
    var keptFrames = 0
    /// Counts arriving frames, to show a high frame rate at a viewable one.
    var arrivingFrames = 0
    /// What the frame rate was before slow motion raised it.
    var frameRateBeforeSlowMotion = 30

    /// The QR code in view, or nil once it has been out of view for a moment.
    @Published var detectedCode: String?
    var codeExpiry: DispatchWorkItem?
    /// QR detection runs on one viewfinder frame in eight, one at a time.
    var codeFrameCounter = 0
    var codeSearchBusy = false
    let codeLock = NSLock()
    let codeQueue = DispatchQueue(label: "com.lucasmoreau.kaona.qr", qos: .utility)

    var observingSession = false

    /// Whether the camera should be off because the gallery or the editor is up.
    private var wantsPause = false

    /// Turns the camera off while something covers the viewfinder.
    ///
    /// The session kept running behind the gallery and the editor - sensor,
    /// image processor and the whole grading pipeline, thirty times a second, for
    /// a picture nobody could see. The log showed the phone HOT throughout an
    /// editing session, which is exactly when the editor needs the GPU.
    ///
    /// It waits for any photograph still being taken, so opening the gallery
    /// straight after the shutter does not lose the frame.
    func setPaused(_ paused: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.wantsPause = paused
            if paused {
                self.pauseWhenIdle()
            } else if !self.session.isRunning, self.device != nil {
                self.session.startRunning()
                Diagnostics.log("camera: resumed")
            }
        }
    }

    private func pauseWhenIdle() {
        guard wantsPause, session.isRunning else { return }
        if !inFlight.isEmpty || isRecording || isCapturing || activeAccumulator != nil {
            sessionQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.pauseWhenIdle()
            }
            return
        }
        session.stopRunning()
        Diagnostics.log("camera: paused while the gallery or the editor is open")
    }

    func configureAndRun() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.device == nil {
                do {
                    try self.configureSession()
                } catch {
                    #if DEBUG
                    if Demo.isOn, let frame = Demo.frame() {
                        self.startDemo(with: frame)
                        return
                    }
                    #endif
                    let message = error.localizedDescription
                    DispatchQueue.main.async { self.status = .unavailable(message) }
                    return
                }
            }
            self.observeSessionOnce()
            if !self.session.isRunning { self.session.startRunning() }
            Diagnostics.log("camera: session running=\(self.session.isRunning), "
                            + "interrupted=\(self.session.isInterrupted), "
                            + "outputs=\(self.session.outputs.map { String(describing: type(of: $0)) })")
            DispatchQueue.main.async { self.status = .running }
        }
    }

    /// Says when the session stops or cannot start, and why.
    ///
    /// A session that is interrupted or fails sends nothing to the frame
    /// callback, so the viewfinder simply goes black and the log stays silent -
    /// which is exactly what happened, with nothing to say which of a dozen
    /// reasons it was.
    func observeSessionOnce() {
        guard !observingSession else { return }
        observingSession = true
        let centre = NotificationCenter.default
        centre.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                           object: session, queue: nil) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
            let underlying = (error as NSError?)?.userInfo[NSUnderlyingErrorKey] as? NSError
            Diagnostics.log("camera: runtime error \(error?.code.rawValue ?? -1) - "
                            + "\(error?.localizedDescription ?? "?")"
                            + (underlying.map { " (underlying \($0.domain) \($0.code))" } ?? ""))
            // Media services reset: the session has to be started again.
            if error?.code == .mediaServicesWereReset {
                self?.sessionQueue.async {
                    guard let self, !self.session.isRunning, !self.wantsPause else { return }
                    self.session.startRunning()
                    Diagnostics.log("camera: restarted after a media services reset")
                }
            }
        }
        centre.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                           object: session, queue: nil) { note in
            let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int ?? -1
            let reason = AVCaptureSession.InterruptionReason(rawValue: raw)
            let names: [AVCaptureSession.InterruptionReason: String] = [
                .videoDeviceNotAvailableInBackground: "app in background",
                .audioDeviceInUseByAnotherClient: "microphone in use by another app",
                .videoDeviceInUseByAnotherClient: "camera in use by another app",
                .videoDeviceNotAvailableWithMultipleForegroundApps: "several apps on screen",
                .videoDeviceNotAvailableDueToSystemPressure: "system pressure (heat or power)",
            ]
            Diagnostics.log("camera: interrupted - \(reason.flatMap { names[$0] } ?? "reason \(raw)")")
        }
        centre.addObserver(forName: AVCaptureDevice.subjectAreaDidChangeNotification,
                           object: nil, queue: .main) { [weak self] note in
            guard let self, self.focusMode == .auto,
                  (note.object as? AVCaptureDevice) === self.device else { return }
            self.resetFocusToCentre()
        }
        centre.addObserver(forName: AVCaptureSession.interruptionEndedNotification,
                           object: session, queue: nil) { _ in
            Diagnostics.log("camera: interruption ended")
        }
    }

    enum SetupError: LocalizedError {
        case noCamera
        case cannotAddInput
        case cannotAddOutput

        var errorDescription: String? {
            switch self {
            case .noCamera: return String(localized: "No rear camera available.")
            case .cannotAddInput: return String(localized: "Could not attach the camera input.")
            case .cannotAddOutput: return String(localized: "Could not attach a capture output.")
            }
        }
    }

    func configureSession() throws {
        session.beginConfiguration()
        do {
            try attachInputsAndOutputs()
        } catch {
            session.commitConfiguration()
            throw error
        }
        if let camera = device { installCameraControls(for: camera) }
        session.commitConfiguration()

        // Deliberately after the commit. `availableRawPhotoPixelFormatTypes` is
        // empty until the configuration is committed, and enabling ProRAW above
        // changes what it reports. Reading it inside the block answers "no RAW"
        // on hardware that has it — the format badge would then lie, which is the
        // one thing it exists to prevent.
        guard let camera = device else { throw SetupError.noCamera }
        let format = resolveCaptureFormat()

        // Split across named constants on purpose. Written as an infix `...` with
        // the operator opening the second line, Swift closes the expression at the
        // first newline and reads `...x` as a *prefix* range — the value silently
        // becomes a Double. Also ordered through min/max: ClosedRange traps when
        // its bounds are inverted, and a trap here would kill the app at launch.
        let isoLow = camera.activeFormat.minISO
        let isoHigh = camera.activeFormat.maxISO
        let iso = min(isoLow, isoHigh)...max(isoLow, isoHigh)

        let shutterLow = CMTimeGetSeconds(camera.activeFormat.minExposureDuration)
        let shutterHigh = CMTimeGetSeconds(camera.activeFormat.maxExposureDuration)
        let shutter = min(shutterLow, shutterHigh)...max(shutterLow, shutterHigh)

        let megapixels = maxPhotoDimensions.width > 0
            ? Int((Double(maxPhotoDimensions.width) * Double(maxPhotoDimensions.height)
                   / 1_000_000).rounded())
            : 0

        let offeredZooms = availableZoomsSnapshot
        let ceiling = camera.maxAvailableVideoZoomFactor / max(zoomBase, 0.001)
        let macroPossible = position == .back
            && AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil
        let macroOpen = position == .back && camera.deviceType == .builtInUltraWideCamera
        let biasLow = camera.minExposureTargetBias
        let biasHigh = camera.maxExposureTargetBias
        let bias = min(biasLow, biasHigh)...max(biasLow, biasHigh)

        DispatchQueue.main.async {
            self.captureFormat = format
            self.isoRange = iso
            self.shutterRange = shutter
            self.maxResolutionMP = megapixels
            self.availableZooms = offeredZooms
            self.currentZoom = 1.0
            // Whatever is actually open, not what was asked for.
            self.isMacro = macroOpen
            self.macroAvailable = macroPossible
            self.maxZoom = ceiling
            self.hasDepth = self.photoOutput.isDepthDataDeliveryEnabled
            self.flashModes = self.photoOutput.supportedFlashModes
            if !self.photoOutput.supportedFlashModes.contains(self.flashMode) {
                self.flashMode = .off
            }
            self.exposureBiasRange = bias
        }
    }

    func attachInputsAndOutputs() throws {
        session.sessionPreset = .photo

        // Which device to open. Facing first, then - at the back - a trade-off that
        // this hardware makes mutually exclusive. Measured on the 16 Pro Max: the
        // triple camera tops out at 5712x4284, 24 MP, but presents all four lenses
        // as one input, while the bare wide angle reaches 8064x6048, 48 MP, and is
        // then the only lens there is. So the resolution control really does swap
        // devices rather than pretend one of them can do both.
        //
        // The front camera is TrueDepth first: it measures depth, which means bokeh
        // works on a portrait of yourself even though there is only one lens.
        let preferred: [AVCaptureDevice.DeviceType]
        if position == .front {
            preferred = [.builtInTrueDepthCamera, .builtInWideAngleCamera]
        } else if forcesWideAngle {
            preferred = [.builtInWideAngleCamera]
        } else if isVideoMode && (videoSpeed == .slowMotion || videoFrameRate > 60) {
            // Above sixty frames a second only the bare wide angle has formats:
            // measured, the triple camera offered 24, 30 and 60 at 1080p and
            // nothing faster, so slow motion ran at 60 - two times slower, not
            // eight.
            preferred = [.builtInWideAngleCamera]
        } else if forcesUltraWide {
            // Macro opens the ultra-wide on its own, as 48 MP opens the wide angle
            // on its own. A virtual device locked to its ultra-wide was tried first
            // and did not hold: once the zoom was cropped in to a 1x framing it
            // handed back to the main camera a few frames later, and macro quietly
            // stopped being macro while its button stayed lit. A device with one
            // lens has nowhere to hand back to.
            preferred = [.builtInUltraWideCamera]
        } else if wantsMaxResolution || manualTarget != nil {
            // Manual exposure too: measured on this phone, the triple and dual
            // cameras refuse `.custom` outright, and setting it on them did
            // nothing at all - the M mode metered automatically while showing a
            // shutter speed it was not using.
            preferred = [.builtInWideAngleCamera]
        } else {
            preferred = [.builtInTripleCamera,
                         .builtInDualWideCamera,
                         .builtInDualCamera,
                         .builtInWideAngleCamera]
        }

        let facing = position
        guard let camera = preferred.lazy.compactMap({
            AVCaptureDevice.default($0, for: .video, position: facing)
        }).first else {
            throw SetupError.noCamera
        }
        let input = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(input) else { throw SetupError.cannotAddInput }
        session.addInput(input)
        device = camera

        // Preview path.
        //
        // YCbCr rather than BGRA: it is what the sensor pipeline produces, so the
        // camera no longer converts every frame before handing it over, and each
        // frame is a byte and a half a pixel instead of four. Core Image reads it
        // directly. Part of the heat budget - the phone was reading HOT within
        // minutes of opening the app.
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String:
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddOutput(videoOutput) else { throw SetupError.cannotAddOutput }
        session.addOutput(videoOutput)

        // Frames the size of the screen, not of the sensor, in photo mode.
        //
        // The formats that give 24 and 48 MP stills stream 4032x3024 - twelve
        // megapixels, thirty times a second - and the viewfinder threw three
        // quarters of it away before grading. Asking for preview-sized buffers
        // means they are never made. Video keeps full frames: they are the
        // recording.
        videoOutput.automaticallyConfiguresOutputBufferDimensions = false
        videoOutput.deliversPreviewSizedOutputBuffers = !isVideoMode
        loggedFrameSize = false

        // Sound, but only in video mode.
        //
        // Attached on demand rather than always: holding a microphone input open
        // takes the audio session away from whatever else is playing, and a camera
        // that stops the music the moment it opens is a camera people close.
        if isVideoMode {
            if let microphone = AVCaptureDevice.default(for: .audio),
               let audioInput = try? AVCaptureDeviceInput(device: microphone),
               session.canAddInput(audioInput) {
                session.addInput(audioInput)
                audioOutput.setSampleBufferDelegate(self, queue: videoQueue)
                if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
            } else {
                Diagnostics.log("video: no microphone available, recording silent")
            }
        }

        // Still path.
        guard session.canAddOutput(photoOutput) else { throw SetupError.cannotAddOutput }
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .quality
        // Depth on the front camera only when bokeh asks for it.
        //
        // The TrueDepth camera stops zooming while it delivers depth: its format
        // offered 171.9x and the device then reported 1.00-1.00, so a selfie was
        // fixed at one framing whatever the lens buttons said. Depth is what
        // portrait bokeh needs and nothing else here uses it, so it is switched on
        // for the front camera only when that slider is above zero - and turning
        // it on or off from there rebuilds the session.
        if photoOutput.isDepthDataDeliverySupported {
            let wantsDepth = position == .back || settingsProvider().bokeh > 0.001
            photoOutput.isDepthDataDeliveryEnabled = wantsDepth
        }
        // Must be set inside the configuration block, after the output is attached.
        if photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = true
        }

        // Raise the output's ceiling to whatever the sensor offers, so full-size
        // captures are *available*. Which size each shot actually requests is
        // decided per capture in `makePhotoSettings`; the default stays 12 MP.
        // Reach the sensor's full resolution.
        //
        // With `.photo` the session picks the active format itself, and on a
        // virtual device that pick caps stills at 12 MP - the 48 MP formats are
        // never offered. `.inputPriority` hands the choice back, so we take the
        // format with the largest still dimensions and, among equals, the largest
        // preview frame.
        func photoArea(_ format: AVCaptureDevice.Format) -> Int {
            format.supportedMaxPhotoDimensions
                .map { Int($0.width) * Int($0.height) }
                .max() ?? 0
        }
        func videoArea(_ format: AVCaptureDevice.Format) -> Int {
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return Int(d.width) * Int(d.height)
        }

        // Largest stills, *smallest* viewfinder that is still sharp enough.
        //
        // The tie-break used to prefer the biggest video frame, which is precisely
        // backwards and was costing half the frame rate: the whole colour pipeline
        // - LUT, halation blurs, lens kernel, grain kernel - runs on every
        // viewfinder frame, and the viewfinder is displayed at about 1300 px wide.
        // Rendering 2.3 megapixels to show 1.4 of them, thirty times a second, is
        // what made the phone hot and the preview stutter at 15 fps.
        //
        // A floor of a megapixel keeps it comfortably above what the screen can
        // resolve, so nothing visible is given up for the speed.
        //
        // Video mode picks its format on entirely different grounds. It used to
        // return here, and so skipped everything after the format as well - the
        // lens map, the starting zoom, and the rotation of the frames. A video
        // session therefore came up with its frames lying on their side, and
        // stayed that way until the phone was turned and turned back, and the
        // triple camera started on its ultra-wide while the button said 1x.
        if isVideoMode {
            selectVideoFormat(on: camera)
        } else {
        let minimumVideoArea = 1_000_000

        let candidates = camera.formats.filter { photoArea($0) > 0 }
        let bestPhoto = candidates.map(photoArea).max() ?? 0
        let largest = candidates.filter { photoArea($0) == bestPhoto }

        // Among the formats that produce the largest still, only those that can
        // zoom - when any can.
        //
        // The choice was made on still size alone, and on the front camera that
        // picked a format whose zoom range is exactly 1.0 to 1.0. The lens map then
        // had nothing to offer: selfies were fixed at a single framing, labelled
        // 0.62x, with the 1x the button promised simply not existing in that
        // format. Every lens control assumes the format can crop; this makes sure
        // it can before the rest of the setup relies on it.
        let zoomable = largest.filter { $0.videoMaxZoomFactor >= 2 }
        let sameStills = zoomable.isEmpty ? largest : zoomable

        let best = sameStills.filter { videoArea($0) >= minimumVideoArea }
            .min { videoArea($0) < videoArea($1) }
            ?? sameStills.max { videoArea($0) < videoArea($1) }
        if let best {
            Diagnostics.log(String(format:
                "format: chosen zooms to %.1fx (%d of %d largest-still formats can zoom)",
                best.videoMaxZoomFactor, zoomable.count, largest.count))
        }

        let activeArea = photoArea(camera.activeFormat)

        Diagnostics.log("active format photo area=\(activeArea) "
              + "best=\(best.map(photoArea) ?? 0) formats=\(camera.formats.count)")

        if let best, photoArea(best) >= activeArea {
            session.sessionPreset = .inputPriority
            do {
                try camera.lockForConfiguration()
                camera.activeFormat = best
                camera.unlockForConfiguration()
                let dims = best.supportedMaxPhotoDimensions
                    .max { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
                let video = CMVideoFormatDescriptionGetDimensions(best.formatDescription)
                let rates = best.videoSupportedFrameRateRanges
                    .map { String(format: "%.0f-%.0f", $0.minFrameRate, $0.maxFrameRate) }
                    .joined(separator: " ")
                Diagnostics.log("format: stills \(dims?.width ?? 0)x\(dims?.height ?? 0), "
                      + "viewfinder \(video.width)x\(video.height), fps \(rates)")

                // What every candidate could have offered, so the trade between
                // still size and viewfinder rate is visible rather than assumed.
                for candidate in sameStills.prefix(6) {
                    let v = CMVideoFormatDescriptionGetDimensions(candidate.formatDescription)
                    let r = candidate.videoSupportedFrameRateRanges
                        .map { String(format: "%.0f", $0.maxFrameRate) }.joined(separator: "/")
                    Diagnostics.log("  candidate: video \(v.width)x\(v.height) up to \(r) fps")
                }
            } catch {
                Diagnostics.log("could not switch format: \(error.localizedDescription)")
            }
        }

        }

        // Lens map. `virtualDeviceSwitchOverVideoZoomFactors` gives the factors at
        // which the device hands over to the next physical lens: [2, 10] on a
        // triple camera means the main camera begins at 2 and the telephoto at 10.
        let switchOvers = camera.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        zoomBase = switchOvers.first ?? 1.0

        var zooms: [CGFloat] = []
        if position == .front {
            // One lens, so every step here is a crop rather than an optic - and
            // offering a wider-than-1x framing is still honest, because the sensor
            // really is wider than the framing Apple calls 1x.
            //
            // But only when the format can actually crop. Where it cannot, the one
            // framing there is gets called 1x, which is what it is, instead of a
            // fraction that implies a 1x somewhere else.
            let reach = camera.maxAvailableVideoZoomFactor / max(camera.minAvailableVideoZoomFactor, 0.001)
            if reach >= 1.6 {
                zoomBase = camera.minAvailableVideoZoomFactor * 1.6
                zooms = [1.0 / 1.6, 1.0]
                if reach >= 3.2 { zooms.append(2.0) }
            } else {
                zoomBase = camera.minAvailableVideoZoomFactor
                zooms = [1.0]
                Diagnostics.log(String(format:
                    "lenses front: format cannot zoom (reach %.2f), offering a single 1x", reach))
            }
        } else {
            if zoomBase > 1.01 { zooms.append(1.0 / zoomBase) }   // the ultra-wide, 0.5x
            zooms.append(1.0)
            zooms.append(2.0)
            if switchOvers.count >= 2 { zooms.append(switchOvers[1] / zoomBase) }
        }
        if camera.deviceType == .builtInUltraWideCamera {
            // Macro. Device factor 2 on the ultra-wide frames like the main camera
            // at 1x, which is how Apple presents macro too; 0.5x is the whole
            // ultra-wide, for closer subjects that need the width.
            zoomBase = 2.0
            zooms = [0.5, 1.0]
            Diagnostics.log(String(format: "macro: bare ultra-wide open, focuses from %ld mm",
                                   camera.minimumFocusDistance))
        }
        if position == .front {
            Diagnostics.log(String(format:
                "lenses front: depth %@, format zooms to %.1fx, device allows %.2f-%.2f",
                photoOutput.isDepthDataDeliveryEnabled ? "on" : "off",
                camera.activeFormat.videoMaxZoomFactor,
                camera.minAvailableVideoZoomFactor, camera.maxAvailableVideoZoomFactor))
        }
        let maxUI = camera.maxAvailableVideoZoomFactor / zoomBase
        availableZoomsSnapshot = zooms.filter { $0 <= maxUI + 0.001 }
        Diagnostics.log(String(format: "lenses %@: base %.2f, offering %@ (device %.2f-%.2f)",
                               position == .front ? "front" : "back", zoomBase,
                               availableZoomsSnapshot.map { String(format: "%.2f", $0) }
                                   .joined(separator: " "),
                               camera.minAvailableVideoZoomFactor,
                               camera.maxAvailableVideoZoomFactor))

        // Start on the main camera rather than wherever factor 1.0 happens to land.
        do {
            try camera.lockForConfiguration()
            camera.videoZoomFactor = min(max(zoomBase, camera.minAvailableVideoZoomFactor),
                                         camera.maxAvailableVideoZoomFactor)
            if camera.deviceType == .builtInUltraWideCamera,
               camera.isAutoFocusRangeRestrictionSupported {
                camera.autoFocusRangeRestriction = .near
            }
            camera.unlockForConfiguration()
        } catch {
            Diagnostics.log("could not set the starting zoom: \(error.localizedDescription)")
        }

        // `.max(by: area)`, not `.last`: the array carries no ordering guarantee,
        // and taking whatever sat at the end reported 12 MP on a device offering
        // far more, which silently hid the resolution control.
        defaultPhotoDimensions = photoOutput.maxPhotoDimensions
        // The largest size, unless the photographer did not ask for 48 MP. The
        // bare wide angle is also opened for manual exposure and for stacks, and
        // it then delivered 48 MP nobody had chosen: four times the file, four
        // times the developing, and a frame lost when iOS reclaimed the memory.
        let sizes = camera.activeFormat.supportedMaxPhotoDimensions
        let byArea: (CMVideoDimensions, CMVideoDimensions) -> Bool = {
            Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
        }
        let modest = sizes.filter { Int($0.width) * Int($0.height) <= 25_000_000 }.max(by: byArea)
        if let chosen = wantsMaxResolution ? sizes.max(by: byArea) : (modest ?? sizes.max(by: byArea)) {
            maxPhotoDimensions = chosen
            photoOutput.maxPhotoDimensions = chosen
        }

        // What each rear device can actually deliver, so the lens-count versus
        // resolution trade-off is decided on measurements rather than folklore.
        for type in [AVCaptureDevice.DeviceType.builtInTripleCamera,
                     .builtInDualWideCamera,
                     .builtInWideAngleCamera] {
            guard let device = AVCaptureDevice.default(type, for: .video, position: .back)
            else { continue }
            let best = device.formats
                .flatMap { $0.supportedMaxPhotoDimensions }
                .map { (Int($0.width), Int($0.height)) }
                .max { $0.0 * $0.1 < $1.0 * $1.1 }
            // And how fast it films, at the two heights video mode offers.
            func fastest(_ lines: Int32) -> Int {
                Int(device.formats.filter {
                    let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                    return d.height == lines && abs(Double(d.width) / Double(d.height) - 16.0 / 9.0) < 0.02
                }.flatMap { $0.videoSupportedFrameRateRanges.map(\.maxFrameRate) }.max() ?? 0)
            }
            Diagnostics.log("device \(type.rawValue): "
                  + "max still \(best?.0 ?? 0)x\(best?.1 ?? 0), "
                  + "video up to \(fastest(1080)) fps at 1080p, \(fastest(2160)) at 2160p")

            // What this device will let us *ask* for, which decides whether a real
            // long exposure is possible at all.
            //
            // `.custom` was found unsupported on the triple camera - it is a virtual
            // device switching between three lenses, and a fixed exposure has no
            // meaning across that - and every night and long-exposure feature so far
            // has been built around not having it. Whether the bare wide-angle
            // device supports it has never been checked, and the whole question of
            // whether this app can take a genuine one-second frame turns on it.
            let longest = device.formats
                .map { CMTimeGetSeconds($0.maxExposureDuration) }.max() ?? 0
            let lowestISO = device.formats.map(\.minISO).min() ?? 0
            Diagnostics.log(String(format:
                "  %@ custom=%@ locked=%@ longest %.3fs minISO %.0f lowLightBoost=%@",
                type.rawValue,
                device.isExposureModeSupported(.custom) ? "YES" : "no",
                device.isExposureModeSupported(.locked) ? "YES" : "no",
                longest, lowestISO,
                device.isLowLightBoostSupported ? "YES" : "no"))
        }

        Diagnostics.log("photo output: bracket max \(photoOutput.maxBracketedCapturePhotoCount), "
              + "quality \(photoOutput.maxPhotoQualityPrioritization.rawValue)")

        // The photograph follows the phone; the viewfinder follows it only in video
        // mode, where the interface turns too. See `applyRotation()`.
        startTrackingRotation(for: camera)
        applyRotation()
        applyManualTarget()

        // The viewfinder is mirrored on the front camera and the file is not, which
        // is what every phone does and what people expect: you compose against the
        // reflection you are used to, and the photograph comes out the way others
        // see you. Mirroring both would print your writing backwards.
        if let preview = videoOutput.connection(with: .video),
           preview.isVideoMirroringSupported {
            preview.automaticallyAdjustsVideoMirroring = false
            preview.isVideoMirrored = (position == .front)
        }
    }

    func resolveCaptureFormat() -> CaptureFormat {
        let formats = photoOutput.availableRawPhotoPixelFormatTypes
        if formats.contains(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) {
            return .appleProRAW
        }
        if formats.contains(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }) {
            return .bayerRAW
        }
        return .processed
    }

    // MARK: - Manual controls

    /// Any of these silently no-op if the device rejects the configuration lock,
    /// which is preferable to trapping mid-shoot.
    func withDevice(_ body: @escaping (AVCaptureDevice) throws -> Void) {
        sessionQueue.async { [weak self] in
            guard let device = self?.device else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                try body(device)
            } catch {
                DispatchQueue.main.async { self?.lastError = error.localizedDescription }
            }
        }
    }

    func setManualExposure(iso: Float, shutterSeconds: Double) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let entering = self.manualTarget == nil
            self.manualTarget = (iso, shutterSeconds)
            if let device = self.device, !device.isExposureModeSupported(.custom) {
                Diagnostics.log("manual: opening the wide angle, the only back lens "
                                + "that takes a commanded exposure")
                self.rebuildSession()   // which applies the target once it is open
                return
            }
            self.applyManualTarget(logging: entering)
        }
    }

    /// Sends the manual target to the open device, clamped to what it can do.
    func applyManualTarget(logging: Bool = false) {
        guard let target = manualTarget, let device,
              device.isExposureModeSupported(.custom) else { return }
        let format = device.activeFormat
        let seconds = min(max(target.seconds, CMTimeGetSeconds(format.minExposureDuration)),
                          CMTimeGetSeconds(format.maxExposureDuration))
        let iso = min(max(target.iso, format.minISO), format.maxISO)
        do {
            try device.lockForConfiguration()
            device.setExposureModeCustom(
                duration: CMTime(seconds: seconds, preferredTimescale: 1_000_000_000),
                iso: iso, completionHandler: nil)
            device.unlockForConfiguration()
            if logging {
                Diagnostics.log(String(format: "manual: %@ at 1/%.0f s, ISO %.0f",
                                       device.deviceType.rawValue, 1 / seconds, iso))
            }
        } catch {
            Diagnostics.log("manual: could not lock the device - \(error.localizedDescription)")
        }
    }

    func setAutoExposure() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let wasManual = self.manualTarget != nil
            self.manualTarget = nil
            // Back to the lenses the photographer had, if manual was what took
            // them away.
            if wasManual, self.position == .back, !self.wantsMaxResolution,
               !self.forcesWideAngle, !self.forcesUltraWide,
               self.device?.deviceType == .builtInWideAngleCamera {
                Diagnostics.log("manual: off, back to all the lenses")
                self.rebuildSession()
                return
            }
            guard let device = self.device,
                  device.isExposureModeSupported(.continuousAutoExposure) else { return }
            do {
                try device.lockForConfiguration()
                device.exposureMode = .continuousAutoExposure
                device.unlockForConfiguration()
            } catch {}
        }
    }

    /// What the meter has chosen at this moment, so switching to manual starts
    /// from the picture on screen rather than from a default that jumps.
    func currentExposure() -> (iso: Float, seconds: Double)? {
        guard let device else { return nil }
        return (device.iso, CMTimeGetSeconds(device.exposureDuration))
    }

    func setFocus(lensPosition: Float) {
        withDevice { device in
            guard device.isFocusModeSupported(.locked) else { return }
            device.setFocusModeLocked(lensPosition: min(max(lensPosition, 0), 1), completionHandler: nil)
        }
    }

    /// How many arriving frames never reached the glass because the main thread
    /// was still busy with the last one. Written from the preview view.
    let coalescedLock = NSLock()
    var coalescedInWindow = 0

    func notePreviewCoalesced() {
        coalescedLock.withLock { coalescedInWindow += 1 }
    }

    /// Photographs pressed but not yet in the library - developing or being saved.
    ///
    /// Counted so the viewfinder knows when it is competing with the darkroom. On a
    /// hot phone the two fight for the same throttled GPU, and the viewfinder lost:
    /// 3.5 fps, a picture that jumps rather than moves.
    let darkroomLock = NSLock()
    var stillsInDarkroom = 0
    /// Whether the size of arriving frames has been logged for this session.
    var loggedFrameSize = false
    /// Alternates, so an eased viewfinder shows every other frame, evenly.
    var easedFrameSkipped = false
    var wasEasing = false

    /// Called once a photograph is in the library, or has failed to get there.
    func stillLeftDarkroom() {
        darkroomLock.withLock { stillsInDarkroom = max(0, stillsInDarkroom - 1) }
        updateDarkroomTask()
    }

    /// Asks iOS for time to finish developing when the app leaves the screen.
    ///
    /// A 48 MP frame takes several seconds to develop and save. Switching to
    /// another app in that time suspended this one, and under memory pressure
    /// iOS then killed it - the log showed the process gone and the photograph
    /// with it. Holding a background task while anything is in the darkroom
    /// gives it the time to reach the library first.
    private var darkroomTask: UIBackgroundTaskIdentifier = .invalid

    func updateDarkroomTask() {
        let busy = darkroomLock.withLock { stillsInDarkroom } > 0
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if busy, self.darkroomTask == .invalid {
                self.darkroomTask = UIApplication.shared.beginBackgroundTask(
                    withName: "Developing photographs") { [weak self] in
                    guard let self else { return }
                    Diagnostics.log("darkroom: iOS ended the background time before the save")
                    UIApplication.shared.endBackgroundTask(self.darkroomTask)
                    self.darkroomTask = .invalid
                }
            } else if !busy, self.darkroomTask != .invalid {
                UIApplication.shared.endBackgroundTask(self.darkroomTask)
                self.darkroomTask = .invalid
            }
        }
    }

    /// Picks a real video format: sixteen by nine, as close to 4K as the device
    /// offers, at the requested frame rate.
    ///
    /// The photo path chooses its format by how large a *still* it can produce and
    /// accepts whatever viewfinder stream comes attached - which on this device is
    /// 4032x3024, four by three. Recording that and calling it a video mode is
    /// filming the viewfinder: the wrong shape, and about a quarter of the pixels a
    /// phone this size shoots.
    ///
    /// The two goals are irreconcilable in one format, which is why this switches.
    /// A format that shoots 24-megapixel stills does not also stream 4K sixteen by
    /// nine, and no amount of cropping afterwards invents the lines it never sent.
    func selectVideoFormat(on camera: AVCaptureDevice) {
        func dimensions(_ format: AVCaptureDevice.Format) -> CMVideoDimensions {
            CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        }
        func isWidescreen(_ format: AVCaptureDevice.Format) -> Bool {
            let d = dimensions(format)
            guard d.height > 0 else { return false }
            return abs(Double(d.width) / Double(d.height) - 16.0 / 9.0) < 0.02
        }

        let atHeight = camera.formats.filter {
            isWidescreen($0) && dimensions($0).height == Int32(videoHeight)
        }

        // What this height can actually run at, published so the interface offers
        // only rates that exist. 4K at 120 frames is not a format on most devices,
        // and asking for one that is missing gets something else without complaint.
        func ratesOffered(in formats: [AVCaptureDevice.Format]) -> [Int] {
            [24, 30, 60, 120, 240].filter { fps in
                formats.contains { format in
                    format.videoSupportedFrameRateRanges.contains {
                        $0.maxFrameRate >= Double(fps) - 0.1 && $0.minFrameRate <= Double(fps) + 0.1
                    }
                }
            }
        }
        let rates = ratesOffered(in: atHeight)
        // Slow motion asks for rates off the list - 100 or 200 frames a second
        // for flicker-free 50 Hz light - which the formats accept as readily.
        let directlySupported = atHeight.contains { format in
            format.videoSupportedFrameRateRanges.contains {
                $0.maxFrameRate >= Double(videoFrameRate) - 0.1
                    && $0.minFrameRate <= Double(videoFrameRate) + 0.1
            }
        }
        // The buttons offer what the back cameras can do between them: choosing
        // 120 on the triple camera reopens the session on the wide angle, which
        // has it.
        var offeredRates = rates
        if position == .back, camera.deviceType != .builtInWideAngleCamera,
           let wide = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) {
            let wideFormats = wide.formats.filter {
                isWidescreen($0) && dimensions($0).height == Int32(videoHeight)
            }
            offeredRates = Array(Set(rates + ratesOffered(in: wideFormats))).sorted()
        }
        DispatchQueue.main.async { self.availableFrameRates = offeredRates.isEmpty ? [30] : offeredRates }
        if !rates.isEmpty, !directlySupported {
            let nearest = rates.min { abs($0 - videoFrameRate) < abs($1 - videoFrameRate) } ?? 30
            Diagnostics.log("video: \(videoFrameRate) fps unavailable at \(videoHeight)p, using \(nearest)")
            videoFrameRate = nearest
            DispatchQueue.main.async { self.videoFrameRate = nearest }
        }

        let wanted = Double(videoFrameRate)
        let candidates = atHeight.filter { format in
            format.videoSupportedFrameRateRanges.contains {
                $0.maxFrameRate >= wanted - 0.1 && $0.minFrameRate <= wanted + 0.1
            }
        }

        // The narrowest frame that still meets the height, so the sensor is not
        // binning more than it must.
        let best = candidates.min(by: { dimensions($0).width < dimensions($1).width })

        guard let best else {
            Diagnostics.log("video: no 16:9 format at \(videoHeight)p \(videoFrameRate) fps; "
                  + "keeping the photo format")
            return
        }

        session.sessionPreset = .inputPriority
        do {
            try camera.lockForConfiguration()
            camera.activeFormat = best
            let duration = CMTime(value: 1, timescale: CMTimeScale(videoFrameRate))
            camera.activeVideoMinFrameDuration = duration
            camera.activeVideoMaxFrameDuration = duration
            camera.unlockForConfiguration()
        } catch {
            Diagnostics.log("video: could not set the format - \(error.localizedDescription)")
            return
        }

        let d = dimensions(best)
        let offered = best.videoSupportedFrameRateRanges
            .map { String(format: "%.0f-%.0f", $0.minFrameRate, $0.maxFrameRate) }
            .joined(separator: " ")
        Diagnostics.log("video format: \(d.width)x\(d.height) at \(videoFrameRate) fps "
              + "(format offers \(offered), device offers \(rates) at \(videoHeight)p, "
              + "\(candidates.count) candidates)")
    }

    /// Optical and electronic stabilisation, for video only.
    ///
    /// `cinematicExtended` crops in and buys a great deal of steadiness; it is the
    /// mode a handheld walking shot needs and the one Blackmagic's app leans on. It
    /// is deliberately not applied to stills: it acts on the preview stream, which
    /// is also the stream the night stack used to be built from, and cropping the
    /// frame differently from the photograph would break the promise that the
    /// viewfinder shows the picture.
    func applyStabilisation() {
        guard let connection = videoOutput.connection(with: .video),
              connection.isVideoStabilizationSupported
        else {
            if isVideoMode { Diagnostics.log("video: this format offers no stabilisation") }
            return
        }

        // Off outside video mode regardless of the setting: it crops the preview
        // stream, and cropping the frame differently from the photograph would break
        // the promise that the viewfinder shows the picture.
        let wanted = isVideoMode ? stabilisation : .off
        let granted = availableStabilisation.contains(wanted) ? wanted : .standard
        connection.preferredVideoStabilizationMode = granted

        // Read back, not assumed. An unsupported mode is ignored in silence here,
        // which is the shape of failure this project keeps having to ask about.
        Diagnostics.log("video: stabilisation asked \(wanted.rawValue), "
              + "got \(connection.activeVideoStabilizationMode.rawValue)")
    }

    // MARK: - Which way up

    /// Follows the phone, so the recording is the right way up.
    ///
    /// Hand-mapping `UIDeviceOrientation` to an angle is the traditional way and it
    /// is wrong at the edges - face-up, face-down, and the moment between two
    /// orientations all produce nonsense. `RotationCoordinator` exists precisely for
    /// this and takes the horizon into account, so it is asked instead of guessed.
    func startTrackingRotation(for camera: AVCaptureDevice) {
        let coordinator = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)
        rotationObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelCapture,
            options: [.initial, .new]
        ) { [weak self] coordinator, _ in
            self?.sessionQueue.async {
                self?.applyRotation(coordinator.videoRotationAngleForHorizonLevelCapture)
            }
        }
        rotationCoordinator = coordinator
    }

    func applyRotation(_ angle: CGFloat) {
        if angle != captureAngle {
            Diagnostics.log(String(format: "rotation: capture angle -> %.0f", angle))
        }
        captureAngle = angle
        applyRotation()
    }

    /// Which way the phone is held, as the coordinator last answered.
    var captureAngle: CGFloat = 90

    /// Sets both connections from `captureAngle`.
    ///
    /// The photograph always follows the phone, so a frame taken sideways comes
    /// out sideways. The viewfinder follows it only in video mode. In photo mode
    /// the interface stays portrait, and turning the viewfinder's frames inside a
    /// window that does not turn showed the scene lying on its side - the camera
    /// seemed to rotate away from a landscape shot instead of taking it.
    ///
    /// Re-applied after every session rebuild, since a rebuilt session brings new
    /// connections, which start at their defaults.
    func applyRotation() {
        let viewfinder = isVideoMode ? captureAngle : 90
        if let connection = videoOutput.connection(with: .video),
           connection.isVideoRotationAngleSupported(viewfinder) {
            connection.videoRotationAngle = viewfinder
        }
        if let connection = photoOutput.connection(with: .video),
           connection.isVideoRotationAngleSupported(captureAngle) {
            connection.videoRotationAngle = captureAngle
        }
    }

    // MARK: - State used by the video and stacking extensions



    // MARK: - Macro

    /// Forces macro, or releases it, by opening the ultra-wide on its own.
    ///
    /// The phone already switches to its ultra-wide by itself when something is
    /// closer than the main lens can focus; this is for when the photographer wants
    /// it and the camera has not decided to. The viewfinder blinks as the session
    /// is rebuilt, which is honest: a different camera really has been opened.
    func setMacro(_ on: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, self.position == .back, self.forcesUltraWide != on,
                  !self.isRecording
            else { return }
            self.forcesUltraWide = on
            Diagnostics.log("macro: " + (on ? "opening the ultra-wide" : "back to the main cameras"))
            self.rebuildSession()
        }
    }

    /// Depth on or off for the front camera, as the bokeh slider crosses zero.
    func frontDepthNeeded(_ needed: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, self.position == .front,
                  self.photoOutput.isDepthDataDeliverySupported,
                  self.photoOutput.isDepthDataDeliveryEnabled != needed,
                  !self.isRecording
            else { return }
            self.rebuildSession()
        }
    }

    /// Full-size stills on or off.
    ///
    /// This tears the session down and rebuilds it, because the choice is a choice
    /// of physical device: 48 MP exists only on the bare wide angle. The viewfinder
    /// blinks for a moment, which is honest - the camera really did change.
    func setMaxResolution(_ on: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, self.wantsMaxResolution != on else { return }
            self.wantsMaxResolution = on
            self.rebuildSession()
        }
    }

    /// Front or back.
    ///
    /// A full rebuild rather than a swapped input: the two cameras differ in lens
    /// count, resolution, depth capability and flash, and every one of those is
    /// read while the session is being configured. Half-changing it would leave
    /// the published state describing a camera that is no longer open.
    func toggleCameraPosition() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let next: AVCaptureDevice.Position = self.position == .back ? .front : .back
            DispatchQueue.main.async { self.position = next }
            self.position = next
            self.rebuildSession()
        }
    }

    /// Tears the session down and configures it again from scratch.
    ///
    /// The viewfinder blinks, which is honest - the camera really did change.
    func rebuildSession() {
        let wasRunning = session.isRunning
        if wasRunning { session.stopRunning() }

        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        session.commitConfiguration()
        device = nil

        do {
            try configureSession()
        } catch {
            let message = error.localizedDescription
            DispatchQueue.main.async { self.lastError = message }
        }
        if wasRunning { session.startRunning() }
    }

}

#if DEBUG
extension CameraController {
    /// The Simulator has no camera: for the App Store screenshots a photograph
    /// stands in for it, with the lenses and controls of an iPhone 16 Pro Max.
    /// Here rather than in `Demo` because only this file may set what the
    /// hardware is said to offer. See `Demo`.
    func startDemo(with frame: CIImage) {
        Diagnostics.log("demo: a photograph stands in for the camera")
        availableZoomsSnapshot = [0.5, 1, 2, 5]
        DispatchQueue.main.async {
            self.availableZooms = [0.5, 1, 2, 5]
            self.maxZoom = 25
            self.hasDepth = true
            self.macroAvailable = true
            self.flashModes = [.off, .auto, .on]
            self.exposureBiasRange = -8...8
            self.isoRange = 50...3200
            self.captureFormat = .appleProRAW
            self.maxResolutionMP = 48
            self.status = .running
        }
        guard Demo.timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: videoQueue)
        timer.schedule(deadline: .now() + 0.3, repeating: 1.0 / 15)
        timer.setEventHandler { [weak self] in self?.demoFrame(frame) }
        timer.resume()
        Demo.timer = timer
    }
}
#endif
