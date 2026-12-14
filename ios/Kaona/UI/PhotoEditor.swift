import CoreImage
import QuartzCore
import SwiftUI

/// Re-grades one image: a frame from this session, or one imported from the
/// library.
///
/// Every adjustment - the Basic sliders, the point curves, the colour bands, Auto -
/// is expressed as settings on a Lightroom preset and baked into a LUT, because
/// that engine already exists here and evaluates any combination of them in one
/// pass. With a preset selected, its own settings are the starting point. With one
/// of this app's looks, the adjustments are laid over that look. With none, they
/// start from nothing. The tools are the same in all three cases.
///
/// The preview is rendered at screen size rather than at the source's own size.
/// Dragging a slider across a 48 MP frame would render 48 million pixels per
/// touch event; the full resolution is used once, at save.
struct PhotoEditor: View {
    let source: CIImage
    /// A developed DNG needs the house curve the pipeline applies to raw; a
    /// rendered image already has it and must not get it twice.
    var sourceKind: RenderPipeline.Source = .cameraPreview
    let pipeline: RenderPipeline
    let looks: [Look]
    /// Nil for a full-resolution source, set when the source is a retained
    /// preview so the limit can be stated instead of discovered.
    let originNote: String?
    /// Called with the source it was graded from and the identifier of what was
    /// written, so the app can list its own work.
    var onSaved: ((Result) -> Void)?
    /// Where the source came from, recorded with the edit so it can be reopened.
    var editSource = ShotStore.EditSource()
    /// The settings an earlier edit was left with, to carry on from.
    var initialState: EditState? = nil
    /// An earlier edit being changed: saving updates that photograph in place
    /// instead of adding another.
    var replacing: ShotStore.Stored? = nil

    /// What a save hands back, for the gallery's own record of the photograph.
    struct Result {
        /// The frame the edit was graded from.
        let neutral: CIImage
        /// The edit as it was written to the library.
        let graded: CIImage
        let settings: RenderPipeline.Settings
        let assetID: String
        /// Everything needed to reopen the edit as it was left.
        var state: EditState? = nil
        var source = ShotStore.EditSource()
        /// Set when an earlier edit was updated rather than a new one written.
        var replacesShotID: String? = nil
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = Store.shared
    @State private var showsPro = false

    @State private var lookID: String?
    @State private var intensity: Float = 1.0
    @State private var grain: Float = 0.0
    @State private var halation: Float = 0.0
    @State private var blackPoint: Float = 0.0
    @State private var temperature: Float = 0.0
    @State private var tint: Float = 0.0
    @State private var vignette: Float = 0.0
    @State private var lensCharacter: Float = 0.0

    /// Lightroom settings as currently adjusted - Basic panel and HSL.
    @State private var values: [String: Double] = [:]
    /// Point curves as currently shaped, Master / Red / Green / Blue.
    @State private var curves: [String: [LightroomPreset.Point]] = [:]
    @State private var curveChannel = "Master"
    @State private var colourBand = "Orange"
    /// The wand: on or off, how strongly, what it suggested, and what it has
    /// added to each slider so far - so turning it down or off takes back
    /// exactly that, and leaves whatever was moved by hand.
    @State private var wandOn = false
    @State private var wandStrength: Double = 1
    @State private var wandSuggestion: MagicWand.Suggestion?
    @State private var wandApplied: [String: Double] = [:]
    /// The Master curve before the wand set its own, and the one it set - so
    /// turning it off puts the first back unless the curve was changed since.
    @State private var wandCurveBase: [LightroomPreset.Point]?
    @State private var wandCurveSet: [LightroomPreset.Point]?

    /// The adjustments baked into a small LUT for the preview.
    @State private var adjustedLook: Look?
    @State private var tab = Tab.adjust
    @State private var bakeWork: DispatchWorkItem?

    @State private var preview: UIImage?
    @State private var original: UIImage?
    /// The adaptive base for this photograph, measured once from its neutral.
    @State private var adaptive: AdaptiveCorrection?
    @State private var comparing = false
    @State private var showsControls = true
    @State private var isSaving = false
    /// Saved: the button shows the kit's check before the editor closes.
    @State private var savedCheck = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var saveFailures = 0
    @State private var message: String?

    /// Framing: turns, straightening, aspect, zoom and position.
    @State private var crop = CropState()
    @State private var dragStartShift: CGSize?
    @State private var photoSize: CGSize = .zero

    /// Edit history. A state is recorded once the controls have been still for a
    /// moment, so a slider drag is one step rather than a hundred.
    @State private var undoStack: [EditState] = []
    @State private var redoStack: [EditState] = []
    @State private var committed: EditState?
    @State private var commitWork: DispatchWorkItem?
    /// Set when a restored state changes the look, so the change does not reset
    /// every slider to the look's defaults as choosing a look normally does.
    @State private var keepValuesOnLookChange = false

    @State private var namingPreset = false
    @State private var presetName = ""

    /// The eraser: the strokes as drawn, in order, and what each one left -
    /// worked out one after another, each over the photograph as the ones
    /// before it left it.
    @State private var erase: [EraseStroke] = []
    @State private var erasePatches: [ErasePatch] = []
    @State private var eraseWorking = false
    /// Painting instead of tapping and holding.
    @State private var erasing = false
    /// The stroke under the finger, and the last one until it is done, in the
    /// photo area's points.
    @State private var liveStroke: [CGPoint] = []
    @State private var pendingStroke: [CGPoint]?
    /// The brush's radius, in points on the screen.
    @AppStorage("kaona.erase.brush") private var brushSize: Double = 22

    /// One stroke and what it left. Nil when it could not be filled.
    private struct ErasePatch {
        let stroke: EraseStroke
        let image: CIImage?
    }

    enum Tab: String, CaseIterable {
        case adjust = "Adjust", curves = "Curves", colour = "Colour", crop = "Crop",
             finish = "Finish"
    }

    /// Everything an edit consists of, for undo and for copying between photos.
    struct EditState: Equatable, Codable {
        var lookID: String?
        var intensity: Float
        var grain: Float
        var halation: Float
        var blackPoint: Float
        var temperature: Float
        var tint: Float
        var vignette: Float
        var lensCharacter: Float
        var values: [String: Double]
        var curves: [String: [LightroomPreset.Point]]
        var crop: CropState
        /// Optional, so edits saved before the eraser existed still open.
        var erase: [EraseStroke]? = nil
    }

    /// Settings copied from one photograph, for pasting onto the next. Kept for
    /// as long as the app runs, which is how long a batch of edits lasts.
    private enum Clipboard { static var state: EditState? }

