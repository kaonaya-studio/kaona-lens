import AVFoundation
import Combine
import CoreImage
import SwiftUI
import UIKit

/// Holds the look settings and bridges them to the render pipeline.
///
/// The bridge needs care: `settingsProvider` is called from the video queue at
/// frame rate, and `@Published` properties may only be touched on the main
/// thread. So every change is mirrored into a lock-guarded snapshot that the
/// render path reads instead.
final class CameraViewModel: ObservableObject {

    let pipeline: RenderPipeline
    let controller: CameraController
    @Published private(set) var looks: [Look]

    @Published var selectedLookID: String? {
        didSet {
            syncSnapshot()
            lookPicker?.selectedIndex = lookIndex(for: selectedLookID)
        }
    }
    @Published var intensity: Float = 0.7 {
        didSet {
            syncSnapshot()
            intensitySlider?.value = intensity * 100
        }
    }

    /// The look and intensity entries on the Camera Control, kept so a change
    /// made on screen shows on the button too.
    private var lookPicker: AVCaptureIndexPicker?
    private var intensitySlider: AVCaptureSlider?
    @Published var grain: Float = 0.0 { didSet { syncSnapshot() } }
    @Published var blackPoint: Float = 0.0 { didSet { syncSnapshot() } }
    @Published var halation: Float = 0.0 { didSet { syncSnapshot() } }
    @Published var temperature: Float = 0.0 { didSet { syncSnapshot() } }
    @Published var tint: Float = 0.0 { didSet { syncSnapshot() } }
    @Published var vignette: Float = 0.0 { didSet { syncSnapshot() } }
    @Published var bokeh: Float = 0.0 {
        didSet {
            syncSnapshot()
            // The front camera trades its zoom for depth, so it is asked for only
            // while bokeh is actually in use.
            if (oldValue > 0.001) != (bokeh > 0.001) { controller.frontDepthNeeded(bokeh > 0.001) }
        }
    }
    @Published var lensCharacter: Float = 0.0 { didSet { syncSnapshot() } }

    /// Exposure compensation in stops. Lives on the device, not in the pipeline -
    /// it changes what the sensor records rather than how it is rendered.
    @Published var exposureBias: Float = 0 {
        didSet {
            controller.setExposureBias(exposureBias)
            persist()
        }
    }
    @Published var aspect: AspectRatio = .fourThree { didSet { syncSnapshot() } }

    @Published var manualExposure = false
    @Published var iso: Float = 100
    /// Normalised 0...1; mapped exponentially onto the shutter range.
    @Published var shutterPosition: Double = 0.5

    @Published var toast: String?
    @Published var saveOptions = PhotoSaver.Options()
    @Published var longExposure: LongExposure = .off {
        didSet {
            if oldValue != longExposure {
                Diagnostics.log("mode: rest exposure -> \(longExposure.label)")
            }
            if longExposure != .off { nightSeconds = 0 }
            controller.previewsNightLift = nightSeconds > 0 || longExposure != .off
            persist()
        }
    }

    /// Handheld low light: the same stacking, with each frame registered against
    /// the first. Kept short - beyond about three seconds a hand drifts further
    /// than a translation can honestly correct.
    @Published var nightSeconds: Int = 0 {
        didSet {
            if oldValue != nightSeconds {
                Diagnostics.log("mode: handheld night -> \(nightSeconds)s")
            }
            if nightSeconds > 0 { longExposure = .off }
            controller.previewsNightLift = nightSeconds > 0 || longExposure != .off
            persist()
        }
    }

    /// Viewfinder aids. None of them touch the file.
    @Published var showsGrid = false { didSet { persist() } }
    @Published var showsZebras = false {
        didSet {
            controller.showsZebras = showsZebras
            persist()
        }
    }

    @Published var showsPeaking = false {
        didSet {
            controller.showsPeaking = showsPeaking
            persist()
        }
    }

    @Published var showsHistogram = false {
        didSet {
            controller.showsHistogram = showsHistogram
            persist()
        }
    }

    /// Self-timer in seconds, 0 for off.
    @Published var timerSeconds: Int = 0 { didSet { persist() } }
    @Published private(set) var countdown: Int = 0

    /// Manual focus. The controller has been able to do this since the first day;
    /// nothing was ever wired to it, so the M mode promised a manual it did not
    /// actually offer.
    @Published var manualFocus = false { didSet { applyFocus() } }
    @Published var focusPosition: Float = 0.5 {
        didSet { if manualFocus { controller.setFocus(lensPosition: focusPosition) } }
    }

    /// This session's frames, newest first. Thumbnails only - the library itself
    /// is off limits, since the app asked for add-only permission and keeping that
    /// promise matters more than a fuller gallery.
    @Published private(set) var shots: [Shot] = []

    let level = LevelSensor()

    /// One small rendering of the live scene per look, rebuilt when the picker is
    /// opened rather than continuously - eight renders a second to decorate a
    /// control nobody is looking at would be absurd.
    @Published private(set) var lookPreviews: [String: UIImage] = [:]

    /// Photographs done and to do, while a look is applied to several at once.
    @Published private(set) var batchProgress: (done: Int, total: Int)?
    /// How many photographs the batch that just ended saved, for the check
    /// shown in its place for a moment.
    @Published private(set) var batchFinished: Int?
    /// The photograph the shutter just produced, for its flight to the gallery
    /// button. Only the shutter sets it: launch, imports and edits do not.
    @Published private(set) var landedShotID: String?

    /// Grid thumbnails, fetched from the library rather than kept. Keyed by entry
    /// id and filled in as Photos answers, which it may do twice - once with a
    /// quick degraded image and again with the real one.
    @Published private(set) var thumbnails: [String: UIImage] = [:]

    @Published private(set) var recipes: [Recipe] = []
    /// The recipe currently in force, cleared the moment any of its values is
    /// moved by hand - a name that no longer describes the settings is worse than
    /// no name at all.
    @Published private(set) var activeRecipeID: UUID?

    typealias Shot = ShotStore.Stored

    /// Full-size stills. Off by default: a 48 MP frame is a ~70 MB DNG and roughly
    /// 390 MB of Core Image intermediate, rendered twice when the look/neutral
    /// pair is enabled. Worth having, not worth imposing.
    @Published var maxResolution = false {
        didSet { controller.setMaxResolution(maxResolution) }
    }

    private let snapshotLock = NSLock()
    private var snapshot = RenderPipeline.Settings.neutral
    private var cancellables = Set<AnyCancellable>()

    /// Converting presets and copying LUTs, away from the thread that draws.
    private let importQueue = DispatchQueue(label: "com.lucasmoreau.kaona.import",
                                            qos: .userInitiated)

    /// Positions for the photographs. Created here, on the main thread, because
    /// Core Location delivers to the run loop of the thread its manager was made on.
    let location = LocationProvider()

    /// Encoding and filing photographs, in the order they were taken.
    private let saveQueue = DispatchQueue(label: "com.lucasmoreau.kaona.save",
                                          qos: .userInitiated)

