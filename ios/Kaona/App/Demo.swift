#if DEBUG
import CoreImage
import CoreLocation
import ImageIO
import SwiftUI

/// The App Store screenshots, made in the Simulator.
///
/// The Simulator has no camera, so a photograph stands in for it: shown in the
/// viewfinder through the same pipeline as a camera frame, and, for the
/// gallery, developed and filed through the same path as a stacked still - the
/// look, the library, the sidecar - with the place it is said to have been
/// taken. What the screenshots show is therefore what Kaona does to a picture,
/// not a mock-up of it.
///
/// Off unless the app is launched with `-KaonaDemo YES`, and compiled into debug
/// builds only. The photographs are read from `Documents/Demo`. Arguments:
///
/// - `-KaonaDemoFrame name.jpg`: the photograph in the viewfinder;
/// - `-KaonaDemoSeed YES`: files every photograph listed in `seed.json`;
/// - `-KaonaDemoScene`: where the app opens - `looks`, `manual`, `gallery`,
///   `map`, `photo`, `editor-wand`, `editor-curves`, `editor-colour`,
///   `editor-erase` (a stroke being painted) or `editor-erased` (filled);
/// - `-KaonaDemoShot n`: which photograph of the gallery, newest first;
/// - `-KaonaDemoEditorLook id`: the look picked in the editor;
/// - `-KaonaDemoDial shutter|iso|focus`: the manual dial shown;
/// - `-KaonaDemoStroke "x,y;x,y;..."`: the eraser's stroke, as fractions of
///   the photograph from its top left corner.
enum Demo {
    static var isOn: Bool { defaults.bool(forKey: "KaonaDemo") }
    static var scene: String { defaults.string(forKey: "KaonaDemoScene") ?? "" }
    static var shotIndex: Int { defaults.integer(forKey: "KaonaDemoShot") }
    static var seeding: Bool { defaults.bool(forKey: "KaonaDemoSeed") }
    static var opensEditor: Bool { scene.hasPrefix("editor") }
    /// The look chosen in the editor, as a person would tap it.
    static var editorLook: String? { defaults.string(forKey: "KaonaDemoEditorLook") }

    static var dial: CameraScreen.ManualDial {
        switch defaults.string(forKey: "KaonaDemoDial") {
        case "iso": return .iso
        case "focus": return .focus
        default: return .shutter
        }
    }

    static var stroke: [CGPoint] {
        (defaults.string(forKey: "KaonaDemoStroke") ?? "")
            .split(separator: ";")
            .compactMap { pair in
                let xy = pair.split(separator: ",")
                    .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                return xy.count == 2 ? CGPoint(x: xy[0], y: xy[1]) : nil
            }
    }

    /// The photograph in the viewfinder, at the size the camera's frames are
    /// reduced to before the pipeline sees them.
    static func frame() -> CIImage? {
        image(named: defaults.string(forKey: "KaonaDemoFrame") ?? "frame.jpg", maxEdge: 1600)
    }

    /// Decoded once, upright: a file-backed image would be decoded again for
    /// every frame.
    static func image(named name: String, maxEdge: CGFloat) -> CIImage? {
        let url = folder.appendingPathComponent(name)
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        else {
            Diagnostics.log("demo: cannot read \(name)")
            return nil
        }
        return CIImage(cgImage: decoded)
    }

    /// One photograph to file: which look it was taken with, and where.
    struct Seed: Decodable {
        let file: String
        let look: String?
        let intensity: Float?
        let latitude: Double
        let longitude: Double
    }

    static func seeds() -> [Seed] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("seed.json")) else {
            return []
        }
        do {
            return try JSONDecoder().decode([Seed].self, from: data)
        } catch {
            Diagnostics.log("demo: seed.json - \(error.localizedDescription)")
            return []
        }
    }

    /// The stand-in camera's clock.
    nonisolated(unsafe) static var timer: DispatchSourceTimer?

    private static var defaults: UserDefaults { .standard }

    private static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Demo")
    }
}