    enum CropRatio: String, CaseIterable, Codable {
        case original = "Original", square = "1:1", fourFive = "4:5", threeFour = "3:4",
             twoThree = "2:3", nineSixteen = "9:16"

        /// Width over height, held upright. Nil keeps the photograph's own.
        var portrait: CGFloat? {
            switch self {
            case .original: return nil
            case .square: return 1
            case .fourFive: return 4.0 / 5.0
            case .threeFour: return 3.0 / 4.0
            case .twoThree: return 2.0 / 3.0
            case .nineSixteen: return 9.0 / 16.0
            }
        }
    }

    struct CropState: Equatable, Codable {
        /// Quarter turns, anticlockwise counted negative.
        var turns = 0
        /// Fine straightening, in degrees, clockwise positive.
        var straighten: Double = 0
        var ratio = CropRatio.original
        /// Nil follows the photograph; true or false forces the ratio's way round.
        var landscape: Bool?
        /// 1 is the largest frame that fits; more is tighter.
        var scale: Double = 1
        /// Where the frame sits, in source pixels from the centre.
        var shift: CGSize = .zero

        var isIdentity: Bool {
            turns % 4 == 0 && abs(straighten) < 0.01 && ratio == .original
                && scale <= 1.0001 && shift == .zero && landscape == nil
        }
    }

    private var currentState: EditState {
        EditState(lookID: lookID, intensity: intensity, grain: grain, halation: halation,
                  blackPoint: blackPoint, temperature: temperature, tint: tint,
                  vignette: vignette, lensCharacter: lensCharacter,
                  values: values, curves: curves, crop: crop,
                  erase: erase.isEmpty ? nil : erase)
    }

    private var settings: RenderPipeline.Settings {
        var settings = RenderPipeline.Settings(look: adjustedLook ?? selectedLook,
                                intensity: intensity,
                                grain: grain,
                                halation: halation,
                                blackPoint: blackPoint,
                                aspect: .fourThree,
                                cropsToAspect: false,
                                temperature: temperature,
                                tint: tint,
                                vignette: vignette,
                                bokeh: 0,
                                lensCharacter: lensCharacter)
        settings.clarity = Float(values["Clarity2012"] ?? 0)
        settings.texture = Float(values["Texture"] ?? 0)
        settings.dehaze = Float(values["Dehaze"] ?? 0)
        // A preset gets the photograph's adaptive base, as at the shutter.
        settings.adaptive = AdaptiveBase.applies(to: selectedLook) ? adaptive : nil
        return settings
    }

    private var selectedLook: Look? { looks.first { $0.id == lookID } }

    /// The source with every stroke's patch laid over it, in order.
    private var editedSource: CIImage {
        erasePatches.reduce(source) { base, patch in
            patch.image.map { $0.composited(over: base) } ?? base
        }
    }

    /// Strokes still waiting for their patch; saving waits for them.
    private var eraseBusy: Bool { eraseWorking || erasePatches.count < erase.count }

    /// What the adjustments start from: the selected preset, or nothing.
    private var basePreset: LightroomPreset { selectedLook?.preset ?? .identity }

    /// One of this app's own looks, which the adjustments are laid over. Nil for a
    /// preset - the preset *is* the thing being adjusted - and for no look.
    private var baseCube: CubeLUT? {
        guard let look = selectedLook, !look.isPreset else { return nil }
        return look.parsedLUT
    }

    /// Serial: each stroke is filled over the result of the one before.
    private static let eraseQueue = DispatchQueue(label: "com.lucasmoreau.kaona.erase",
                                                  qos: .userInitiated)

    /// Serial, so bakes finish in the order they were asked for.
    private static let bakeQueue = DispatchQueue(label: "com.lucasmoreau.kaona.bake",
                                                 qos: .userInitiated)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                header

