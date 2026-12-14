import AVKit
import CoreImage
import PhotosUI
import SwiftUI

/// The dark veil behind the look panel, a tap on which closes it. It rises with
/// the panel; its top edge is feathered over 160 pt so that no hard line is
/// seen travelling up the screen and settling at its top (Lucas, 30 Nov 2026).
///
/// A view of its own, not modifiers inside the panel: the camera screen's body
/// is one very large generic type, and nesting a mask in it made the Debug
/// build crash (EXC_BAD_ACCESS in SwiftUI while copying that type) as soon as
/// the panel opened.
private struct PanelVeil: View {
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.35)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 160)
            Color.black.opacity(0.35)
        }
        .ignoresSafeArea()
        // A tap anywhere closes, the feathered top included.
        .contentShape(Rectangle())
        .onTapGesture(perform: close)
    }
}

/// The chosen look's card in the strip, for its one sliding frame.
private struct ChosenLookKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

extension CameraScreen {
    // MARK: - Advanced panel

    /// Everything that is not framing or focus lives behind MODE, so the capture
    /// screen stays a viewfinder rather than a control surface.
    var panel: some View {
        ZStack(alignment: .bottom) {
            // The sheet covers the MODE button that opened it, so without these
            // two escapes there is no way back out at all.
            PanelVeil(close: closePanel)

            VStack(spacing: 10) {
                Capsule().fill(.white.opacity(0.3)).frame(width: 36, height: 4)

                // Scrolled, and capped at 46% of the screen, so the viewfinder stays
                // visible while a setting is being moved. A control you adjust
                // blind, against a preview the panel is covering, is a control you
                // adjust twice.
                ScrollView(showsIndicators: true) {
                    VStack(spacing: 14) {
                        // Everything above the divider is what gets touched between
                        // frames; everything below it is set once and forgotten.
                        lookPicker

                        if model.selectedLookID != nil {
                            labelledSlider(String(localized: "Intensity"),
                                           value: $model.intensity,
                                           range: 0...1,
                                           display: "\(Int(model.intensity * 100))%")
                        }

                        labelledSlider(String(localized: "Grain"),
                                       value: $model.grain,
                                       range: 0...1,
                                       display: model.grain < 0.005
                                           ? String(localized: "off") : "\(Int(model.grain * 100))%")

                        labelledSlider(String(localized: "Halation"),
                                       value: $model.halation,
                                       range: 0...1,
                                       display: model.halation < 0.005
                                           ? String(localized: "off") : "\(Int(model.halation * 100))%")

                        labelledSlider(String(localized: "Black"),
                                       value: $model.blackPoint,
                                       range: -0.4...0.4,
                                       display: blackPointLabel)

                        saveOptionsRow

                        Divider().overlay(.white.opacity(0.15))

                        bokehRow

                        labelledSlider(String(localized: "Temp"),
                                       value: hudShowing($model.temperature, symbol: "thermometer.medium",
                                                         fraction: { Double(($0 + 1) / 2) },
                                                         text: { abs($0) < 0.005 ? "0" : String(format: "%+.0f", $0 * 100) }),
                                       range: -1...1,
                                       display: abs(model.temperature) < 0.005
                                           ? "0" : String(format: "%+.0f", model.temperature * 100))
                        labelledSlider(String(localized: "Tint"),
                                       value: $model.tint,
                                       range: -1...1,
                                       display: abs(model.tint) < 0.005
                                           ? "0" : String(format: "%+.0f", model.tint * 100))
                        labelledSlider(String(localized: "Vignette"),
                                       value: $model.vignette,
                                       range: 0...1,
                                       display: model.vignette < 0.005
                                           ? String(localized: "off") : "\(Int(model.vignette * 100))%")
                        labelledSlider(String(localized: "Lens"),
                                       value: $model.lensCharacter,
                                       range: 0...1,
                                       display: model.lensCharacter < 0.005
                                           ? String(localized: "off") : "\(Int(model.lensCharacter * 100))%")

                        aspectSelector
                        longExposureRow
                        aidsRow
                        timerRow


                        recipesRow
                    }
                    .padding(.bottom, 4)
                }
                .frame(maxHeight: UIScreen.main.bounds.height * 0.46)

                Button { closePanel() } label: {
                    Text("Close")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(16)
            .background(.black.opacity(0.94), in: RoundedRectangle(cornerRadius: 18))
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onEnded { value in
                        if value.translation.height > 40 { closePanel() }
                    }
            )
        }
    }

    /// Depth is a property of the capture, so this cannot be shown live and does
    /// nothing at all on a single-lens device.
    var bokehRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            labelledSlider(String(localized: "Bokeh"),
                           value: $model.bokeh,
                           range: 0...1,
                           display: model.bokeh < 0.005
                               ? String(localized: "off") : "f/\(String(format: "%.1f", 22 - model.bokeh * 20.6))")
            Text(model.controller.hasDepth
                    ? String(localized: "Applied at capture, from measured depth - not shown live.")
                    : String(localized: "This camera measures no depth. Try 24 MP mode."))
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
                .padding(.leading, 62)
        }
        .opacity(model.controller.hasDepth ? 1 : 0.4)
    }

    func closePanel() {
        withAnimation(.easeOut(duration: 0.18)) { showsPanel = false }
    }

    /// Handheld low light. The same stacking as a long exposure, with every frame
    /// registered against the first - the difference between the two modes is
    /// intent, not degree.
    var longExposureRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Long").font(.caption2.monospaced())
                    .frame(width: 62, alignment: .leading)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(LongExposure.allCases) { option in
                            toggleChip(option.label,
                                       on: model.longExposure == option,
                                       enabled: true) {
                                model.longExposure = option
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            if model.longExposure != .off {
                Text("Stacked from preview frames - lower resolution, no ProRAW.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.leading, 62)
            }
        }
        .foregroundStyle(.white.opacity(0.9))
    }

    var blackPointLabel: String {
        if abs(model.blackPoint) < 0.005 { return "0" }
        return String(format: "%+.0f", model.blackPoint * 100)
    }

    /// Named renderings. Tap to recall, long-press to overwrite or remove.
    ///
    /// The whole point of naming a treatment is being able to come back to it, and
    /// once look, intensity, grain, halation, black point and white balance are all
    /// in play, coming back to one from memory stops being realistic.
    var recipesRow: some View {
        HStack(spacing: 6) {
            Text("Recipe").font(.caption2.monospaced())
                .frame(width: 62, alignment: .leading)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.recipes) { recipe in
                        Button { model.applyRecipe(recipe) } label: {
                            Text(recipe.name)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(model.activeRecipeID == recipe.id
                                                ? .white.opacity(0.9) : .white.opacity(0.14),
                                            in: Capsule())
                                .foregroundStyle(model.activeRecipeID == recipe.id
                                                    ? .black : .white)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Update from current settings") {
                                model.updateRecipe(recipe)
                            }
                            Button("Delete", role: .destructive) {
                                model.deleteRecipe(recipe)
                            }
                        }
                    }

                    Button {
                        recipeName = ""
                        showsRecipeNamer = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption2.weight(.semibold))
                            .frame(width: 28, height: 26)
                            .background(.white.opacity(0.14), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 2)
            }
        }
        .foregroundStyle(.white.opacity(0.9))
        .alert("Save recipe", isPresented: $showsRecipeNamer) {
            TextField("Name", text: $recipeName)
            Button("Save") { model.saveRecipe(named: recipeName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(String(localized: "Stores the look, intensity, grain, halation, black point and white balance. Framing and resolution are left alone."))
        }
    }

    /// Viewfinder aids. Neither reaches the file.
    var aidsRow: some View {
        HStack(spacing: 6) {
            Text("Aids").font(.caption2.monospaced())
                .frame(width: 62, alignment: .leading)
            toggleChip(String(localized: "Grid"), on: model.showsGrid, enabled: true) {
                model.showsGrid.toggle()
            }
            toggleChip(String(localized: "Zebras"), on: model.showsZebras, enabled: true) {
                model.showsZebras.toggle()
            }
            toggleChip(String(localized: "Peaking"), on: model.showsPeaking, enabled: true) {
                model.showsPeaking.toggle()
            }
            toggleChip(String(localized: "Histo"), on: model.showsHistogram, enabled: true) {
                model.showsHistogram.toggle()
            }
            Spacer()
        }
        .foregroundStyle(.white.opacity(0.9))
    }

    var timerRow: some View {
        HStack(spacing: 6) {
            Text("Timer").font(.caption2.monospaced())
                .frame(width: 62, alignment: .leading)
            ForEach([0, 3, 10], id: \.self) { seconds in
                toggleChip(seconds == 0 ? String(localized: "Off") : "\(seconds)s",
                           on: model.timerSeconds == seconds,
                           enabled: true) {
                    model.timerSeconds = seconds
                }
            }
            Spacer()
        }
        .foregroundStyle(.white.opacity(0.9))
    }

    var aspectSelector: some View {
        HStack(spacing: 6) {
            Text("Frame").font(.caption2.monospaced())
                .frame(width: 62, alignment: .leading)
            ForEach(AspectRatio.allCases) { ratio in
                toggleChip(ratio.rawValue, on: model.aspect == ratio, enabled: true) {
                    model.aspect = ratio
                }
            }
            Spacer()
        }
        .foregroundStyle(.white.opacity(0.9))
    }

    /// What the shutter leaves behind. Three outputs that differ in what they
    /// keep, not merely in how hard they are compressed.
    var saveOptionsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Save").font(.caption2.monospaced())
                    .frame(width: 62, alignment: .leading)
                toggleChip(String(localized: "Neutral"), on: model.saveOptions.neutral, enabled: true) {
                    model.saveOptions.neutral.toggle()
                }
                toggleChip(String(localized: "Look"), on: model.saveOptions.looked, enabled: true) {
                    model.saveOptions.looked.toggle()
                }
                toggleChip(String(localized: "Max"), on: model.saveOptions.lookedFull, enabled: true) {
                    model.saveOptions.lookedFull.toggle()
                }
                toggleChip(String(localized: "Compressed"), on: model.saveOptions.compressed, enabled: true) {
                    model.saveOptions.compressed.toggle()
                }
                Spacer()
            }

            Text(saveOptionsExplanation)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
                .padding(.leading, 62)
        }
        .foregroundStyle(.white.opacity(0.9))
    }

    /// Said out loud, because "ProRAW" here is a full-quality *render* and not a
    /// raw file - a DNG has nowhere to store a look.
    var saveOptionsExplanation: String {
        var lines: [String] = []
        if model.saveOptions.neutral {
            lines.append(model.controller.captureFormat == .processed
                            ? String(localized: "Neutral: full quality, no look (no DNG on this setting)")
                            : String(localized: "Neutral: the DNG, untouched"))
        }
        if model.saveOptions.looked {
            lines.append(String(localized: "Look: the photograph as made, everyday quality"))
        }
        if model.saveOptions.lookedFull {
            lines.append(String(localized: "Max: the look at full quality - heavy, and a render rather than a raw file"))
        }
        if model.saveOptions.compressed {
            lines.append(String(localized: "Compressed: light JPEG"))
        }
        return lines.isEmpty ? String(localized: "Nothing will be saved.") : lines.joined(separator: " · ")
    }

    func toggleChip(_ title: String,
                            on: Bool,
                            enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(on ? .white.opacity(0.9) : .white.opacity(0.14), in: Capsule())
                .foregroundStyle(on ? .black : .white)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    var lookPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                lookCard(title: String(localized: "Neutral"),
                         image: model.lookPreviews[""],
                         selected: model.selectedLookID == nil) {
                    model.selectedLookID = nil
                }
                ForEach(model.looks) { look in
                    // Pro's looks are shown to everyone, on the same sample
                    // photograph: what they do can be seen before it is bought.
                    let locked = look.isPro && !store.isPro
                    lookCard(title: look.name,
                             image: model.lookPreviews[look.id],
                             selected: model.selectedLookID == look.id,
                             locked: locked) {
                        if locked { showsPro = true } else { model.selectedLookID = look.id }
                    }
                }

                // Your own cubes and presets, without going through a rebuild.
                Button {
                    if store.isPro { showsLUTImporter = true } else { showsPro = true }
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.semibold))
                        .frame(width: 30, height: 30)
                        .background(.white.opacity(0.14), in: Circle())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                // Renaming, removing and exporting, beside the import that brings
                // things in - the end of the strip is where people look for them.
                Button { showsPresetManager = true } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .frame(width: 30, height: 30)
                        .background(.white.opacity(0.14), in: Circle())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 2)
            // One frame for the chosen look, drawn over the strip where its card
            // is, so that it slides from card to card (the kit's pill). A frame
            // in each card, matched from one to the next, crossfaded the old and
            // the new on the way and left a faint second frame behind.
            .overlayPreferenceValue(ChosenLookKey.self) { anchor in
                GeometryReader { proxy in
                    if let anchor {
                        let card = proxy[anchor]
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(.white, lineWidth: 2)
                            .frame(width: card.width, height: card.height)
                            .offset(x: card.minX, y: card.minY)
                    }
                }
                .allowsHitTesting(false)
            }
            // Only the selection frame moves to the new look.
            .animation(reduceMotion ? nil : KaonaMotion.pill, value: model.selectedLookID)
        }
        // Several at once: a folder of presets is how they arrive, and picking
        // twenty-two files one by one is the kind of chore this was meant to end.
        .fileImporter(isPresented: $showsLUTImporter,
                      allowedContentTypes: [.data],
                      allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls):
                model.importLooks(from: urls) { message in lutError = message }
            case let .failure(error):
                lutError = error.localizedDescription
            }
        }
        .alert("Import failed",
               isPresented: Binding(get: { lutError != nil },
                                    set: { if !$0 { lutError = nil } })) {
            Button("OK", role: .cancel) { lutError = nil }
        } message: {
            Text(lutError ?? "")
        }
    }

    /// A look shown on the scene in front of the camera, with its name beneath.
    ///
    /// The name alone was never enough: "Blue" and "Classic" describe a intention,
    /// not a result, and the result depends entirely on what is being pointed at.
    func lookCard(title: String,
                          image: UIImage?,
                          selected: Bool,
                          locked: Bool = false,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.white.opacity(0.10))
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                }
                // Clipped to the square itself. The clip used to be on the image,
                // whose own bounds - once scaled to fill - ran past the card, so a
                // tall picture spilled down over the title beneath it.
                .frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(.white.opacity(0.2), lineWidth: 1)
                )
                // Where the chosen look's frame goes: the strip draws it.
                .anchorPreference(key: ChosenLookKey.self, value: .bounds) { selected ? $0 : nil }
                .overlay(alignment: .topTrailing) {
                    if locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(4)
                            .background(.yellow, in: Circle())
                            .padding(3)
                    }
                }

                Text(title)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .white : .white.opacity(0.6))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 64)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: locked ? "\(title), Kaona Pro" : title))
    }

    func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? .white.opacity(0.92) : .white.opacity(0.14), in: Capsule())
                .foregroundStyle(selected ? .black : .white)
        }
        .buttonStyle(.plain)
    }

    func labelledSlider(_ title: String,
                                value: Binding<Float>,
                                range: ClosedRange<Float>,
                                display: String,
                                onCommit: (() -> Void)? = nil) -> some View {
        HStack {
            Text(title).font(.caption2.monospaced())
                .frame(width: 62, alignment: .leading)
            Slider(value: value, in: range) { editing in
                if !editing { onCommit?() }
            }
            Text(display).font(.caption2.monospaced())
                .frame(width: 52, alignment: .trailing)
        }
        .foregroundStyle(.white.opacity(0.9))
    }

    @ViewBuilder
    var toast: some View {
        if let text = model.toast {
            Text(text)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.7), in: Capsule())
                .foregroundStyle(.white)
                .padding(.top, 60)
                .transition(.opacity)
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(2))
                    withAnimation { model.toast = nil }
                }
        }
    }
}