    /// Look cards are rendered here, never on the main thread.
    private let lookPreviewQueue = DispatchQueue(label: "com.lucasmoreau.kaona.lookcards",
                                                 qos: .utility)
    /// Guards against piling up: touched on the main thread only.
    private var lookPreviewsInFlight = false
    /// What the cached cards were rendered from, so they are redone only when
    /// that changes.
    private var lookPreviewKey: String?

    /// Reading the shot folder and the photo library, which is file and IPC work.
    private let historyQueue = DispatchQueue(label: "com.lucasmoreau.kaona.history",
                                             qos: .userInitiated)

    /// Thumbnails arrive in bursts; they are published in batches.
    private let pendingThumbnailLock = NSLock()
    private var pendingThumbnails: [String: UIImage] = [:]
    private var thumbnailFlushScheduled = false

    init(pipeline: RenderPipeline) {
        self.pipeline = pipeline
        self.looks = LookCatalog.load(colorSpace: RenderPipeline.workingColorSpace)

        var provider: () -> RenderPipeline.Settings = { .neutral }
        self.controller = CameraController(pipeline: pipeline, settingsProvider: { provider() })

        // Mémoire by default, else the first look there is.
        self.selectedLookID = looks.first(where: { $0.id == "memoire" })?.id ?? looks.first?.id

        provider = { [weak self] in
            guard let self else { return .neutral }
            return self.snapshotLock.withLock { self.snapshot }
        }
        restore()
        recipes = RecipeStore.load()
        syncSnapshot()
        refreshHistory()

        // `CameraController` is a nested ObservableObject, and SwiftUI only ever
        // subscribes to the one it is handed. Without this forward, nothing the
        // controller publishes reaches the view: `status` never leaves `.idle`, so
        // the screen stays on its spinner and the preview never appears at all.
        // Every one of those properties is published on the main thread, so the
        // relay needs no hop.
        controller.locationProvider = { [weak self] in self?.location.current }
        controller.onCameraControlBias = { [weak self] bias in
            guard let self, abs(self.exposureBias - bias) > 0.01 else { return }
            self.exposureBias = bias
        }
        refreshCameraControls()
        tidyImportedPresets()

        // A preset saved from the editor appears in the camera's strip at once.
        NotificationCenter.default.publisher(for: .kaonaLooksChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reloadLooks() }
            .store(in: &cancellables)

        // Pro bought, restored or refunded: the looks are sorted again, and a
        // Pro look the camera may no longer use is let go of.
        NotificationCenter.default.publisher(for: .kaonaProChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reloadLooks() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .kaonaAccountNotice)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in self?.toast = note.userInfo?["message"] as? String }
            .store(in: &cancellables)