extension CameraController {
    /// One frame of the stand-in photograph, through the same steps as a frame
    /// from the camera.
    func demoFrame(_ image: CIImage) {
        guard let onPreviewFrame else { return }
        var frameSettings = settingsProvider()
        if AdaptiveBase.applies(to: frameSettings.look) {
            if liveAdaptive == nil { liveAdaptive = pipeline.adaptiveCorrection(forBase: image) }
            frameSettings.adaptive = liveAdaptive
        } else {
            liveAdaptive = nil
        }
        let processed = pipeline.process(image, source: .cameraPreview, settings: frameSettings)
        updateLookCardFrame(from: image)
        updatePreviewMean(from: processed)
        updateHistogram(from: processed)
        onPreviewFrame(decorate(processed))
    }

    /// A photograph developed as a stacked still is - the same pair, the same
    /// hand-over - and filed by whatever files a capture.
    func demoStill(_ image: CIImage, settings: RenderPipeline.Settings, location: CLLocation) {
        let pair = pipeline.processPair(image, source: .cameraPreview, settings: settings)
        let metadata: [String: Any] = [
            kCGImagePropertyGPSDictionary as String: LocationProvider.gpsDictionary(for: location),
        ]
        var still = StillResult(rawData: nil,
                                neutral: pair.neutral,
                                looked: pair.looked,
                                metadata: metadata,
                                disparity: nil,
                                settings: settings)
        still.location = location
        DispatchQueue.main.async { self.onStillCaptured?(still) }
    }
}

extension CameraViewModel {
    /// Fills the gallery from `seed.json`, one photograph after another, each
    /// with its own look - chosen the way a person would choose it, in the
    /// strip, before the shutter.
    func demoSeed() {
        let seeds = Demo.seeds()
        guard !seeds.isEmpty else {
            Diagnostics.log("demo: nothing to seed")
            return
        }
        let chosenLook = selectedLookID
        let chosenIntensity = intensity
        Diagnostics.log("demo: seeding \(seeds.count) photographs")
        Task { @MainActor in
            for seed in seeds {
                guard let image = Demo.image(named: seed.file, maxEdge: 4032) else { continue }
                if let look = seed.look { selectedLookID = look }
                intensity = seed.intensity ?? chosenIntensity
                controller.demoStill(image,
                                     settings: controller.settingsProvider(),
                                     location: CLLocation(latitude: seed.latitude,
                                                          longitude: seed.longitude))
                // The saves are serial anyway; this keeps one photograph in
                // memory at a time.
                try? await Task.sleep(for: .seconds(3))
            }
            selectedLookID = chosenLook
            intensity = chosenIntensity
            Diagnostics.log("demo: seeded")
        }
    }
}

extension CameraScreen {
    /// Opens what the scene asks for, once the camera is up.
    func runDemo() {
        guard Demo.isOn else { return }
        if Demo.seeding { model.demoSeed() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            switch Demo.scene {
            case "looks":
                withAnimation(.easeOut(duration: 0.18)) { showsPanel = true }
            case "manual":
                if !model.manualExposure { model.toggleManualExposure() }
                manualDial = Demo.dial
            case "gallery", "map", "photo":
                showsGallery = true
            case let scene where scene.hasPrefix("editor"):
                showsGallery = true
            default:
                break
            }
        }
    }

    /// The step after the gallery: the map, or a photograph.
    func runDemoInGallery() async {
        guard Demo.isOn else { return }
        try? await Task.sleep(for: .seconds(1.2))
        if Demo.scene == "map" {
            showsPhotoMap = true
        } else if Demo.scene == "photo" || Demo.opensEditor,
                  model.shots.indices.contains(Demo.shotIndex) {
            selectedShot = model.shots[Demo.shotIndex]
        }
    }
}
#endif