                photo
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showsControls {
                    controls
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            loadValues()
            // An earlier edit, reopened: every setting where it was left, and the
            // undo history starting from there rather than from the bare photo.
            if let initialState {
                apply(initialState)
                Diagnostics.log("editor: reopened an edit with its settings")
            }
            renderOriginal()
            // Measured on the neutral just rendered, which is the photograph after
            // its source stage at 1400 pixels - the full frame would only be
            // slower to read the same tones from.
            if let cg = original?.cgImage {
                adaptive = pipeline.adaptiveCorrection(forBase: CIImage(cgImage: cg))
            }
            render()
            #if DEBUG
            await runDemo()
            #endif
        }
        .onChange(of: lookID) { _, _ in
            if keepValuesOnLookChange {
                keepValuesOnLookChange = false
                scheduleBake()
            } else {
                loadValues()
            }
            render()
        }
        .onChange(of: crop) { _, _ in render(); renderOriginal() }
        .onChange(of: erase) { _, _ in syncErase() }
        .onChange(of: tab) { _, _ in erasing = false }
        .onChange(of: wandStrength) { _, strength in
            if wandOn { applyWand(strength: strength) }
        }
        .onChange(of: currentState) { _, _ in scheduleCommit() }
        .sheet(isPresented: $showsPro) { ProView() }
        .alert("Save as preset", isPresented: $namingPreset) {
            TextField("Name", text: $presetName)
            Button("Save") { savePreset(named: presetName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(baseCube == nil
                 ? String(localized: "Saved as a Lightroom preset (.xmp): your adjustments, curves, colour, grain and vignette.")
                 : String(localized: "This look is a LUT, so the preset is saved as a LUT with your adjustments baked in."))
        }
        .onChange(of: values) { old, new in
            // The spatial three are not in the LUT; they only need a new render.
            let spatial: Set<String> = ["Clarity2012", "Texture", "Dehaze"]
            let changed = Set(new.keys).union(old.keys).filter { old[$0] != new[$0] }
            if changed.isSubset(of: spatial) { render() } else { scheduleBake() }
        }
        .onChange(of: curves) { _, _ in scheduleBake() }
        .onChange(of: intensity) { _, _ in render() }
        .onChange(of: grain) { _, _ in render() }
        .onChange(of: halation) { _, _ in render() }
        .onChange(of: blackPoint) { _, _ in render() }
        .onChange(of: temperature) { _, _ in render() }
        .onChange(of: tint) { _, _ in render() }
        .onChange(of: vignette) { _, _ in render() }
        .onChange(of: lensCharacter) { _, _ in render() }
    }

    // MARK: - Layout

    /// The photograph, as large as the screen allows.
    ///
    /// A tap hides the controls and gives the picture the whole height - with the
    /// panel up, a portrait frame is limited by height and left bars either side.
    /// Holding shows the original, as Lightroom does, so an edit can be judged
    /// against what it started from without undoing it.
    private var photo: some View {
        ZStack {
            if let image = comparing ? (original ?? preview) : preview {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView().tint(.white)
            }
            if !comparing { strokeOverlay }
            if !comparing { photoNotes }
            if comparing {
                Text("ORIGINAL")
                    .font(.caption2.monospaced().weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.6), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 8)
            }
        }
        .contentShape(Rectangle())
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { photoSize = geo.size }
                .onChange(of: geo.size) { _, size in photoSize = size }
        })
        .onTapGesture {
            guard !erasing else { return }
            withAnimation(.easeOut(duration: 0.2)) { showsControls.toggle() }
        }
        .onLongPressGesture(minimumDuration: 0.15, perform: {},
                            onPressingChanged: { comparing = $0 && !erasing })
        // In the Crop tab, dragging moves the picture under the frame.
        .simultaneousGesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    guard tab == .crop, !erasing else { return }
                    dragFrame(by: value.translation)
                }
                .onEnded { _ in dragStartShift = nil },
            including: tab == .crop && !erasing ? .all : .subviews)
        // With the eraser, a finger paints: from the first touch, before a tap
        // or a hold could claim it.
        .highPriorityGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in extendStroke(to: value.location) }
                .onEnded { _ in finishStroke() },
            including: erasing ? .all : .subviews)
    }

    /// The stroke being drawn, and the last one while it is filled: red, as
    /// wide as the brush.
    private var strokeOverlay: some View {
        Canvas { context, _ in
            let paint = GraphicsContext.Shading.color(.red.opacity(0.45))
            for points in [pendingStroke ?? [], liveStroke] where !points.isEmpty {
                if points.count == 1 {
                    context.fill(Path(ellipseIn: CGRect(x: points[0].x - brushSize, y: points[0].y - brushSize,
                                                        width: brushSize * 2, height: brushSize * 2)),
                                 with: paint)
                } else {
                    var path = Path()
                    path.addLines(points)
                    context.stroke(path, with: paint,
                                   style: StrokeStyle(lineWidth: brushSize * 2, lineCap: .round,
                                                      lineJoin: .round))
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var header: some View {
        VStack(spacing: 6) {
            HStack(spacing: 18) {
                Button("Cancel") {
                    KaonaSounds.play(.cancel)
                    dismiss()
                }
                Spacer()
                Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(undoStack.isEmpty && (committed == nil || committed == currentState))
                Button { redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(redoStack.isEmpty)
                Menu {
                    Button { Clipboard.state = currentState; message = String(localized: "Settings copied") } label: {
                        Label("Copy settings", systemImage: "doc.on.doc")
                    }
                    Button { paste() } label: {
                        Label("Paste settings", systemImage: "doc.on.clipboard")
                    }
                    .disabled(Clipboard.state == nil)
                    Divider()
                    Button {
                        guard store.isPro else { showsPro = true; return }
                        presetName = (selectedLook?.name).map { String(localized: "\($0) edit") } ?? String(localized: "My preset")
                        namingPreset = true
                    } label: {
                        Label("Save as preset…", systemImage: "camera.filters")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                Spacer()
                // The kit's confirm: at work while it saves, then the check.
                Button { save() } label: {
                    KaonaConfirmLabel(phase: savedCheck ? .done : isSaving ? .working(nil) : .idle,
                                      failures: saveFailures) {
                        Text(isSaving ? String(localized: "Saving…") : String(localized: "Save"))
                            .fontWeight(.semibold)
                    }
                }
                .buttonStyle(.plain)
                .disabled(eraseBusy)
            }
            .font(.callout)
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    /// Notes and messages, laid over the photograph rather than above it: in
    /// the header they pushed the picture down and shrank it each time one
    /// appeared.
    private var photoNotes: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer()
            if eraseBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).tint(.white)
                    Text("Erasing…")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.black.opacity(0.65), in: Capsule())
            }
            if let message {
                Text(message)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.black.opacity(0.65), in: Capsule())
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(3))
                        withAnimation { self.message = nil }
                    }
            }
            if let note = originNote {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .allowsHitTesting(false)
    }

    private var controls: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(String(localized: "Neutral"), selected: lookID == nil) { lookID = nil }
                    ForEach(looks) { look in
                        let locked = look.isPro && !store.isPro
                        chip(look.name, selected: lookID == look.id, locked: locked) {
                            if locked { showsPro = true } else { lookID = look.id }
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            HStack(spacing: 8) {
                // The wand, beside the tabs - its strength opens above Exposure,
                // inside the panel, so the photograph never changes size.
                Button { toggleWand() } label: {
                    Image(systemName: wandOn ? "wand.and.stars.inverse" : "wand.and.stars")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 38, height: 30)
                        .background(wandOn ? Color.yellow : .white.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(wandOn ? .black : .white)
                }
                .buttonStyle(.plain)
                .disabled(preview == nil)

                // The eraser, beside it: painting on the photograph instead of
                // tapping it, until it is switched off or a tab is chosen.
                Button {
                    guard store.isPro else { showsPro = true; return }
                    erasing.toggle()
                    liveStroke = []
                } label: {
                    Image(systemName: "eraser")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 38, height: 30)
                        .background(erasing ? Color.yellow : .white.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(erasing ? .black : .white)
                }
                .buttonStyle(.plain)
                .disabled(preview == nil)

                Picker("", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            // A fixed height, scrolled inside, so the photograph keeps its size
            // whichever tab is open.
            ScrollView(.vertical, showsIndicators: false) {
                Group {
                    if erasing {
                        eraseControls
                    } else {
                        switch tab {
                        case .adjust: adjustControls
                        case .curves:
                            if store.isPro { curveControls } else {
                                ProLocked(title: String(localized: "Curves"),
                                          detail: String(localized: "Shape the tones point by point, in each colour channel."))
                            }
                        case .colour:
                            if store.isPro { colourControls } else {
                                ProLocked(title: String(localized: "Colour"),
                                          detail: String(localized: "The hue, saturation and brightness of each colour, one by one."))
                            }
                        case .crop: cropControls
                        case .finish: finishControls
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(height: 206)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(.black.opacity(0.94))
    }

    // MARK: - Tabs

    private var adjustControls: some View {
        VStack(spacing: 12) {
            if wandOn {
                VStack(spacing: 3) {
                    HStack {
                        Label("Auto", systemImage: "wand.and.stars")
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(.yellow)
                            .frame(width: 72, alignment: .leading)
                        Slider(value: $wandStrength, in: 0...1)
                            .tint(.yellow)
                        Text("\(Int(wandStrength * 100))%")
                            .font(.caption2.monospaced())
                            .frame(width: 44, alignment: .trailing)
                    }
                    if let summary = wandSuggestion?.summary {
                        Text(summary)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 76)
                            .lineLimit(2)
                    }
                }
                .foregroundStyle(.white.opacity(0.9))
                Divider().overlay(Color.white.opacity(0.15))
            }
            ForEach(LightroomPreset.editable, id: \.key) { control in
                valueSlider(control.key, String(localized: String.LocalizationValue(control.label)), control.range)
            }
            Button(selectedLook?.isPreset == true ? String(localized: "Back to the preset as imported")
                                                  : String(localized: "Reset adjustments")) { loadValues() }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    private var eraseControls: some View {
        VStack(spacing: 12) {
            HStack {
                Label("Erase", systemImage: "eraser")
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(.yellow)
                    .frame(width: 72, alignment: .leading)
                Slider(value: $brushSize, in: 8...60)
                    .tint(.yellow)
                Circle()
                    .fill(Color.red.opacity(0.6))
                    .frame(width: brushSize * 0.7, height: brushSize * 0.7)
                    .frame(width: 44)
            }
            Text(String(localized: "Paint over what you want gone, or draw a loop around it. Each stroke is filled from what surrounds it."))
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button {
                    if !erase.isEmpty { erase.removeLast() }
                } label: {
                    Label("Undo stroke", systemImage: "arrow.uturn.backward")
                }
                .disabled(erase.isEmpty)
                Spacer()
                Button("Clear all") { erase = [] }
                    .disabled(erase.isEmpty)
                Spacer()
                Button("Done") { erasing = false }
                    .fontWeight(.semibold)
            }
            .font(.caption)
            .buttonStyle(.plain)
            .foregroundStyle(.white)
        }
        .foregroundStyle(.white.opacity(0.9))
    }

    private var curveControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                ForEach(LightroomPreset.curveChannels, id: \.self) { channel in
                    Button { curveChannel = channel } label: {
                        Circle()
                            .fill(curveColour(channel))
                            .frame(width: 22, height: 22)
                            .overlay(Circle().stroke(.white, lineWidth: curveChannel == channel ? 2 : 0)
                                        .padding(-3))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button("Reset curve") {
                    curves[curveChannel] = basePreset.curvePoints(curveChannel)
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
            }

            CurveEditor(points: Binding(
                            get: { curves[curveChannel] ?? LightroomPreset.straight },
                            set: { curves[curveChannel] = $0 }),
                        colour: curveColour(curveChannel))

            Text("Drag a point. Touch the line to add one; pull a point off the top or bottom to remove it.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.4))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var colourControls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                ForEach(LightroomPreset.colourBands, id: \.self) { band in
                    Button { colourBand = band } label: {
                        Circle()
                            .fill(bandColour(band))
                            .frame(width: 24, height: 24)
                            .overlay(Circle().stroke(.white, lineWidth: colourBand == band ? 2 : 0)
                                        .padding(-3))
                    }
                    .buttonStyle(.plain)
                }
            }
            valueSlider("HueAdjustment" + colourBand, String(localized: "Hue"), -100...100)
            valueSlider("SaturationAdjustment" + colourBand, String(localized: "Saturation"), -100...100)
            valueSlider("LuminanceAdjustment" + colourBand, String(localized: "Luminance"), -100...100)
        }
    }

    private var finishControls: some View {
        VStack(spacing: 12) {
            slider(String(localized: "Intensity"), $intensity, 0...1, "\(Int(intensity * 100))%")
            slider(String(localized: "Temp"), $temperature, -1...1,
                   abs(temperature) < 0.005 ? "0" : String(format: "%+.0f", temperature * 100))
            slider(String(localized: "Tint"), $tint, -1...1,
                   abs(tint) < 0.005 ? "0" : String(format: "%+.0f", tint * 100))
            slider(String(localized: "Halation"), $halation, 0...1,
                   halation < 0.005 ? String(localized: "off") : "\(Int(halation * 100))%")
            slider(String(localized: "Grain"), $grain, 0...1,
                   grain < 0.005 ? String(localized: "off") : "\(Int(grain * 100))%")
            slider(String(localized: "Lens"), $lensCharacter, 0...1,
                   lensCharacter < 0.005 ? String(localized: "off") : "\(Int(lensCharacter * 100))%")
            slider(String(localized: "Vignette"), $vignette, 0...1,
                   vignette < 0.005 ? String(localized: "off") : "\(Int(vignette * 100))%")
            slider(String(localized: "Black"), $blackPoint, -0.4...0.4,
                   abs(blackPoint) < 0.005 ? "0" : String(format: "%+.0f", blackPoint * 100))
        }
    }

    private var cropControls: some View {
        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CropRatio.allCases, id: \.self) { ratio in
                        chip(String(localized: String.LocalizationValue(ratio.rawValue)), selected: crop.ratio == ratio) {
                            crop.ratio = ratio
                            crop.shift = .zero
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            HStack(spacing: 16) {
                Button { crop.turns -= 1; crop.shift = .zero } label: {
                    Label("Rotate", systemImage: "rotate.left")
                }
                Button {
                    crop.landscape = !(crop.landscape ?? isLandscapeAfterTurns)
                    crop.shift = .zero
                } label: {
                    Label("Flip frame", systemImage: "rectangle.portrait.rotate")
                }
                .disabled(crop.ratio == .original || crop.ratio == .square)
                Spacer()
                Button("Reset") { crop = CropState() }
                    .foregroundStyle(.white.opacity(0.6))
            }
            .font(.caption)
            .buttonStyle(.plain)
            .foregroundStyle(.white)

            slider(String(localized: "Straighten"), Binding(get: { Float(crop.straighten) },
                                                            set: { crop.straighten = Double($0) }),
                   -45...45,
                   abs(crop.straighten) < 0.05 ? "0°" : String(format: "%+.1f°", crop.straighten))
            slider(String(localized: "Zoom"), Binding(get: { Float(crop.scale) },
                                                      set: { crop.scale = Double($0) }),
                   1...4, String(format: "%.1fx", crop.scale))
            Text("Drag the photo to move it inside the frame.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.4))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Framing

    private var isLandscapeAfterTurns: Bool {
        let extent = source.extent
        let landscape = extent.width > extent.height
        return crop.turns % 2 == 0 ? landscape : !landscape
    }

    /// The frame for a source of this size: its aspect, the largest such frame
    /// that fits inside the turned and straightened picture, and the frame at
    /// the chosen zoom. The largest fit is computed rather than approximated, so
    /// straightening never shows a transparent corner.
    private func cropLayout(_ extent: CGRect)
        -> (theta: CGFloat, fullW: CGFloat, fullH: CGFloat, w: CGFloat, h: CGFloat) {
        let theta = CGFloat(Double(crop.turns) * 90 + crop.straighten) * .pi / 180
        let c = abs(cos(theta)), s = abs(sin(theta))
        let width = extent.width, height = extent.height
        let turnedLandscape = crop.turns % 2 == 0 ? width > height : height > width
        let aspect: CGFloat
        if let portrait = crop.ratio.portrait {
            aspect = (crop.landscape ?? turnedLandscape) ? 1 / portrait : portrait
        } else {
            aspect = crop.turns % 2 == 0 ? width / height : height / width
        }
        let fullH = min(width / (aspect * c + s), height / (aspect * s + c))
        let fullW = fullH * aspect
        let scale = CGFloat(max(crop.scale, 1))
        return (theta, fullW, fullH, fullW / scale, fullH / scale)
    }

    /// The source turned, straightened and cut to the frame, with its origin at
    /// zero. Applied before the grade, so grain and vignette belong to the frame
    /// that is kept rather than to the one that was cut away.
    private func framed(_ image: CIImage) -> CIImage {
        guard let frame = frameGeometry(image.extent) else { return image }
        return image.clampedToExtent().transformed(by: frame.turn).cropped(to: frame.rect)
            .transformed(by: CGAffineTransform(translationX: -frame.rect.minX, y: -frame.rect.minY))
    }

    /// How `framed` places a source of this extent: the turn about its centre,
    /// and the rectangle then cut from the turned picture. Nil when nothing is
    /// turned or cut.
    private func frameGeometry(_ extent: CGRect) -> (turn: CGAffineTransform, rect: CGRect)? {
        guard !crop.isIdentity, extent.width > 1, extent.height > 1,
              !extent.isInfinite else { return nil }
        let layout = cropLayout(extent)
        let centre = CGPoint(x: extent.midX, y: extent.midY)
        let turn = CGAffineTransform(translationX: -centre.x, y: -centre.y)
            .concatenating(CGAffineTransform(rotationAngle: -layout.theta))
            .concatenating(CGAffineTransform(translationX: centre.x, y: centre.y))
        let maxX = (layout.fullW - layout.w) / 2
        let maxY = (layout.fullH - layout.h) / 2
        let dx = min(max(crop.shift.width, -maxX), maxX)
        let dy = min(max(crop.shift.height, -maxY), maxY)
        let rect = CGRect(x: centre.x + dx - layout.w / 2, y: centre.y + dy - layout.h / 2,
                          width: layout.w, height: layout.h).integral
        return (turn, rect)
    }

    /// Moves the frame by a drag on the photograph, in the photograph's units.
    private func dragFrame(by translation: CGSize) {
        if dragStartShift == nil { dragStartShift = crop.shift }
        guard let start = dragStartShift, let shown = preview?.size,
              photoSize.width > 0, photoSize.height > 0 else { return }
        let layout = cropLayout(source.extent)
        // The width the picture is drawn at, fitted into the photo area.
        let drawnWidth = min(photoSize.width, photoSize.height * shown.width / max(shown.height, 1))
        let pixelsPerPoint = layout.w / max(drawnWidth, 1)
        let maxX = (layout.fullW - layout.w) / 2
        let maxY = (layout.fullH - layout.h) / 2
        // Finger right moves the picture right, so the frame goes left. Core
        // Image counts y upwards, the screen downwards.
        let x = start.width - translation.width * pixelsPerPoint
        let y = start.height + translation.height * pixelsPerPoint
        crop.shift = CGSize(width: min(max(x, -maxX), maxX), height: min(max(y, -maxY), maxY))
    }

    // MARK: - History

    private func scheduleCommit() {
        commitWork?.cancel()
        let work = DispatchWorkItem { commitState() }
        commitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func commitState() {
        let now = currentState
        guard let last = committed else { committed = now; return }
        guard last != now else { return }
        undoStack.append(last)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
        committed = now
    }

    private func undo() {
        commitWork?.cancel()
        commitState()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(currentState)
        apply(previous)
    }

    private func redo() {
        commitWork?.cancel()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(currentState)
        apply(next)
    }

    /// Settings from another photograph; this one keeps its own framing.
    private func paste() {
        guard var state = Clipboard.state else { return }
        commitWork?.cancel()
        commitState()
        state.crop = crop
        state.erase = erase.isEmpty ? nil : erase
        undoStack.append(currentState)
        redoStack.removeAll()
        apply(state)
        message = String(localized: "Settings pasted")
    }

    private func apply(_ state: EditState) {
        // The restored sliders already include whatever the wand had added.
        resetWand()
        committed = state
        if state.lookID != lookID { keepValuesOnLookChange = true }
        lookID = state.lookID
        intensity = state.intensity
        grain = state.grain
        halation = state.halation
        blackPoint = state.blackPoint
        temperature = state.temperature
        tint = state.tint
        vignette = state.vignette
        lensCharacter = state.lensCharacter
        values = state.values
        curves = state.curves
        crop = state.crop
        erase = state.erase ?? []
        scheduleBake()
        render()
    }

    // MARK: - Eraser

    /// Where the photograph is drawn in the photo area, in points.
    private var drawnRect: CGRect? {
        guard let shown = preview?.size, shown.width > 0, shown.height > 0,
              photoSize.width > 0, photoSize.height > 0 else { return nil }
        let scale = min(photoSize.width / shown.width, photoSize.height / shown.height)
        let size = CGSize(width: shown.width * scale, height: shown.height * scale)
        return CGRect(x: (photoSize.width - size.width) / 2, y: (photoSize.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// A point on the photograph as drawn, as a fraction of the source - x from
    /// the left, y from the top - back through the crop, the straightening and
    /// the turns.
    private func sourcePoint(_ point: CGPoint, in drawn: CGRect) -> CGPoint {
        let extent = source.extent
        let u = (point.x - drawn.minX) / drawn.width, v = (point.y - drawn.minY) / drawn.height
        var p: CGPoint
        if let frame = frameGeometry(extent) {
            p = CGPoint(x: frame.rect.minX + u * frame.rect.width, y: frame.rect.maxY - v * frame.rect.height)
                .applying(frame.turn.inverted())
        } else {
            p = CGPoint(x: extent.minX + u * extent.width, y: extent.maxY - v * extent.height)
        }
        // Five decimals: a tenth of a pixel on a 48-megapixel frame, and half the
        // size in the saved edit.
        func round(_ x: CGFloat) -> CGFloat { (x * 100_000).rounded() / 100_000 }
        return CGPoint(x: round((p.x - extent.minX) / extent.width),
                       y: round((extent.maxY - p.y) / extent.height))
    }

    private func extendStroke(to point: CGPoint) {
        guard erasing else { return }
        if let last = liveStroke.last, hypot(point.x - last.x, point.y - last.y) < 3 { return }
        liveStroke.append(point)
    }

    /// The finger lifted: the stroke, in the source's terms, joins the edit.
    private func finishStroke() {
        let points = liveStroke
        liveStroke = []
        guard erasing, !points.isEmpty, let drawn = drawnRect else { return }
        let extent = source.extent
        let framedWidth = frameGeometry(extent)?.rect.width ?? extent.width
        let radius = brushSize * framedWidth / drawn.width / max(extent.width, extent.height)
        // A loop: back near where it began, around something bigger than the brush.
        var closed = false
        if points.count > 8, let first = points.first, let last = points.last {
            let xs = points.map(\.x), ys = points.map(\.y)
            let span = max((xs.max() ?? 0) - (xs.min() ?? 0), (ys.max() ?? 0) - (ys.min() ?? 0))
            let gap = hypot(first.x - last.x, first.y - last.y)
            closed = span > brushSize * 5 && gap < max(brushSize * 2.5, span * 0.2)
        }
        pendingStroke = points
        erase.append(EraseStroke(points: points.map { sourcePoint($0, in: drawn) },
                                 radius: Double(radius), closed: closed))
    }

    /// Brings the patches in line with the strokes: drops those of strokes that
    /// are gone - undone, cleared - and fills the next one still missing.
    private func syncErase() {
        var kept = 0
        while kept < erasePatches.count, kept < erase.count, erasePatches[kept].stroke == erase[kept] {
            kept += 1
        }
        if kept < erasePatches.count {
            erasePatches.removeSubrange(kept...)
            render()
        }
        guard !eraseWorking else { return }
        guard erasePatches.count < erase.count else {
            pendingStroke = nil
            return
        }
        let index = erasePatches.count
        let stroke = erase[index]
        let base = editedSource
        let extent = source.extent
        let context = pipeline.ciContext
        let fresh = pendingStroke != nil
        eraseWorking = true
        Self.eraseQueue.async {
            let started = CACurrentMediaTime()
            let outcome = ObjectEraser.patch(for: stroke, over: base, extent: extent, context: context)
            let elapsed = (CACurrentMediaTime() - started) * 1000
            DispatchQueue.main.async {
                eraseWorking = false
                // Kept only if the strokes before it are still the ones it was
                // filled over.
                if index == erasePatches.count, index < erase.count, erase[index] == stroke {
                    switch outcome {
                    case let .success(patch):
                        erasePatches.append(ErasePatch(stroke: stroke, image: patch))
                        Diagnostics.log(String(format: "editor: erased stroke %d (%d points%@) in %.0f ms, "
                                               + "patch %.0fx%.0f",
                                               index + 1, stroke.points.count, stroke.closed ? ", loop" : "",
                                               elapsed, patch.extent.width, patch.extent.height))
                    case let .failure(failure):
                        erasePatches.append(ErasePatch(stroke: stroke, image: nil))
                        Diagnostics.log("editor: stroke \(index + 1) not erased - \(failure)")
                        if fresh {
                            message = failure == .tooLarge
                                ? String(localized: "Too large to erase - try a smaller area.")
                                : String(localized: "Nothing to erase there.")
                        }
                    }
                    render()
                }
                syncErase()
            }
        }
    }

    #if DEBUG
    // MARK: - App Store screenshots

    /// The editor as the screenshots need it: a tab open, the wand on, or a
    /// stroke being painted and then filled. See `Demo`.
    private func runDemo() async {
        guard Demo.isOn else { return }
        // Long enough for the first render to land: the wand reads it.
        try? await Task.sleep(for: .seconds(1.5))
        if let look = Demo.editorLook {
            lookID = look
            try? await Task.sleep(for: .seconds(1.5))
        }
        switch Demo.scene {
        case "editor-wand":
            if !wandOn { toggleWand() }
        case "editor-curves":
            // The wand's tone curve, so the graph shows a curve rather than
            // the bare diagonal.
            if !wandOn { toggleWand() }
            tab = .curves
        case "editor-colour":
            tab = .colour
        case "editor-erase", "editor-erased":
            guard let drawn = drawnRect else { return }
            erasing = true
            liveStroke = Demo.stroke.map {
                CGPoint(x: drawn.minX + $0.x * drawn.width, y: drawn.minY + $0.y * drawn.height)
            }
            if Demo.scene == "editor-erased" { finishStroke() }
        default:
            break
        }
    }
    #endif

    // MARK: - Wand

    /// On: analyses the picture as it stands and adds its suggestions to the
    /// sliders at full strength. Off: takes back exactly what it added.
    private func toggleWand() {
        if wandOn {
            applyWand(strength: 0)
            resetWand()
            return
        }
        guard let cg = preview?.cgImage else { return }
        let faded = (curves["Master"]?.first?.y ?? 0) > 10
        var suggestion = MagicWand.suggest(for: cg, blacksFadedByDesign: faded)
        // The curve goes into Master when Master is still straight - visible in
        // the Curves tab and editable there. Over a preset's own curve it would
        // erase the preset, so then its effect is carried by the sliders.
        let master = curves["Master"] ?? LightroomPreset.straight
        if suggestion.curve != nil, master == LightroomPreset.straight {
            wandCurveBase = master
        } else {
            suggestion.curve = nil
            suggestion.deltas.merge(suggestion.curveAsSliders) { $1 }
        }
        wandSuggestion = suggestion
        wandOn = true
        wandStrength = 1
        tab = .adjust
        applyWand(strength: 1)
    }

    /// Sets the wand's contribution to `strength` of its suggestion, moving each
    /// slider by the difference from what it had added before.
    private func applyWand(strength: Double) {
        guard let suggestion = wandSuggestion else { return }
        func clamp(_ x: Double, _ range: ClosedRange<Double>) -> Double {
            min(range.upperBound, max(range.lowerBound, x))
        }
        var updated = values
        for (key, delta) in suggestion.deltas {
            let target = delta * strength
            let range = LightroomPreset.editable.first { $0.key == key }?.range ?? -100...100
            updated[key] = clamp((updated[key] ?? 0) + target - (wandApplied[key] ?? 0), range)
            wandApplied[key] = target
        }
        let warmth = suggestion.temperature * strength
        temperature = Float(clamp(Double(temperature) + warmth - (wandApplied["temperature"] ?? 0), -1...1))
        wandApplied["temperature"] = warmth
        values = updated

        // The curve, blended from straight towards Apple's by the strength - but
        // only while it is still the one the wand set: a curve shaped by hand
        // since then belongs to the photographer.
        if let target = suggestion.curve, let base = wandCurveBase,
           curves["Master"] ?? LightroomPreset.straight == (wandCurveSet ?? base) {
            let blended = strength <= 0 ? base : target.map {
                LightroomPreset.Point(x: $0.x, y: $0.x + ($0.y - $0.x) * strength)
            }
            curves["Master"] = blended
            wandCurveSet = blended
        }
    }

    private func resetWand() {
        wandOn = false
        wandSuggestion = nil
        wandApplied = [:]
        wandStrength = 1
        wandCurveBase = nil
        wandCurveSet = nil
    }

    // MARK: - Presets

    /// Keeps the current adjustments as a look of their own.
    ///
    /// As a Lightroom XMP when they are built on a preset or on nothing, which
    /// round-trips to Lightroom. On one of this app's LUT looks the result cannot
    /// be written as Lightroom settings - the look underneath is not made of
    /// them - so it is kept as a LUT, with the adjustments baked in.
    private func savePreset(named requested: String) {
        let name = requested.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty else { return }
        let preset = basePreset.adjusted(values, curves: curves)
        let cube = baseCube
        let grain = Double(self.grain)
        let vignette = Double(self.vignette)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder,
                                                        withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                if let cube {
                    let url = folder.appendingPathComponent(name).appendingPathExtension("cube")
                    try preset.lut(dimension: 33, after: cube).cubeText(title: name)
                        .write(to: url, atomically: true, encoding: .utf8)
                    try LookCatalog.importCube(from: url)
                } else {
                    let url = folder.appendingPathComponent(name).appendingPathExtension("xmp")
                    try preset.xmp(named: name, grain: grain, vignette: vignette)
                        .write(to: url, atomically: true, encoding: .utf8)
                    _ = try LookCatalog.importPreset(from: url)
                }
                Diagnostics.log("editor: saved preset \(name) as " + (cube == nil ? "xmp" : "cube"))
                DispatchQueue.main.async {
                    message = String(localized: "Saved \"\(name)\" to your presets")
                    NotificationCenter.default.post(name: .kaonaLooksChanged, object: nil)
                }
            } catch {
                DispatchQueue.main.async { message = error.localizedDescription }
            }
        }
    }

    // MARK: - Values

    /// Puts every setting and curve back where the look starts them.
    private func loadValues() {
        adjustedLook = nil
        resetWand()
        let base = basePreset
        var fresh: [String: Double] = [:]
        for control in LightroomPreset.editable { fresh[control.key] = base.current(control.key) }
        for band in LightroomPreset.colourBands {
            for kind in ["HueAdjustment", "SaturationAdjustment", "LuminanceAdjustment"] {
                fresh[kind + band] = base.current(kind + band)
            }
        }
        values = fresh
        var shaped: [String: [LightroomPreset.Point]] = [:]
        for channel in LightroomPreset.curveChannels { shaped[channel] = base.curvePoints(channel) }
        curves = shaped

        // A preset's grain and vignette live on the Finish side, because they are
        // this app's own effects - but they belong to the preset.
        if let preset = selectedLook?.preset {
            grain = Float(preset.grain)
            vignette = Float(preset.vignette)
        }
    }

    /// True when nothing has been changed from where the look starts.
    private var isUnedited: Bool {
        let base = basePreset
        for (key, value) in values where abs(value - base.current(key)) > 1e-6 { return false }
        for (channel, points) in curves where points != base.curvePoints(channel) { return false }
        return true
    }

    /// Re-bakes the adjustments, small, for the preview.
    ///
    /// Seventeen points a side rather than thirty-three: seven times fewer colours
    /// to compute, which is what keeps a slider live, and at preview size the
    /// difference cannot be seen. The full cube is baked once, at save. Each
    /// movement cancels the bake before it, so a drag computes what it ends on
    /// rather than every position it passed through.
    private func scheduleBake() {
        bakeWork?.cancel()
        // Nothing changed on one of this app's looks, or on no look: the look as it
        // is, with no bake at all.
        if isUnedited && selectedLook?.isPreset != true {
            if adjustedLook != nil { adjustedLook = nil; render() }
            return
        }
        let preset = basePreset.adjusted(values, curves: curves)
        let cube = baseCube
        let id = selectedLook?.id ?? "neutral-edit"
        let name = selectedLook?.name ?? "Neutral"
        var work: DispatchWorkItem!
        work = DispatchWorkItem {
            guard !work.isCancelled else { return }
            let started = CACurrentMediaTime()
            let lut = preset.lut(dimension: 17, after: cube)
            Diagnostics.log(String(format: "editor: preset re-baked in %.0f ms",
                                   (CACurrentMediaTime() - started) * 1000))
            guard !work.isCancelled else { return }
            let baked = Look(id: id, name: name, lut: lut,
                             colorSpace: RenderPipeline.workingColorSpace)
            DispatchQueue.main.async {
                guard !work.isCancelled else { return }
                adjustedLook = baked
                render()
            }
        }
        bakeWork = work
        Self.bakeQueue.asyncAfter(deadline: .now() + 0.04, execute: work)
    }

    // MARK: - Auto

    // MARK: - Controls

    private func valueSlider(_ key: String, _ label: String,
                             _ range: ClosedRange<Double>) -> some View {
        let binding = Binding<Float>(
            get: { Float(values[key] ?? 0) },
            set: { values[key] = Double($0) })
        let value = values[key] ?? 0
        let display = key == "LumiereExposure"
            ? (abs(value) < 0.05 ? "0" : String(format: "%+.1f", value))
            : (abs(value) < 0.5 ? "0" : String(format: "%+.0f", value))
        return slider(label, binding, Float(range.lowerBound)...Float(range.upperBound), display)
    }

    private func curveColour(_ channel: String) -> Color {
        switch channel {
        case "Red": return .red
        case "Green": return .green
        case "Blue": return .blue
        default: return .white
        }
    }

    private func bandColour(_ band: String) -> Color {
        switch band {
        case "Red": return Color(hue: 0 / 360, saturation: 0.8, brightness: 0.9)
        case "Orange": return Color(hue: 30 / 360, saturation: 0.8, brightness: 0.95)
        case "Yellow": return Color(hue: 55 / 360, saturation: 0.8, brightness: 0.95)
        case "Green": return Color(hue: 120 / 360, saturation: 0.7, brightness: 0.8)
        case "Aqua": return Color(hue: 180 / 360, saturation: 0.7, brightness: 0.85)
        case "Blue": return Color(hue: 225 / 360, saturation: 0.8, brightness: 0.9)
        case "Purple": return Color(hue: 270 / 360, saturation: 0.7, brightness: 0.85)
        default: return Color(hue: 310 / 360, saturation: 0.7, brightness: 0.9)
        }
    }

    private func chip(_ title: String, selected: Bool, locked: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                // One of Pro's looks, without Pro: the chip opens the Pro screen.
                if locked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.yellow)
                }
                Text(title)
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(selected ? .white.opacity(0.92) : .white.opacity(0.14), in: Capsule())
            .foregroundStyle(selected ? .black : .white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: locked ? "\(title), Kaona Pro" : title))
    }

    private func slider(_ title: String,
                        _ value: Binding<Float>,
                        _ range: ClosedRange<Float>,
                        _ display: String) -> some View {
        HStack {
            Text(title).font(.caption2.monospaced())
                .frame(width: 72, alignment: .leading)
            Slider(value: value, in: range)
            Text(display).font(.caption2.monospaced())
                .frame(width: 44, alignment: .trailing)
        }
        .foregroundStyle(.white.opacity(0.9))
    }

    // MARK: - Rendering

    private func render() {
        let processed = pipeline.process(framed(editedSource), source: sourceKind, settings: settings)
        preview = pipeline.thumbnail(from: processed, maxEdge: 1400)
    }

    /// The photograph with nothing applied, for holding to compare.
    private func renderOriginal() {
        var neutral = RenderPipeline.Settings.neutral
        neutral.cropsToAspect = false
        // Framed like the edit, so holding to compare shows the same picture.
        let processed = pipeline.process(framed(source), source: sourceKind, settings: neutral)
        original = pipeline.thumbnail(from: processed, maxEdge: 1400)
    }

    /// The check drawn (320 ms), then the editor closes; at once with Reduce
    /// Motion, after the same short look at the check.
    private func closeSaved() {
        savedCheck = true
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.25 : 0.45)) { dismiss() }
    }

    private func save() {
        // Not disabled while it works, which would grey the check out: ignored.
        guard !isSaving, !savedCheck else { return }
        isSaving = true
        message = nil

        var finalSettings = settings
        let preset = basePreset.adjusted(values, curves: curves)
        let cube = baseCube
        let edited = !isUnedited || selectedLook?.isPreset == true
        let lookID = selectedLook?.id ?? "neutral-edit"
        let lookName = selectedLook?.name ?? "Neutral"
        // Framed here, on the main thread, where the crop state lives; the
        // result is only a recipe until it is rendered on the queue below.
        let source = framed(editedSource)
        let sourceKind = self.sourceKind
        let pipeline = self.pipeline
        let state = currentState
        let editSource = self.editSource
        let replacing = self.replacing

        // Encoded away from the main thread: the full cube and a 48-megapixel
        // encode are seconds of work, and on the main thread the editor would
        // freeze with the button still showing it had been pressed.
        DispatchQueue.global(qos: .userInitiated).async {
            // The preview's seventeen-point cube becomes a full one for the file.
            if edited {
                finalSettings.look = Look(id: lookID, name: lookName,
                                          lut: preset.lut(dimension: 33, after: cube),
                                          colorSpace: RenderPipeline.workingColorSpace)
            }
            let processed = pipeline.process(source, source: sourceKind, settings: finalSettings)
            Diagnostics.log("editor save: source=\(source.extent) out=\(processed.extent)")

            // What is filed as this edit's neutral: the source as the rest of the
            // grid stores it, curved - a raw development left uncurved would sit in
            // the gallery looking flatter than every frame around it.
            var neutralSettings = RenderPipeline.Settings.neutral
            neutralSettings.cropsToAspect = false
            let neutralBase = sourceKind == .neutralRAW
                ? pipeline.process(source, source: .neutralRAW, settings: neutralSettings)
                : source

            guard processed.extent.width >= 1, processed.extent.height >= 1,
                  !processed.extent.isInfinite else {
                DispatchQueue.main.async {
                    isSaving = false
                    message = String(localized: "Nothing to save - the image has no usable extent.")
                }
                return
            }

            // An earlier edit is updated where it is - one photograph, not a
            // new copy each time it is touched.
            if let replacing {
                Task {
                    do {
                        guard let jpeg = pipeline.jpegData(from: processed, quality: 0.95) else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        try await PhotoLibrary.replacePhoto(replacing.assetID, with: jpeg,
                                                            adjustment: try JSONEncoder().encode(state))
                        Diagnostics.log("editor save: edit updated in place")
                        await MainActor.run {
                            isSaving = false
                            KaonaSounds.play(.done)
                            onSaved?(Result(neutral: neutralBase, graded: processed,
                                            settings: finalSettings, assetID: replacing.assetID,
                                            state: state, source: editSource,
                                            replacesShotID: replacing.id))
                            closeSaved()
                        }
                    } catch {
                        Diagnostics.log("editor save failed: \(error.localizedDescription)")
                        await MainActor.run {
                            KaonaSounds.play(.error)
                            isSaving = false
                            saveFailures += 1
                            message = error.localizedDescription
                        }
                    }
                }
                return
            }

            PhotoSaver.saveSingle(processed, using: pipeline) { result in
                DispatchQueue.main.async {
                    isSaving = false
                    switch result {
                    case let .success(identifiers):
                        Diagnostics.log("editor save: written to the library")
                        KaonaSounds.play(.done)
                        if let id = identifiers.last {
                            onSaved?(Result(neutral: neutralBase, graded: processed,
                                            settings: finalSettings, assetID: id,
                                            state: state, source: editSource))
                        }
                        closeSaved()
                    case let .failure(error):
                        KaonaSounds.play(.error)
                        saveFailures += 1
                        message = error.localizedDescription
                        Diagnostics.log("editor save failed: \(error.localizedDescription)")
                    }
                }
            }
        }
    }
}