        // Something came from the account: the lists are read again, and the
        // settings taken up as they are after a relaunch.
        NotificationCenter.default.publisher(for: .kaonaAccountSynced)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self else { return }
                let what = note.userInfo as? [String: Bool] ?? [:]
                if what["recipes"] == true { self.recipes = RecipeStore.load() }
                if what["camera"] == true { self.restore() }
                if what["looks"] == true { self.reloadLooks() } else { self.syncSnapshot() }
            }
            .store(in: &cancellables)

        controller.onClipRecorded = { [weak self] url, info in
            self?.fileClip(at: url, info: info)
        }

        controller.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Camera failures reach the person holding the camera. Without this they
        // were written to a published property nothing observed.
        controller.$lastError
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] message in
                self?.toast = message
                self?.controller.clearError()
            }
            .store(in: &cancellables)

        // No interface sound while the microphone is held (see KaonaSounds).
        KaonaSounds.isAllowed = { [weak self] in !(self?.controller.isVideoMode ?? false) }

        controller.onStillCaptured = { [weak self] still in
            guard let self else { return }


            // The recipe comes from the frame, not from wherever the sliders stand
            // now. Developing a ProRAW takes long enough for one to have moved.
            let recipe = self.recipe(from: still.settings)
            let neutral = still.neutral

            // Off the main thread. Encoding is where the look is actually rendered -
            // the image arriving here is still a recipe - so this is the full
            // colour pipeline over the full frame, plus HEIF compression. At 48
            // megapixels that is four seconds, and it was running on the thread
            // that draws the viewfinder and answers every tap: the whole app froze
            // for the length of each save.
            //
            // Serial, so saves land in the library in the order they were taken
            // and only one full-resolution encode is in memory at a time.
            let options = self.saveOptions
            let started = CACurrentMediaTime()
            self.saveQueue.async {
            PhotoSaver.save(still, options: options, using: self.pipeline) { result in
                Diagnostics.log(String(format: "timing: saved %.2fs after development",
                                       CACurrentMediaTime() - started))
                self.controller.stillLeftDarkroom()
                // The last identifier is the rendered frame: neutral is written
                // first and the graded outputs follow it, so this picks the
                // photograph rather than its raw negative.
                var stored: ShotStore.Stored?
                if case let .success(identifiers) = result, let assetID = identifiers.last {
                    // The neutral is written first, so when it was kept it is the
                    // first identifier - and it is what the editor will reopen.
                    // The negative is kept here when the library was not given
                    // one, so a later edit still starts from the full capture.
                    stored = self.storeSidecar(neutral: neutral, assetID: assetID,
                                               neutralAssetID: options.neutral
                                                   ? identifiers.first : nil,
                                               raw: options.neutral ? nil : still.rawData,
                                               settings: recipe)
                }
                DispatchQueue.main.async {
                    switch result {
                    case let .success(identifiers):
                        if let stored {
                            self.record(stored)
                            self.landedShotID = stored.id
                        }
                        let n = identifiers.count
                        self.toast = n == 1 ? String(localized: "Saved") : String(localized: "Saved \(n) files")
                    case let .failure(error):
                        KaonaSounds.play(.error)
                        self.toast = error.localizedDescription
                    }
                }
            }
            }
        }
    }

    // MARK: - Persistence

    /// Settings survive a relaunch, because a look and a black point are a
    /// photographer's setup, not a per-session accident.
    private enum Key {
        static let look = "kaona.look"
        static let intensity = "kaona.intensity"
        static let grain = "kaona.grain"
        static let blackPoint = "kaona.blackPoint"
        static let halation = "kaona.halation"
        static let temperature = "kaona.temperature"
        static let tint = "kaona.tint"
        static let exposureBias = "kaona.exposureBias"
        static let grid = "kaona.grid"
        static let zebras = "kaona.zebras"
        static let peaking = "kaona.peaking"
        static let histogram = "kaona.histogram"
        static let vignette = "kaona.vignette"
        static let bokeh = "kaona.bokeh"
        static let lens = "kaona.lens"
        static let timer = "kaona.timer"
        static let aspect = "kaona.aspect"
        static let longExposure = "kaona.longExposure"
        static let night = "kaona.night"
        static let maxResolution = "kaona.maxResolution"
        static let saveNeutral = "kaona.save.neutral"
        static let saveLooked = "kaona.save.looked"
        static let saveFull = "kaona.save.full"
        static let saveCompressed = "kaona.save.compressed"
    }

    private var isRestoring = false

    private func persist() {
        guard !isRestoring else { return }
        let defaults = UserDefaults.standard
        defaults.set(selectedLookID, forKey: Key.look)
        defaults.set(intensity, forKey: Key.intensity)
        defaults.set(grain, forKey: Key.grain)
        defaults.set(blackPoint, forKey: Key.blackPoint)
        defaults.set(halation, forKey: Key.halation)
        defaults.set(temperature, forKey: Key.temperature)
        defaults.set(tint, forKey: Key.tint)
        defaults.set(exposureBias, forKey: Key.exposureBias)
        defaults.set(showsGrid, forKey: Key.grid)
        defaults.set(showsZebras, forKey: Key.zebras)
        defaults.set(showsPeaking, forKey: Key.peaking)
        defaults.set(showsHistogram, forKey: Key.histogram)
        defaults.set(vignette, forKey: Key.vignette)
        defaults.set(bokeh, forKey: Key.bokeh)
        defaults.set(lensCharacter, forKey: Key.lens)
        defaults.set(timerSeconds, forKey: Key.timer)
        defaults.set(aspect.rawValue, forKey: Key.aspect)
        defaults.set(longExposure.rawValue, forKey: Key.longExposure)
        defaults.set(nightSeconds, forKey: Key.night)
        defaults.set(maxResolution, forKey: Key.maxResolution)
        defaults.set(saveOptions.neutral, forKey: Key.saveNeutral)
        defaults.set(saveOptions.looked, forKey: Key.saveLooked)
        defaults.set(saveOptions.lookedFull, forKey: Key.saveFull)
        defaults.set(saveOptions.compressed, forKey: Key.saveCompressed)
    }

    /// Restores without writing back: the observers would otherwise persist each
    /// intermediate value as it is assigned.
    private func restore() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Key.intensity) != nil else { return }

        isRestoring = true
        defer { isRestoring = false }

        if let saved = LookCatalog.currentID(defaults.string(forKey: Key.look)),
           looks.contains(where: { $0.id == saved && !LookCatalog.isLocked($0) }) {
            selectedLookID = saved
        }
        intensity = defaults.float(forKey: Key.intensity)
        grain = defaults.float(forKey: Key.grain)
        blackPoint = defaults.float(forKey: Key.blackPoint)
        halation = defaults.float(forKey: Key.halation)
        temperature = defaults.float(forKey: Key.temperature)
        tint = defaults.float(forKey: Key.tint)
        exposureBias = defaults.float(forKey: Key.exposureBias)
        showsGrid = defaults.bool(forKey: Key.grid)
        showsZebras = defaults.bool(forKey: Key.zebras)
        showsPeaking = defaults.bool(forKey: Key.peaking)
        showsHistogram = defaults.bool(forKey: Key.histogram)
        vignette = defaults.float(forKey: Key.vignette)
        bokeh = defaults.float(forKey: Key.bokeh)
        lensCharacter = defaults.float(forKey: Key.lens)
        timerSeconds = defaults.integer(forKey: Key.timer)
        if let raw = defaults.string(forKey: Key.aspect),
           let value = AspectRatio(rawValue: raw) {
            aspect = value
        }
        // Night first, then the tripod exposure. The two clear each other through
        // their `didSet`, so whichever is restored last wins - and restoring night
        // last meant a saved tripod exposure was wiped on every launch by a
        // zero it was already consistent with.
        nightSeconds = defaults.integer(forKey: Key.night)
        if let value = LongExposure(rawValue: defaults.double(forKey: Key.longExposure)),
           value != .off {
            longExposure = value
        }
        maxResolution = defaults.bool(forKey: Key.maxResolution)

        Diagnostics.log(String(format:
            "restored: look %@ intensity %.2f grain %.2f black %+.2f halation %.2f",
            selectedLookID ?? "none", intensity, grain, blackPoint, halation))
        saveOptions.neutral = defaults.bool(forKey: Key.saveNeutral)
        saveOptions.looked = defaults.bool(forKey: Key.saveLooked)
        saveOptions.lookedFull = defaults.bool(forKey: Key.saveFull)
        saveOptions.compressed = defaults.bool(forKey: Key.saveCompressed)
    }

    /// What the hardware and the build actually resolved to, for the settings
    /// screen. Read at the moment it is asked for, never cached into a claim.
    var diagnostics: [(String, String)] {
        [("Capture format", controller.captureFormat.label),
         ("Sensor maximum", "\(controller.maxResolutionMP) MP"),
         ("Lenses", controller.availableZooms
            .map { $0 < 0.99 ? String(format: "%.1fx", $0) : "\(Int($0))x" }
            .joined(separator: " ")),
         ("Exposure range", String(format: "%.0f…%+.0f EV",
                                   controller.exposureBiasRange.lowerBound,
                                   controller.exposureBiasRange.upperBound)),
         ("Looks loaded", "\(looks.count)")]
    }

    /// Re-reads the catalogue after an import or a deletion. The selection is kept
    /// if it survived, and falls back rather than pointing at a look that is gone.
    /// Position in the Camera Control's list, where "None" comes first.
    private func lookIndex(for id: String?) -> Int {
        guard let id, let index = usableLooks.firstIndex(where: { $0.id == id }) else { return 0 }
        return index + 1
    }

    /// The looks that can be chosen as things stand: all of them with Pro, and
    /// all but Pro's without it.
    private var usableLooks: [Look] { looks.filter { !LookCatalog.isLocked($0) } }

    /// Builds the app's Camera Control entries from the looks as they stand.
    ///
    /// Main thread: the actions run there, and they change published state.
    func refreshCameraControls() {
        // Only the looks that can be used: the Camera Control has no way to show
        // a padlock, nor to open the Pro screen from under a fingertip.
        let usable = usableLooks
        let picker = AVCaptureIndexPicker(String(localized: "Look"), symbolName: "camera.filters",
                                          localizedIndexTitles: [String(localized: "None")] + usable.map(\.name))
        picker.selectedIndex = lookIndex(for: selectedLookID)
        picker.setActionQueue(.main) { [weak self] index in
            guard let self else { return }
            let id = index > 0 && index <= usable.count ? usable[index - 1].id : nil
            if self.selectedLookID != id { self.selectedLookID = id }
        }

        let slider = AVCaptureSlider(String(localized: "Intensity"), symbolName: "circle.lefthalf.filled",
                                     in: 0...100, step: 5)
        slider.localizedValueFormat = "%.0f%%"
        slider.value = intensity * 100
        slider.setActionQueue(.main) { [weak self] value in
            guard let self else { return }
            let next = value / 100
            if abs(self.intensity - next) > 0.001 { self.intensity = next }
        }

        lookPicker = picker
        intensitySlider = slider
        controller.setCameraControls([picker, slider])
    }

    func reloadLooks() {
        looks = LookCatalog.load(colorSpace: RenderPipeline.workingColorSpace)
        refreshCameraControls()
        // Gone, or one of Pro's looks without Pro any more.
        if let id = selectedLookID, !usableLooks.contains(where: { $0.id == id }) {
            selectedLookID = usableLooks.first?.id
        }
        syncSnapshot()
    }

    /// Imports any mix of `.cube` LUTs and Lightroom `.xmp` presets.
    ///
    /// Off the main thread: a preset is turned into a LUT by evaluating it at
    /// thirty-three cubed colours, and twenty-two presets at once is long enough to
    /// freeze the viewfinder if done where it draws.
    ///
    /// A preset also becomes a recipe under its own name, carrying the grain and
    /// vignette a LUT cannot hold - so choosing it gets the whole preset, not only
    /// its colour. What cannot be carried at all is named in the summary rather than
    /// left for the photographer to notice.
    func importLooks(from urls: [URL], failed: @escaping (String) -> Void) {
        importQueue.async { [weak self] in
            var cubes = 0
            var made: [Recipe] = []
            var leftBehind: [String: Int] = [:]
            var errors: [String] = []

            for url in urls {
                do {
                    if url.pathExtension.lowercased() == "xmp" {
                        let (id, preset) = try LookCatalog.importPreset(from: url)
                        made.append(Recipe(name: preset.name, lookID: id, intensity: 1,
                                           grain: Float(preset.grain), halation: 0,
                                           blackPoint: 0, temperature: 0, tint: 0,
                                           vignette: Float(preset.vignette)))
                        for item in preset.unsupported { leftBehind[item, default: 0] += 1 }
                    } else {
                        try LookCatalog.importCube(from: url)
                        cubes += 1
                    }
                } catch {
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }

            Diagnostics.log("import: \(made.count) presets, \(cubes) LUTs, "
                            + "\(errors.count) failed; not carried \(leftBehind)")

            DispatchQueue.main.async {
                guard let self else { return }
                self.reloadLooks()
                if !made.isEmpty {
                    // Replaced by name, as the look is: re-importing refreshes a
                    // preset instead of listing it twice.
                    let names = Set(made.map(\.name))
                    self.recipes.removeAll { names.contains($0.name) }
                    self.recipes.append(contentsOf: made)
                    RecipeStore.save(self.recipes)
                }

                var summary = [String]()
                if !made.isEmpty {
                    summary.append(made.count == 1 ? String(localized: "\(made.count) preset")
                                                   : String(localized: "\(made.count) presets"))
                }
                if cubes > 0 {
                    summary.append(cubes == 1 ? String(localized: "\(cubes) LUT")
                                              : String(localized: "\(cubes) LUTs"))
                }
                if !summary.isEmpty {
                    let missing = leftBehind.keys.sorted().joined(separator: ", ")
                    let imported = summary.count > 1
                        ? String(localized: "\(summary[0]) and \(summary[1])") : summary[0]
                    self.toast = missing.isEmpty
                        ? String(localized: "Imported \(imported)")
                        : String(localized: "Imported \(imported) - \(missing) not carried")
                }
                if !errors.isEmpty { failed(errors.joined(separator: "\n")) }
            }
        }
    }

    /// Imports whatever has been dropped into `Documents/Import`, then empties it.
    ///
    /// Files reach this app's picker only through the Files app, and presets tend
    /// to live on a computer. The drop folder is the other door: anything copied
    /// into it - from a Mac, over the debugging link - is imported at the next
    /// launch exactly as if it had been picked. Emptied afterwards, so the same
    /// file is never imported twice.
    func importDropFolder() {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Import", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil),
              !files.isEmpty
        else { return }
        let wanted = files.filter { ["xmp", "cube"].contains($0.pathExtension.lowercased()) }
        Diagnostics.log("import: \(wanted.count) files waiting in the drop folder")
        importLooks(from: wanted) { message in
            Diagnostics.log("import: \(message)")
        }
        importQueue.async {
            for file in files { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Once per launch, and cheap when there is nothing to do: presets imported
    /// before calibration existed are calibrated, and numbered presets are given
    /// two-digit numbers - "Preset 01", "Preset 01.1" ... "Preset 15" - so they
    /// stay in order everywhere, Files and Lightroom included.
    func tidyImportedPresets() {
        importQueue.async { [weak self] in
            let calibrated = LookCatalog.calibrateImported()
            DispatchQueue.main.async {
                guard let self else { return }
                if calibrated > 0 {
                    Diagnostics.log("calibration: \(calibrated) presets calibrated")
                    self.reloadLooks()
                }
                let pattern = try? NSRegularExpression(pattern: #"^Preset (\d)(\.\d+)?$"#)
                for look in self.looks where LookCatalog.isImported(id: look.id) {
                    let range = NSRange(look.name.startIndex..., in: look.name)
                    guard let match = pattern?.firstMatch(in: look.name, range: range),
                          let digit = Range(match.range(at: 1), in: look.name) else { continue }
                    let rest = Range(match.range(at: 2), in: look.name).map { String(look.name[$0]) } ?? ""
                    let renamed = "Preset 0" + look.name[digit] + rest
                    if let problem = self.renameLook(look.id, to: renamed) {
                        Diagnostics.log("presets: could not rename \(look.name) - \(problem)")
                    } else {
                        Diagnostics.log("presets: \(look.name) -> \(renamed)")
                    }
                }
            }
        }
    }

    // MARK: - Backup

    /// Presets, LUTs and recipes as one file, for the Files app or iCloud Drive.
    func makeBackup() -> Data? {
        let backup = KaonaBackup.current(looks: looks, recipes: recipes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        Diagnostics.log("backup: \(backup.looks.count) looks, \(backup.recipes.count) recipes")
        return try? encoder.encode(backup)
    }

    /// Restores a backup: its looks rebuilt, its recipes added - each replacing
    /// one of the same name. Returns what to tell the person.
    func restoreBackup(from url: URL, completion: @escaping (String) -> Void) {
        importQueue.async { [weak self] in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let data = try? Data(contentsOf: url),
                  let backup = try? decoder.decode(KaonaBackup.self, from: data)
            else {
                DispatchQueue.main.async { completion(String(localized: "That file is not a Kaona backup.")) }
                return
            }
            let looks = backup.restoreLooks()
            DispatchQueue.main.async {
                guard let self else { return }
                var merged = self.recipes.filter { existing in
                    !backup.recipes.contains { $0.name == existing.name }
                }
                merged.append(contentsOf: backup.recipes.map { recipe in
                    var current = recipe
                    current.lookID = LookCatalog.currentID(recipe.lookID)
                    return current
                })
                self.recipes = merged
                RecipeStore.save(merged)
                self.reloadLooks()
                self.tidyImportedPresets()
                Diagnostics.log("backup: restored \(looks) looks, \(backup.recipes.count) recipes")
                let recipes = backup.recipes.count
                let lookPart = looks == 1 ? String(localized: "\(looks) look") : String(localized: "\(looks) looks")
                let recipePart = recipes == 1 ? String(localized: "\(recipes) recipe")
                                              : String(localized: "\(recipes) recipes")
                completion(String(localized: "Restored \(lookPart) and \(recipePart)."))
            }
        }
    }

    /// Removes an imported look, and the recipes that were built on it - a recipe
    /// pointing at a look that no longer exists would quietly render as none.
    func deleteLook(_ id: String) {
        LookCatalog.removeImported(id: id)
        recipes.removeAll { $0.lookID == id }
        RecipeStore.save(recipes)
        if selectedLookID == id { selectedLookID = nil }
        reloadLooks()
    }

    /// Removes several imported looks at once, with their recipes: the list is
    /// read again once, not once per look.
    func deleteLooks(_ ids: [String]) {
        let gone = Set(ids)
        guard !gone.isEmpty else { return }
        for id in gone { LookCatalog.removeImported(id: id) }
        recipes.removeAll { recipe in recipe.lookID.map { gone.contains($0) } ?? false }
        RecipeStore.save(recipes)
        if let id = selectedLookID, gone.contains(id) { selectedLookID = nil }
        Diagnostics.log("presets: \(gone.count) imported looks deleted")
        reloadLooks()
    }

    /// Renames an imported look, carrying its recipes with it. Returns an error to
    /// show, or nil.
    func renameLook(_ id: String, to name: String) -> String? {
        let oldName = looks.first { $0.id == id }?.name
        do {
            let newID = try LookCatalog.rename(id: id, to: name)
            for index in recipes.indices where recipes[index].lookID == id {
                recipes[index].lookID = newID
                if recipes[index].name == oldName { recipes[index].name = newID }
            }
            RecipeStore.save(recipes)
            if selectedLookID == id { selectedLookID = newID }
            reloadLooks()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func importLUT(from url: URL) -> String? {
        do {
            try LookCatalog.importCube(from: url)
            reloadLooks()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Puts an imported picture into the session strip.
    ///
    /// Rendered through the same pipeline as a capture, so an import and a shot
    /// are the same kind of thing once they are in the grid.
    func addImported(_ image: CIImage) {
        let current = snapshotNow
        let pair = pipeline.processPair(image, source: .cameraPreview, settings: current)
        let recipe = recipe(from: current)

        PhotoSaver.saveSingle(pair.looked, using: pipeline) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case let .success(identifiers):
                    if let assetID = identifiers.last {
                        self.record(neutral: pair.neutral, assetID: assetID, settings: recipe)
                    }
                case let .failure(error):
                    self.toast = error.localizedDescription
                }
            }
        }
    }

    /// Writes one frame to the history and puts it at the head of the strip.
    /// One preview render, not two.
    ///
    /// The thumbnail is graded because that is what the grid must show, but it is
    /// 260 px and costs almost nothing. The stored preview is the **neutral** one;
    /// the graded version is rebuilt from it and the recipe when a frame is opened.
    /// Turns the settings a frame was rendered with back into a named recipe.
    ///
    /// The look's own `id` is read straight off it. Searching the catalogue for a
    /// matching object was both more work and less reliable: importing a cube
    /// while a frame develops rebuilds the catalogue, the identity stops matching,
    /// and the photograph would be filed as Neutral.
    private func recipe(from settings: RenderPipeline.Settings) -> Recipe {
        Recipe(name: activeRecipe?.name ?? String(localized: "Untitled"),
               lookID: settings.look?.id,
               intensity: settings.intensity,
               grain: settings.grain,
               halation: settings.halation,
               blackPoint: settings.blackPoint,
               temperature: settings.temperature,
               tint: settings.tint,
               vignette: settings.vignette,
               bokeh: settings.bokeh,
               lensCharacter: settings.lensCharacter,
               adaptive: settings.adaptive)
    }

    /// Renders and files the neutral sidecar - call off the main thread.
    ///
    /// It develops a reduced neutral from a full-resolution recipe, which is real
    /// GPU work, and used to run on the main thread straight after every save.
    private func storeSidecar(neutral: CIImage, assetID: String,
                              neutralAssetID: String? = nil,
                              graded: CIImage? = nil,
                              raw: Data? = nil,
                              video: ShotStore.VideoNote? = nil,
                              source: URL? = nil,
                              edit: ShotStore.EditRecord? = nil,
                              settings: Recipe) -> ShotStore.Stored? {
        guard let neutralData = pipeline.previewJPEG(from: neutral,
                                                     maxEdge: SettingsStore.previewEdge)
        else { return nil }
        let gradedData = graded.flatMap {
            pipeline.previewJPEG(from: $0, maxEdge: SettingsStore.previewEdge)
        }
        return ShotStore.write(assetID: assetID, neutralAssetID: neutralAssetID,
                               neutral: neutralData, graded: gradedData, raw: raw,
                               video: video, source: source, edit: edit, settings: settings)
    }

    /// Saves a clip to the library and lists it in the gallery.
    ///
    /// Clips were saved and then forgotten: the gallery lists what this app has
    /// a note for, and only photographs got one. The poster frame is taken
    /// before saving, since saving moves the file into the library.
    func fileClip(at url: URL, info: ClipInfo) {
        let kind = info.kind
        let recipe = currentAsRecipe()
        let location = self.location.current
        Task {
            let asset = AVURLAsset(url: url)
            let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1600, height: 1600)
            let poster = try? await generator.image(
                at: CMTime(seconds: min(0.5, duration / 2), preferredTimescale: 600)).image

            await MainActor.run {
                PhotoSaver.saveClip(at: url, location: location) { [weak self] assetID in
                    guard let self else { return }
                    guard let assetID else {
                        self.toast = String(localized: "Clip could not be saved")
                        if let source = info.source { try? FileManager.default.removeItem(at: source) }
                        return
                    }
                    self.toast = String(localized: "\(ClipKind.display(kind)) saved")
                    guard let poster else {
                        if let source = info.source { try? FileManager.default.removeItem(at: source) }
                        return
                    }
                    let note = ShotStore.VideoNote(duration: duration, kind: kind,
                                                   plan: info.plan, sourceRate: info.sourceRate)
                    self.saveQueue.async {
                        let stored = self.storeSidecar(neutral: CIImage(cgImage: poster),
                                                       assetID: assetID, video: note,
                                                       source: info.source,
                                                       settings: recipe)
                        DispatchQueue.main.async { if let stored { self.record(stored) } }
                    }
                }
            }
        }
    }

    /// For the editor and import paths, which are not in the shutter's way.
    private func record(neutral: CIImage, graded: CIImage? = nil, assetID: String,
                        settings: Recipe, edit: ShotStore.EditRecord? = nil) {
        if let stored = storeSidecar(neutral: neutral, assetID: assetID, graded: graded,
                                     edit: edit, settings: settings) {
            record(stored)
        }
    }

    /// Main thread only: publishes a stored shot.
    private func record(_ stored: ShotStore.Stored) {

        shots.insert(stored, at: 0)
        while shots.count > SettingsStore.sessionLimit { shots.removeLast() }
        ShotStore.trim(to: SettingsStore.sessionLimit)
        loadThumbnail(for: stored)
    }

    /// Asks Photos for one grid thumbnail.
    ///
    /// The answer is not published straight away. `.opportunistic` delivery calls
    /// back twice - once with something rough, once with the real thing - and
    /// thirty photographs therefore produced sixty assignments to a published
    /// dictionary in a burst, each one a SwiftUI invalidation on the thread drawing
    /// the viewfinder, all while the gallery sheet was mid-animation. Gathering
    /// them and flushing on a timer turns that burst into a few assignments.
    private func loadThumbnail(for shot: Shot) {
        PhotoLibrary.thumbnail(for: shot.assetID) { [weak self] image in
            guard let self, let image else { return }
            self.pendingThumbnailLock.withLock { self.pendingThumbnails[shot.id] = image }
            self.scheduleThumbnailFlush()
        }
    }

    private func scheduleThumbnailFlush() {
        let alreadyScheduled = pendingThumbnailLock.withLock { () -> Bool in
            defer { thumbnailFlushScheduled = true }
            return thumbnailFlushScheduled
        }
        guard !alreadyScheduled else { return }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            let batch = self.pendingThumbnailLock.withLock { () -> [String: UIImage] in
                defer { self.pendingThumbnails.removeAll(); self.thumbnailFlushScheduled = false }
                return self.pendingThumbnails
            }
            guard !batch.isEmpty else { return }
            self.thumbnails.merge(batch) { _, new in new }
        }
    }

    /// Re-reads the folder and asks the library for the pictures it names.
    ///
    /// Off the main thread: this lists a directory, decodes a JSON sidecar per
    /// entry and asks Photos which assets still exist. It ran synchronously both at
    /// launch and as the gallery sheet was animating in - the two moments least
    /// able to spare it.
    func refreshHistory() {
        historyQueue.async { [weak self] in
            let loaded = ShotStore.load(limit: SettingsStore.sessionLimit)
            DispatchQueue.main.async {
                guard let self else { return }
                self.shots = loaded
                self.thumbnails = self.thumbnails.filter { key, _ in
                    loaded.contains { $0.id == key }
                }
                loaded.forEach(self.loadThumbnail)
            }
        }
    }

    private var snapshotNow: RenderPipeline.Settings {
        snapshotLock.withLock { snapshot }
    }

    /// Renders the current scene through every look, small.
    ///
    /// Taken from the viewfinder rather than a fixed swatch: a look is a
    /// relationship between a transform and a subject, and judging one against a
    /// stock gradient tells you almost nothing about what it will do to the thing
    /// you are pointing at.
    /// Photo or video. The camera has to be reconfigured either way, because the
    /// microphone is attached only for video.
    var isVideoMode: Bool {
        get { controller.isVideoMode }
        set {
            guard controller.isVideoMode != newValue else { return }
            if controller.isRecording { controller.stopRecording() }
            controller.setVideoMode(newValue)
        }
    }

    func toggleRecording() {
        Haptics.tick()
        if controller.isRecording {
            controller.stopRecording()
        } else {
            controller.startRecording()
        }
    }

    /// The cards in the look picker: one photograph, the same for every look.
    ///
    /// They were rendered from the latest photograph, or the viewfinder - the
    /// photographer's own scene, but a different one every time, and often a
    /// dull one, which made two looks hard to tell apart and a look hard to
    /// judge at all. A single, ordinary daylight landscape - sky, water, green,
    /// warm wood, no grading of its own - shows what each look does to the same
    /// colours. (Photograph: Hassan Anayi, Unsplash License.)
    ///
    /// Rendered once per set of looks, at the cards' size, and cached.
    func refreshLookPreviews() {
        guard !lookPreviewsInFlight else { return }
        let fullKey = "sample:" + looks.map(\.id).joined(separator: ",")
        guard fullKey != lookPreviewKey || lookPreviews.isEmpty else { return }
        guard let url = Bundle.main.url(forResource: "LookSample", withExtension: "jpg"),
              let sample = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
        else {
            Diagnostics.log("look cards: the sample photograph is missing from the bundle")
            return
        }
        lookPreviewsInFlight = true
        let side: CGFloat = 174
        let scale = side / max(sample.extent.width, sample.extent.height, 1)
        let small = sample.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let looks = self.looks
        let pipeline = self.pipeline

        lookPreviewQueue.async { [weak self] in
            var rendered: [String: UIImage] = [:]
            for look in looks {
                var settings = RenderPipeline.Settings.neutral
                settings.look = look
                settings.intensity = 1
                settings.cropsToAspect = false
                settings.takeDetail(from: look)
                let out = pipeline.process(small, source: .cameraPreview, settings: settings)
                if let image = pipeline.thumbnail(from: out, maxEdge: side) {
                    rendered[look.id] = image
                }
            }
            // The sample as it is, for the Neutral card.
            if let plain = pipeline.thumbnail(from: small, maxEdge: side) {
                rendered[""] = plain
            }
            DispatchQueue.main.async {
                self?.lookPreviews = rendered
                self?.lookPreviewKey = fullKey
                self?.lookPreviewsInFlight = false
            }
        }
    }

    /// Files a photograph the editor produced: the frame it was graded from, the
    /// edit as rendered, and the editor's settings.
    ///
    /// It used to file the camera's settings of the moment, so opening the edit
    /// re-graded its neutral with whatever look the viewfinder happened to have -
    /// the grid showed the edit, the photograph did not.
    /// Gives several photographs one look, each re-developed from its original.
    ///
    /// One at a time, on a background queue: a 48 MP negative is a few hundred
    /// megabytes once developed, and two side by side is how a phone runs out of
    /// memory. Each result is a new photograph, filed like an edit, so the
    /// originals are never touched.
    func applyLook(_ look: Look?, intensity: Float, to targets: [Shot]) {
        let photos = targets.filter { !$0.isVideo }
        guard !photos.isEmpty, batchProgress == nil else { return }
        batchProgress = (0, photos.count)
        let looks = self.looks
        let pipeline = self.pipeline
        let started = CACurrentMediaTime()
        Diagnostics.log("batch: \(look?.name ?? "Neutral") at \(Int(intensity * 100))% "
                        + "on \(photos.count) photos")
        // Time to finish if the app is left while it works.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Applying a look")
        Task.detached(priority: .userInitiated) { [weak self] in
            defer { Task { @MainActor in UIApplication.shared.endBackgroundTask(background) } }
            var saved = 0
            for (index, shot) in photos.enumerated() {
                guard let opened = await ShotOriginal.open(shot, pipeline: pipeline) else { continue }
                var settings = shot.settings?.settings(resolving: looks) ?? RenderPipeline.Settings()
                settings.look = look
                settings.intensity = look == nil ? 0 : intensity
                settings.takeDetail(from: look)
                settings.cropsToAspect = false
                settings.adaptive = AdaptiveBase.applies(to: look)
                    ? pipeline.adaptiveCorrection(for: opened.image, kind: opened.kind) : nil
                let processed = pipeline.process(opened.image, source: opened.kind, settings: settings)

                var neutralSettings = RenderPipeline.Settings.neutral
                neutralSettings.cropsToAspect = false
                let neutral = opened.kind == .neutralRAW
                    ? pipeline.process(opened.image, source: .neutralRAW, settings: neutralSettings)
                    : opened.image

                let assetID: String? = await withCheckedContinuation { continuation in
                    PhotoSaver.saveSingle(processed, using: pipeline) { result in
                        if case let .success(ids) = result {
                            continuation.resume(returning: ids.last)
                        } else {
                            continuation.resume(returning: nil)
                        }
                    }
                }
                if let assetID {
                    saved += 1
                    let result = PhotoEditor.Result(neutral: neutral, graded: processed,
                                                    settings: settings, assetID: assetID)
                    await MainActor.run { self?.recordEdit(result) }
                }
                await MainActor.run { self?.batchProgress = (index + 1, photos.count) }
            }
            Diagnostics.log(String(format: "batch: %d of %d saved in %.1f s",
                                   saved, photos.count, CACurrentMediaTime() - started))
            await MainActor.run {
                self?.batchProgress = nil
                self?.batchFinished = saved
                KaonaSounds.play(saved > 0 ? .done : .error)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                    if self?.batchFinished == saved { self?.batchFinished = nil }
                }
                self?.toast = saved == 1 ? String(localized: "\(saved) photo saved")
                                         : String(localized: "\(saved) photos saved")
            }
        }
    }

    func recordEdit(_ edit: PhotoEditor.Result) {
        let editRecord = edit.state.map { ShotStore.EditRecord(state: $0, source: edit.source) }
        let recipe = recipe(from: edit.settings)
        guard let id = edit.replacesShotID else {
            record(neutral: edit.neutral, graded: edit.graded, assetID: edit.assetID,
                   settings: recipe, edit: editRecord)
            return
        }
        // Updated in place: the same entry, with its new render and settings.
        let pipeline = self.pipeline
        saveQueue.async { [weak self] in
            let graded = pipeline.previewJPEG(from: edit.graded, maxEdge: SettingsStore.previewEdge)
            ShotStore.updateEdit(id: id, graded: graded, settings: recipe, edit: editRecord)
            DispatchQueue.main.async {
                guard let self, let index = self.shots.firstIndex(where: { $0.id == id }) else { return }
                self.shots[index].settings = recipe
                self.shots[index].edit = editRecord
                self.loadThumbnail(for: self.shots[index])
            }
        }
    }

    /// Whether the library can be read at all. The grid is empty without it, and an
    /// empty grid with no explanation reads as "you have taken no photographs"
    /// rather than as "this app is not allowed to look".
    var canReadLibrary: Bool { PhotoLibrary.isReadable }

    /// After a clip was re-cut in the gallery: its note, and its thumbnail,
    /// whose first frame may have changed.
    func updateClip(_ shot: Shot, note: ShotStore.VideoNote) {
        ShotStore.updateVideo(id: shot.id, note: note)
        if let index = shots.firstIndex(where: { $0.id == shot.id }) {
            shots[index].video = note
            loadThumbnail(for: shots[index])
        }
    }

    func removeShot(_ shot: Shot) {
        ShotStore.delete(id: shot.id)
        Starred.set(shot.id, false)
        shots.removeAll { $0.id == shot.id }
    }



    var selectedLook: Look? {
        looks.first { $0.id == selectedLookID }
    }

    // MARK: - Recipes

    /// Snapshots the current rendering under a name.
    func saveRecipe(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let recipe = Recipe(name: trimmed,
                            lookID: selectedLookID,
                            intensity: intensity,
                            grain: grain,
                            halation: halation,
                            blackPoint: blackPoint,
                            temperature: temperature,
                            tint: tint,
                            vignette: vignette,
                            bokeh: bokeh,
                            lensCharacter: lensCharacter)
        recipes.append(recipe)
        RecipeStore.save(recipes)
        activeRecipeID = recipe.id
        Haptics.selection()
    }

    /// Applies one in a single pass.
    ///
    /// `isRestoring` doubles as a write guard here: without it each assignment
    /// below would fire `syncSnapshot`, so recalling one recipe would rebuild the
    /// render settings seven times and rewrite the defaults seven times.
    func applyRecipe(_ recipe: Recipe) {
        isRestoring = true
        if let id = recipe.lookID, let look = looks.first(where: { $0.id == id }) {
            if LookCatalog.isLocked(look) {
                // One of Pro's looks, without Pro: the rest of the recipe still
                // applies, as it does when the look is gone.
                Diagnostics.log("recipe '\(recipe.name)': look '\(id)' needs Pro")
            } else {
                selectedLookID = id
            }
        } else if recipe.lookID == nil {
            selectedLookID = nil
        } else {
            // The look it names has been deleted. The rest of the recipe still
            // applies, and saying so beats silently substituting another look.
            Diagnostics.log("recipe '\(recipe.name)': look '\(recipe.lookID ?? "")' is gone")
        }
        intensity = recipe.intensity
        grain = recipe.grain
        halation = recipe.halation
        blackPoint = recipe.blackPoint
        temperature = recipe.temperature
        tint = recipe.tint
        vignette = recipe.vignette
        bokeh = recipe.bokeh
        lensCharacter = recipe.lensCharacter
        isRestoring = false

        activeRecipeID = recipe.id
        syncSnapshot()
        Haptics.selection()
    }

    func deleteRecipe(_ recipe: Recipe) {
        recipes.removeAll { $0.id == recipe.id }
        RecipeStore.save(recipes)
        if activeRecipeID == recipe.id { activeRecipeID = nil }
    }

    /// Overwrites a recipe with wherever the controls stand now.
    func updateRecipe(_ recipe: Recipe) {
        guard let index = recipes.firstIndex(where: { $0.id == recipe.id }) else { return }
        recipes[index] = Recipe(id: recipe.id,
                                name: recipe.name,
                                lookID: selectedLookID,
                                intensity: intensity,
                                grain: grain,
                                halation: halation,
                                blackPoint: blackPoint,
                                temperature: temperature,
                                tint: tint,
                                vignette: vignette,
                                bokeh: bokeh,
                                lensCharacter: lensCharacter)
        RecipeStore.save(recipes)
        activeRecipeID = recipe.id
        Haptics.selection()
    }

    /// The controls as they stand, in the shape a recipe takes. Named after the
    /// active recipe when there is one, so a photograph carries the name of the
    /// treatment it was made with rather than an anonymous list of numbers.
    func currentAsRecipe(named name: String? = nil) -> Recipe {
        Recipe(name: name ?? activeRecipe?.name ?? String(localized: "Untitled"),
               lookID: selectedLookID,
               intensity: intensity,
               grain: grain,
               halation: halation,
               blackPoint: blackPoint,
               temperature: temperature,
               tint: tint,
               vignette: vignette,
               bokeh: bokeh,
               lensCharacter: lensCharacter)
    }

    /// Adopts a stored frame's settings as a new named recipe.
    func adoptRecipe(_ recipe: Recipe, named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var copy = recipe
        copy.id = UUID()
        copy.name = trimmed.isEmpty ? recipe.name : trimmed
        recipes.append(copy)
        RecipeStore.save(recipes)
        applyRecipe(copy)
    }

    var activeRecipe: Recipe? {
        recipes.first { $0.id == activeRecipeID }
    }

    private func matches(_ recipe: Recipe) -> Bool {
        recipe.lookID == selectedLookID
            && abs(recipe.intensity - intensity) < 0.001
            && abs(recipe.grain - grain) < 0.001
            && abs(recipe.halation - halation) < 0.001
            && abs(recipe.blackPoint - blackPoint) < 0.001
            && abs(recipe.temperature - temperature) < 0.001
            && abs(recipe.tint - tint) < 0.001
            && abs(recipe.vignette - vignette) < 0.001
            && abs(recipe.bokeh - bokeh) < 0.001
            && abs(recipe.lensCharacter - lensCharacter) < 0.001
    }

    private func syncSnapshot() {
        var next = RenderPipeline.Settings(look: selectedLook,
                                           intensity: intensity,
                                           grain: grain,
                                           halation: halation,
                                           blackPoint: blackPoint,
                                           aspect: aspect,
                                           cropsToAspect: true,
                                           temperature: temperature,
                                           tint: tint,
                                           vignette: vignette,
                                           bokeh: bokeh,
                                           lensCharacter: lensCharacter)
        next.takeDetail(from: selectedLook)
        snapshotLock.withLock { snapshot = next }
        persist()

        // Hand-moved controls no longer match the named recipe, so the name goes.
        if !isRestoring, let recipe = activeRecipe, !matches(recipe) {
            activeRecipeID = nil
        }
    }

    // MARK: - Exposure

    var shutterSeconds: Double {
        let range = controller.shutterRange
        // Exponential mapping: a linear slider over shutter speed is unusable,
        // since the useful range spans four or five orders of magnitude.
        let logLow = log(range.lowerBound)
        let logHigh = log(min(range.upperBound, 1.0))
        return exp(logLow + (logHigh - logLow) * shutterPosition)
    }

    var shutterLabel: String {
        let s = shutterSeconds
        return s >= 1 ? String(format: "%.1fs", s) : "1/\(Int((1 / s).rounded()))"
    }

    /// Switches between the meter and the photographer, starting manual from
    /// what the meter had chosen so the picture does not jump.
    func toggleManualExposure() {
        Haptics.selection()
        if !manualExposure, let current = controller.currentExposure() {
            iso = current.iso
            let range = controller.shutterRange
            let logLow = log(range.lowerBound)
            let logHigh = log(min(range.upperBound, 1.0))
            if logHigh > logLow {
                shutterPosition = min(max((log(current.seconds) - logLow) / (logHigh - logLow), 0), 1)
            }
        }
        manualExposure.toggle()
        applyExposure()
    }

    func applyExposure() {
        if manualExposure {
            controller.setManualExposure(iso: iso, shutterSeconds: shutterSeconds)
        } else {
            controller.setAutoExposure()
        }
    }

    /// 24 mm is the main camera 35 mm-equivalent on this hardware; the other
    /// lenses are that scaled by their multiplier. Derived, not read from the
    /// sensor, so treat it as the label a photographer expects rather than truth.
    var focalLengthLabel: String {
        "\(Int((24 * controller.currentZoom).rounded()))mm"
    }

    func cycleAspect() {
        let all = AspectRatio.allCases
        let index = all.firstIndex(of: aspect) ?? 0
        aspect = all[(index + 1) % all.count]
    }

    /// Pinch. Bounded by the lens buttons on offer, so a two-finger drag cannot
    /// wander into digital zoom the hardware never advertised.
    /// Pinch runs to the hardware ceiling, not to the last lens button.
    ///
    /// Past the telephoto it is digital enlargement, which is a legitimate thing to
    /// want and a dishonest thing to advertise - so it is reachable by pinching and
    /// never offered as a button.
    func pinchZoom(_ multiplier: CGFloat) {
        let low = controller.availableZooms.min() ?? 1
        let high = max(controller.maxZoom, controller.availableZooms.max() ?? 1)
        controller.setContinuousZoom(min(max(multiplier, low), high))
    }

    func toggleCamera() {
        Haptics.selection()
        controller.toggleCameraPosition()
    }

    /// Off, then automatic, then forced - the order a photographer expects, and
    /// filtered to what this camera actually offers so the front one does not
    /// advertise a flash it has only as a screen.
    func cycleFlash() {
        let offered: [AVCaptureDevice.FlashMode] = [.off, .auto, .on]
            .filter { controller.flashModes.contains($0) }
        guard !offered.isEmpty else { return }

        let index = offered.firstIndex(of: controller.flashMode) ?? 0
        controller.flashMode = offered[(index + 1) % offered.count]
        Haptics.selection()
    }

    var flashLabel: String {
        switch controller.flashMode {
        case .on: return String(localized: "ON")
        case .auto: return String(localized: "AUTO")
        default: return String(localized: "OFF")
        }
    }

    func cycleCaptureFormat() {
        Haptics.selection()
        controller.prefersProcessed.toggle()
    }

    func toggleMacro() {
        Haptics.selection()
        controller.setMacro(!controller.isMacro)
    }

    func selectZoom(_ multiplier: CGFloat) {
        Haptics.selection()
        controller.setZoom(multiplier)
    }

    func applyFocus() {
        if manualFocus {
            controller.setFocus(lensPosition: focusPosition)
        } else {
            controller.resetFocusToAuto()
        }
    }

    func shutter() {
        guard countdown == 0 else { return }
        Haptics.shutter()

        guard timerSeconds > 0 else {
            fire()
            return
        }
        countdown = timerSeconds
        tickCountdown()
    }

    private func tickCountdown() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.countdown > 0 else { return }
            self.countdown -= 1
            if self.countdown <= 0 {
                Haptics.shutter()
                self.fire()
            } else {
                Haptics.tick()
                self.tickCountdown()
            }
        }
    }

    private func fire() {
        // The suite's shutter, at the moment the frame is taken - after the
        // timer, not at the press - and only where it replaces the system's.
        if controller.replacesShutterSound { KaonaSounds.play(.shutter) }
        if nightSeconds > 0 {
            // The same full-resolution path as a rested exposure. What differs is
            // only what limits one frame - the hand rather than the sensor.
            controller.captureStackedStill(seconds: Double(nightSeconds),
                                           handheldShake: level.shake)
        } else if longExposure != .off {
            controller.captureStackedStill(seconds: longExposure.seconds)
        } else {
            controller.capturePhoto()
        }
    }
}
