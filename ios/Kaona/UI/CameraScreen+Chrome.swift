import AVKit
import CoreImage
import PhotosUI
import SwiftUI

extension CameraScreen {
    // MARK: - Top bar

    /// Resolution on the left, capture format on the right, the way LUX arranges
    /// them. Both are live readings, never decoration.
    var topBar: some View {
        // Centred on one line, every control the height of the mode switch: two-
        // line labels either side of a one-line switch sat at different heights
        // and left an uneven gap above the viewfinder.
        //
        // The mode switch is laid over the row rather than in it, so it sits on
        // the screen's axis at its own width whatever the sides hold. With one
        // control on the left and three on the right, spacers in a single row
        // balanced the groups rather than the centre; fixed equal flanks wide
        // enough for the three would have squeezed PHOTO and VIDEO on the
        // narrower iPhones.
        ZStack {
            HStack(alignment: .center) {
                // Reports what the *open* device delivers, so the number is never a
                // promise the hardware has not already made.
                Button { model.maxResolution.toggle() } label: {
                    barChip("\(model.controller.maxResolutionMP) MP",
                            highlighted: model.maxResolution)
                        .followsPhone(model.level, active: !model.isVideoMode)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                HStack(alignment: .center, spacing: 4) {
                    // The suite's "Report a bug", beside Settings as in every Kaona
                    // app, and quieter than it: smaller, fainter, a lighter disc.
                    Button { showsBugReport = true } label: {
                        Image(systemName: "ladybug")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                            .followsPhone(model.level, active: !model.isVideoMode)
                            .frame(width: 22, height: 22)
                            .background(.white.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, -2)
                    .accessibilityLabel(Text("Report a bug"))

                    // Where the duplicate status dot used to be: iOS lights its own
                    // green privacy indicator whenever the camera is live, so this
                    // space was free for something that earns it.
                    Button { showsSettings = true } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .followsPhone(model.level, active: !model.isVideoMode)
                            .frame(width: 30, height: 30)
                            .background(.white.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(.plain)

                    // Tapping it forces the rendered path. A 70 MB DNG is not always
                    // what the moment deserves.
                    Button { model.cycleCaptureFormat() } label: {
                        barChip(model.controller.prefersProcessed ? "HEIF" : model.controller.captureFormat.label,
                                highlighted: false)
                            .followsPhone(model.level, active: !model.isVideoMode)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Up here rather than in its own row. The row it had cost forty points
            // of height, and height is what the viewfinder is short of: at 3:4 a
            // full-width preview on this phone is 587 points tall, and every row
            // stacked around it is taken out of that. On top, so that where a
            // narrow screen brings the right-hand group close, a tap goes to it.
            modeSwitch
                .fixedSize()
        }
        .frame(height: 32)
        .foregroundStyle(.white)
    }

    /// A one-line label in a capsule, the height of the mode switch.
    func barChip(_ text: String, highlighted: Bool) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold).monospaced())
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(.white.opacity(0.10), in: Capsule())
            .foregroundStyle(highlighted ? Color.yellow : .white)
    }

    func stackedLabel(_ top: String, _ bottom: String, highlighted: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(top)
            Text(bottom)
        }
        .font(.caption2.monospaced().weight(.semibold))
        .foregroundStyle(highlighted ? Color.yellow : Color.white)
    }

    // MARK: - Preview

    /// Full width, and carrying the same ratio the pipeline crops to, so what is
    /// framed on screen is what lands in the file.
    var previewFrame: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                switch model.controller.status {
                case .running:
                    MetalPreviewView(pipeline: model.pipeline, controller: model.controller)
                case .denied:
                    message(String(localized: "Camera access is off. Enable it in Settings."))
                case let .unavailable(reason):
                    message(reason)
                case .idle:
                    ProgressView().tint(.white)
                }
            }
            .overlay { if model.showsGrid { RuleOfThirdsGrid() } }
            .overlay { LevelIndicator(sensor: model.level) }
            .overlay { countdownOverlay }
            .overlay(alignment: .topTrailing) {
                if let data = model.controller.histogram {
                    HistogramView(data: data).padding(10)
                }
            }
            .overlay { focusMarker }
            .contentShape(Rectangle())
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        let base = pinchBase ?? model.controller.currentZoom
                        if pinchBase == nil { pinchBase = base }
                        model.pinchZoom(base * value.magnification)
                    }
                    .onEnded { _ in pinchBase = nil }
            )
            .onTapGesture(coordinateSpace: .local) { location in
                // Normalised sensor coordinates, axes swapped for portrait.
                let point = CGPoint(x: location.y / geo.size.height,
                                    y: 1 - location.x / geo.size.width)
                model.controller.focus(at: point)

                // Three phases, not one. The old version animated straight from
                // visible to invisible, so the square was already fading before the
                // eye reached it.
                focusPoint = location
                focusScale = 1.3
                focusOpacity = 1
                withAnimation(.easeOut(duration: 0.22)) { focusScale = 1.0 }
                Haptics.tick()
            }
        }
        .aspectRatio(model.aspect.widthOverHeight, contentMode: .fit)
        // Measured, because whether the preview reaches both edges depends on the
        // height of every row around it on this particular screen, and adding them
        // up by hand is how the last layout change went wrong.
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { logPreviewSize(geo.size) }
                .onChange(of: geo.size) { _, size in logPreviewSize(size) }
        })
    }

    /// A square that snaps down onto the tapped spot and fades, so the tap is
    /// visibly acknowledged rather than swallowed.
    @ViewBuilder
    var focusMarker: some View {
        if let point = focusPoint {
            FocusBracket()
                .stroke(Color.green, lineWidth: 2)
                .frame(width: 78, height: 78)
                .scaleEffect(focusScale)
                .opacity(focusOpacity)
                .position(point)
                .allowsHitTesting(false)
                .task(id: point) {
                    // Snap in, hold long enough to be read, then fade.
                    try? await Task.sleep(for: .seconds(1.1))
                    withAnimation(.easeIn(duration: 0.35)) { focusOpacity = 0 }
                    try? await Task.sleep(for: .seconds(0.35))
                    focusPoint = nil
                }
        }
    }

    @ViewBuilder
    var countdownOverlay: some View {
        if model.countdown > 0 {
            Text("\(model.countdown)")
                .font(.system(size: 96, weight: .thin, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
                .shadow(radius: 12)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    func message(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.white.opacity(0.8))
            .multilineTextAlignment(.center)
            .padding(30)
    }

    // MARK: - Info row

    var infoRow: some View {
        // One height for all three, centred on one line: exposure mode, framing,
        // and the look with its strength.
        HStack(alignment: .center, spacing: 8) {
            Button {
                model.toggleManualExposure()
            } label: {
                Text(model.manualExposure ? "M" : "A")
                    .font(.system(size: 11, weight: .bold).monospaced())
                    .frame(width: 30, height: 26)
                    .background(model.manualExposure ? .white.opacity(0.9) : .white.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 7))
                    .foregroundStyle(model.manualExposure ? .black : .white)
            }
            .buttonStyle(.plain)

            Button { model.cycleAspect() } label: {
                Text(model.aspect.rawValue)
                    .font(.system(size: 11, weight: .semibold).monospaced())
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .overlay(RoundedRectangle(cornerRadius: 7)
                        .stroke(.white.opacity(0.7), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Spacer()

            // Tapping the look opens the picker, which is where a photographer
            // reaches when they want a different one.
            Button {
                withAnimation(.easeOut(duration: 0.18)) { showsPanel = true }
            } label: {
                HStack(spacing: 6) {
                    // The look's name changes through a blur (the kit's swap):
                    // the eye catches that it changed without having to read it.
                    let lookTitle = model.activeRecipe?.name.uppercased()
                        ?? model.selectedLook?.name.uppercased()
                        ?? String(localized: "NEUTRAL")
                    ZStack {
                        Text(lookTitle)
                            .font(.system(size: 11, weight: .semibold).monospaced())
                            .foregroundStyle(model.activeRecipe != nil ? .yellow : .white)
                            .lineLimit(1)
                            .id(lookTitle)
                            .transition(reduceMotion ? .identity : .kaonaSwap(em: 11))
                    }
                    .animation(reduceMotion ? nil : KaonaMotion.swapIn, value: lookTitle)
                    if model.selectedLookID != nil {
                        Text("\(Int(model.intensity * 100))%")
                            .font(.system(size: 11).monospaced())
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(.white.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
    }

    /// Exposure compensation, given a permanent place rather than buried in the
    /// panel: it is the control a photographer touches most, and LUX puts its
    /// scale here for the same reason. Tap the figure to return to zero.
    var exposureRow: some View {
        Group {
            if model.manualExposure { manualRow } else { compensationRow }
        }
    }

    /// Shutter, ISO and focus, on the main screen in manual, where the exposure
    /// scale stands in auto - compensation means nothing once the photographer
    /// sets the exposure outright, and these were three taps down in the panel.
    ///
    /// One slider for whichever dial is chosen, as Halide does: three sliders
    /// stacked would take the height the viewfinder needs.
    var manualRow: some View {
        // One line, at the height of the exposure scale it replaces: the first
        // version stacked the slider under the chips and took sixteen points
        // off the viewfinder whenever M was on.
        HStack(spacing: 6) {
            dialChip(.shutter, model.shutterLabel)
            dialChip(.iso, "ISO \(Int(model.iso))")
            // Tapped again while chosen, focus goes back to auto.
            dialChip(.focus, model.manualFocus
                     ? String(format: "F%.2f", model.focusPosition) : "AF")
            switch manualDial {
            case .shutter:
                Slider(value: hudShowing($model.shutterPosition, symbol: "timer",
                                         fraction: { Double($0) }, text: { _ in model.shutterLabel }),
                       in: 0...1)
                    .onChange(of: model.shutterPosition) { _, _ in model.applyExposure() }
            case .iso:
                Slider(value: hudShowing($model.iso, symbol: "camera.aperture",
                                         fraction: { iso in
                                             // ISO on its own scale: each doubling one step.
                                             let range = model.controller.isoRange
                                             return log(Double(iso / range.lowerBound))
                                                 / log(Double(range.upperBound / range.lowerBound))
                                         }, text: { "ISO \(Int($0))" }),
                       in: model.controller.isoRange)
                    .onChange(of: model.iso) { _, _ in model.applyExposure() }
            case .focus:
                HStack {
                    Image(systemName: "camera.macro").font(.caption2)
                    Slider(value: Binding(get: { model.focusPosition },
                                          set: { value in
                                              if !model.manualFocus { model.manualFocus = true }
                                              model.focusPosition = value
                                          }),
                           in: 0...1)
                    Image(systemName: "mountain.2").font(.caption2)
                }
            }
        }
        .frame(height: 32)
        .tint(.yellow)
        .foregroundStyle(.white)
    }

    func dialChip(_ dial: ManualDial, _ title: String) -> some View {
        Button {
            if dial == .focus, manualDial == .focus, model.manualFocus {
                model.manualFocus = false
            }
            manualDial = dial
        } label: {
            Text(title)
                .font(.caption2.monospaced().weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(manualDial == dial ? .white.opacity(0.9) : .white.opacity(0.14),
                            in: Capsule())
                .foregroundStyle(manualDial == dial ? .black : .white)
        }
        .buttonStyle(.plain)
    }

    enum ManualDial { case shutter, iso, focus }

    var compensationRow: some View {
        HStack(alignment: .top, spacing: 12) {
            ExposureScale(value: hudShowing($model.exposureBias, symbol: "sun.max",
                                            fraction: { bias in
                                                // The scale's own ±2, as it is drawn.
                                                let hardware = model.controller.exposureBiasRange
                                                let low = max(-2, hardware.lowerBound)
                                                let high = min(2, hardware.upperBound)
                                                return Double((bias - low) / max(high - low, 0.01))
                                            }, text: { abs($0) < 0.05 ? "0 EV" : String(format: "%+.1f EV", $0) }),
                          hardwareRange: model.controller.exposureBiasRange)

            Button { model.exposureBias = 0 } label: {
                Text(evLabel)
                    .font(.caption2.monospaced().weight(.semibold))
                    .frame(width: 34, alignment: .trailing)
                    .foregroundStyle(isEVNeutral ? .white.opacity(0.45) : .yellow)
                    .padding(.top, 12)
            }
            .buttonStyle(.plain)
        }
    }

    /// A dial's binding that also shows the kit's HUD - from the hand only: a
    /// value set by a recipe or a reset shows nothing.
    func hudShowing<Value: BinaryFloatingPoint>(_ value: Binding<Value>, symbol: String,
                                                fraction: @escaping (Value) -> Double,
                                                text: @escaping (Value) -> String) -> Binding<Value> {
        Binding(get: { value.wrappedValue }, set: { new in
            value.wrappedValue = new
            hud.show(symbol: symbol, fraction: fraction(new), text: text(new))
        })
    }

    var isEVNeutral: Bool { abs(model.exposureBias) < 0.05 }

    var evLabel: String {
        isEVNeutral ? "0" : String(format: "%+.1f", model.exposureBias)
    }

    // MARK: - Lens row

    var lensRow: some View {
        VStack(spacing: 4) {
            // One small line where there were two, one of them title-sized. The
            // selected lens is already lit in the row beneath, so the large "1x"
            // repeated it; the focal length is the part that adds anything.
            // The zoom stays in it, small: during a pinch it reads values like 1.7x
            // that no lens button shows, and losing that readout would be a cost.
            Text(zoomLabel(model.controller.currentZoom) + "  ·  " + model.focalLengthLabel)
                .font(.caption2.monospaced())
                .foregroundStyle(.white.opacity(0.6))

            // The lenses in the middle; focus and flash at either side, where
            // there was empty space - both are touched between frames, and the
            // flash no longer needs a line of its own under the shutter.
            HStack(spacing: 0) {
                focusChip
                    .frame(width: 64, alignment: .leading)
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    ForEach(model.controller.availableZooms, id: \.self) { zoom in
                        Button { model.selectZoom(zoom) } label: {
                            Text(zoomLabel(zoom))
                                .font(.caption2.monospaced().weight(.semibold))
                                .followsPhone(model.level, active: !model.isVideoMode)
                                .frame(width: 40, height: 40)
                                .background(isCurrentZoom(zoom) ? .white.opacity(0.92)
                                                                : .white.opacity(0.14),
                                            in: Circle())
                                .foregroundStyle(isCurrentZoom(zoom) ? .black : .white)
                        }
                        .buttonStyle(.plain)
                    }

                    // Macro, beside the lenses because it is a choice of lens: the
                    // ultra-wide, held, cropped to a 1x framing.
                    if model.controller.macroAvailable {
                        Button { model.toggleMacro() } label: {
                            Image(systemName: "camera.macro")
                                .font(.system(size: 15, weight: .semibold))
                                .followsPhone(model.level, active: !model.isVideoMode)
                                .frame(width: 40, height: 40)
                                .background(model.controller.isMacro ? Color.yellow
                                                                     : .white.opacity(0.14),
                                            in: Circle())
                                .foregroundStyle(model.controller.isMacro ? .black : .white)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
                flashChip
                    .frame(width: 64, alignment: .trailing)
            }
            .padding(.horizontal, 18)
        }
        .foregroundStyle(.white)
    }

    /// AF: Auto keeps focusing, and a tap moves where; Lock holds the tapped
    /// distance. Shows MF while manual focus is set, and a tap gives focus back.
    var focusChip: some View {
        Button {
            if model.manualFocus {
                model.manualFocus = false
            } else {
                model.controller.focusMode = model.controller.focusMode == .auto ? .lock : .auto
            }
            Haptics.selection()
        } label: {
            VStack(spacing: 1) {
                Text(model.manualFocus ? "MF" : "AF")
                    .font(.system(size: 12, weight: .heavy).monospaced())
                Text(model.manualFocus ? String(localized: "MANUAL")
                     : model.controller.focusMode == .auto ? String(localized: "AUTO") : String(localized: "LOCK"))
                    .font(.system(size: 8, weight: .bold).monospaced())
            }
            .frame(width: 52, height: 40)
            .background(model.controller.focusMode == .lock || model.manualFocus
                            ? Color.yellow : .white.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(model.controller.focusMode == .lock || model.manualFocus
                                ? .black : .white)
            .followsPhone(model.level, active: !model.isVideoMode)
        }
        .buttonStyle(.plain)
    }

    /// Flash: off, auto or on, from the side of the lenses.
    @ViewBuilder
    var flashChip: some View {
        if model.controller.flashModes.isEmpty {
            Color.clear.frame(width: 52, height: 40)
        } else {
            Button { model.cycleFlash() } label: {
                VStack(spacing: 1) {
                    Image(systemName: model.controller.flashMode == .off ? "bolt.slash.fill"
                          : model.controller.flashMode == .auto ? "bolt.badge.automatic.fill"
                          : "bolt.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text(model.flashLabel.uppercased())
                        .font(.system(size: 8, weight: .bold).monospaced())
                }
                .frame(width: 52, height: 40)
                .background(model.controller.flashMode == .off ? .white.opacity(0.14) : Color.yellow,
                            in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(model.controller.flashMode == .off ? .white : .black)
                .followsPhone(model.level, active: !model.isVideoMode)
            }
            .buttonStyle(.plain)
        }
    }

    func isCurrentZoom(_ zoom: CGFloat) -> Bool {
        if model.controller.isMacro { return false }
        return abs(model.controller.currentZoom - zoom) < 0.01
    }

    func zoomLabel(_ zoom: CGFloat) -> String {
        zoom < 0.99 ? String(format: "%.1fx", zoom) : "\(Int(zoom.rounded()))x"
    }

}
