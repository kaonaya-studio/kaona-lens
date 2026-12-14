import AVKit
import CoreImage
import PhotosUI
import SwiftUI

extension CameraScreen {
    // MARK: - Bottom bar

    /// The shutter sits on the screen's axis, and making that true took explicit
    /// widths rather than spacers.
    ///
    /// One control on the left and two on the right meant the spacers balanced the
    /// *groups*, not the centre, and the shutter ended up a good thirty points left
    /// of where a thumb reaches for it. Equal flanks fix it, whatever either flank
    /// happens to contain.
    /// The shot just taken, once its thumbnail has arrived.
    private var landedThumbnail: String? {
        guard let id = model.landedShotID, model.thumbnails[id] != nil,
              model.shots.first?.id == id else { return nil }
        return id
    }

    /// From the gallery button to the middle of the viewfinder, where the
    /// photograph's flight begins.
    private var flightStart: CGSize {
        let screen = UIScreen.main.bounds
        guard thumbnailFrame.width > 0 else { return CGSize(width: 140, height: -320) }
        return CGSize(width: screen.midX - thumbnailFrame.midX,
                      height: screen.midY * 0.85 - thumbnailFrame.midY)
    }

    var bottomBar: some View {
        HStack(spacing: 0) {
            // 52 + 8 + 52 = 112, exactly the width of the flank opposite. The
            // shutter stays centred because both sides weigh the same, which is
            // the arrangement a third button on the right would have destroyed.
            HStack(spacing: 8) {
                Button { showsGallery = true } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(.white.opacity(0.10))
                            .frame(width: 52, height: 52)
                        if let last = model.shots.first,
                           let image = model.thumbnails[last.id] {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .followsPhone(model.level, active: !model.isVideoMode)
                    // Outside followsPhone: with the phone sideways the flight
                    // still comes from the viewfinder, not from a rotated side.
                    .galleryFlight(trigger: flightID, from: flightStart, enabled: !reduceMotion)
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { thumbnailFrame = $0 }
                // The flight starts once the new photograph's thumbnail exists, so
                // what flies is the photograph itself.
                .onChange(of: landedThumbnail) { _, landed in
                    if let landed { flightID = landed }
                }

                nightButton

                Spacer(minLength: 0)
            }
            .frame(width: 112)

            Spacer(minLength: 0)

            VStack(spacing: 10) {
                if model.isVideoMode { recordButton } else { shutterButton }

                if model.isVideoMode {
                    Text(timecode(model.controller.recordedSeconds))
                        .font(.system(size: 11, weight: .bold).monospaced())
                        .foregroundStyle(model.controller.isRecording ? .red : .white.opacity(0.45))
                }
                // No line for night mode here. One that appeared only with the
                // moon chosen narrowed the viewfinder by twelve points, and one
                // kept there invisibly narrowed it by twenty for good; the
                // shutter itself now says HAND or REST and the duration.

            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button { model.toggleCamera() } label: {
                    Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90.camera")
                        .font(.caption)
                        .followsPhone(model.level, active: !model.isVideoMode)
                        .frame(width: 52, height: 40)
                        .background(model.controller.position == .front
                                        ? .white.opacity(0.9) : .white.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(model.controller.position == .front ? .black : .white)
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(.easeOut(duration: 0.18)) { showsPanel.toggle() }
                } label: {
                    Text("MODE")
                        .font(.caption2.monospaced().weight(.bold))
                        .followsPhone(model.level, active: !model.isVideoMode)
                        .frame(width: 52, height: 40)
                        .background(showsPanel ? .white.opacity(0.9) : .white.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(showsPanel ? .black : .white)
                }
                .buttonStyle(.plain)
            }
            .frame(width: 112)
        }
    }

    /// Night mode, out of the panel and onto the bar.
    ///
    /// It was three taps deep - open MODE, scroll, choose - for a setting whose
    /// whole purpose is to be reached in the dark, in the moment, before the light
    /// changes. The button carries its own state so the answer to "is night on"
    /// costs a glance rather than a tap.
    func timecode(_ seconds: Double) -> String {
        String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    func logPreviewSize(_ size: CGSize) {
        let screen = UIScreen.main.bounds.width
        Diagnostics.log(String(format:
            "layout: preview %.0fx%.0f pt on a %.0f pt screen, %.0f pt of side bars, aspect %@",
            size.width, size.height, screen, max(0, screen - size.width), model.aspect.rawValue))
    }

    var isStacking: Bool { model.nightSeconds > 0 || model.longExposure != .off }

    var stackingLabel: String? {
        if model.longExposure != .off { return model.longExposure.label }
        if model.nightSeconds > 0 { return "\(model.nightSeconds)s" }
        return nil
    }

    var nightButton: some View {
        Button {
            // Logged, because three rounds of testing produced ordinary photographs
            // and no stacks, and nothing recorded said whether the button had even
            // been pressed. Instrumenting the state was not enough; the gesture had
            // to be instrumented too.
            Diagnostics.log("tap: moon, picker " + (showsNightPicker ? "closing" : "opening"))
            withAnimation(.easeOut(duration: 0.16)) { showsNightPicker.toggle() }
        } label: {
            VStack(spacing: 1) {
                Image(systemName: isStacking ? "moon.stars.fill" : "moon")
                    .font(.system(size: 13))
                if let label = stackingLabel {
                    Text(label)
                        .font(.system(size: 9, weight: .bold).monospaced())
                }
            }
            .followsPhone(model.level, active: !model.isVideoMode)
            .frame(width: 52, height: 40)
            .background(isStacking ? .white.opacity(0.9) : .white.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(isStacking ? .black : .white)
        }
        .buttonStyle(.plain)
    }

    /// The durations, shown only while being chosen.
    ///
    /// Two rows, because there are genuinely two methods and choosing between
    /// them by duration alone would be a lie. Handheld stacks the viewfinder:
    /// many short frames, aligned, which gathers far more light than a burst of
    /// stills could in the same seconds. Resting stacks full-resolution frames
    /// with the exposure commanded outright - twenty-four megapixels instead of
    /// 1200x1600, and a second of shutter per frame instead of a thirtieth.
    ///
    /// The second row was reachable only from inside the panel, three taps down,
    /// which is why it went untested while the first row was used instead.
    var nightPicker: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Text("Hand").font(.system(size: 9).monospaced())
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 34, alignment: .leading)
                ForEach([0, 1, 2, 3, 5], id: \.self) { seconds in
                    Button {
                        model.nightSeconds = seconds
                        Haptics.tick()
                        withAnimation(.easeOut(duration: 0.16)) { showsNightPicker = false }
                    } label: {
                        Text(seconds == 0 ? String(localized: "Off") : "\(seconds)s")
                            .font(.caption2.monospaced().weight(.semibold))
                            .frame(width: 38, height: 30)
                            .background(model.nightSeconds == seconds
                                            ? .white.opacity(0.9) : .white.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 8))
                            .foregroundStyle(model.nightSeconds == seconds ? .black : .white)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 6) {
                Text("Rest").font(.system(size: 9).monospaced())
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 34, alignment: .leading)
                ForEach([LongExposure.fourSeconds, .eightSeconds,
                         .fifteenSeconds, .thirtySeconds], id: \.id) { option in
                    Button {
                        model.longExposure = option
                        Haptics.tick()
                        withAnimation(.easeOut(duration: 0.16)) { showsNightPicker = false }
                    } label: {
                        Text(option.label)
                            .font(.caption2.monospaced().weight(.semibold))
                            .frame(width: 38, height: 30)
                            .background(model.longExposure == option
                                            ? .white.opacity(0.9) : .white.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 8))
                            .foregroundStyle(model.longExposure == option ? .black : .white)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(nightExplanation)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        // Opaque. Anything less and the lens selector underneath shows through the
        // durations, which is both ugly and genuinely confusing - two rows of
        // numbers occupying the same space, only one of them tappable.
        .background(Color.black, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.12), lineWidth: 1))
        .padding(.horizontal, 20)
    }

    var nightExplanation: String {
        if model.longExposure != .off {
            return String(localized: "Full-resolution frames, exposure commanded - rest the phone on something.")
        }
        if model.nightSeconds > 0 {
            return String(localized: "Frames aligned before averaging - hold still, no tripod needed.")
        }
        return String(localized: "Hand: many short frames, aligned. Rest: full-resolution long frames.")
    }
    /// Video fills the glass.
    ///
    /// The photo screen shows the frame in a window with the controls laid out below
    /// it, which is right for composing a still: the shape of the photograph is the
    /// subject of the screen. Recording is the opposite - the shape being recorded is
    /// the whole screen, and a 16:9 image shown inside a 4:3 window on a portrait
    /// phone is a postage stamp of what is actually being captured.
    ///
    /// So the preview goes edge to edge and the controls float on top, which is how
    /// both Blackmagic and Cinema P3 lay out and why they are legible while filming.
    var videoLayout: some View {
        ZStack {
            MetalPreviewView(pipeline: model.pipeline, controller: model.controller)
                .ignoresSafeArea()
                .overlay { if model.showsGrid { RuleOfThirdsGrid() } }
                .overlay(alignment: .topTrailing) {
                    if let data = model.controller.histogram {
                        HistogramView(data: data).padding(10)
                    }
                }

            VStack(spacing: 0) {
                // Three rows rather than one: on a portrait screen a single row
                // squeezed every switch until 24, 30 and 60 could not be read.
                // Each row scrolls sideways if a landscape-sized set of options
                // does not fit, instead of being compressed.
                ZStack {
                    modeSwitch
                    HStack {
                        Spacer(minLength: 0)
                        Text(timecode(model.controller.recordedSeconds))
                            .font(.system(size: 14, weight: .bold).monospaced())
                            .foregroundStyle(model.controller.isRecording ? .red : .white.opacity(0.6))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if model.controller.videoSpeed != .slowMotion { resolutionSwitch }
                        if model.controller.videoSpeed == .normal { frameRateSwitch }
                        stabilisationSwitch
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.top, 8)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        speedSwitch
                        if model.controller.videoSpeed == .timeLapse { intervalSwitch }
                        if model.controller.videoSpeed == .slowMotion {
                            slowFactorSwitch
                            rampToggle
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.top, 6)

                // What the chosen speed does, in words: the rate filmed and what
                // a minute becomes.
                Text(speedSummary)
                    .font(.system(size: 11, weight: .semibold).monospaced())
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.top, 4)
                    .opacity(model.controller.videoSpeed == .normal ? 0 : 1)

                if model.controller.isRenderingSlowMotion {
                    HStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text("Slowing the clip…")
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(.top, 8)
                }

                Spacer(minLength: 0)

                lensRow

                HStack {
                    Button { showsGallery = true } label: {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(.white.opacity(0.14))
                            .frame(width: 46, height: 46)
                            .overlay(Image(systemName: "photo.on.rectangle")
                                        .font(.caption).foregroundStyle(.white))
                    }
                    .buttonStyle(.plain)

                    Spacer()
                    recordButton
                    Spacer()

                    Button {
                        withAnimation(.easeOut(duration: 0.18)) { showsPanel.toggle() }
                    } label: {
                        Text("LOOK")
                            .font(.caption2.monospaced().weight(.bold))
                            .frame(width: 46, height: 40)
                            .background(showsPanel ? .white.opacity(0.9) : .white.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(showsPanel ? .black : .white)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 24)
                .padding(.top, 10)
                .padding(.bottom, 10)
            }
        }
    }

    /// Normal, slow motion or time-lapse.
    var speedSwitch: some View {
        HStack(spacing: 0) {
            ForEach(VideoSpeed.allCases, id: \.self) { speed in
                Button {
                    model.controller.setVideoSpeed(speed)
                } label: {
                    Text(LocalizedStringKey(speed.rawValue))
                        .font(.system(size: 12, weight: .bold).monospaced())
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .fixedSize()
                        .background(model.controller.videoSpeed == speed
                                        ? Color.yellow : .clear,
                                    in: Capsule())
                        .foregroundStyle(model.controller.videoSpeed == speed
                                            ? .black : .white.opacity(0.6))
                }
                .buttonStyle(.plain)
                .disabled(model.controller.isRecording)
            }
        }
        .padding(2)
        .background(.white.opacity(0.10), in: Capsule())
    }

    /// How much faster a time-lapse plays, as a speed. Each frame kept becomes a
    /// thirtieth of a second of clip, so keeping one a second is thirty times
    /// faster than life.
    var intervalSwitch: some View {
        HStack(spacing: 0) {
            ForEach([0.0, 0.5, 1.0, 2.0, 5.0, 10.0], id: \.self) { seconds in
                Button {
                    model.controller.timeLapseInterval = seconds
                } label: {
                    Text(seconds == 0 ? String(localized: "AUTO") : "×\(Int((seconds * 30).rounded()))")
                        .font(.system(size: 12, weight: .bold).monospaced())
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .fixedSize()
                        .background(model.controller.timeLapseInterval == seconds
                                        ? .white.opacity(0.9) : .clear,
                                    in: Capsule())
                        .foregroundStyle(model.controller.timeLapseInterval == seconds
                                            ? .black : .white.opacity(0.6))
                }
                .buttonStyle(.plain)
                .disabled(model.controller.isRecording)
            }
        }
        .padding(2)
        .background(.white.opacity(0.10), in: Capsule())
    }

    /// Two, four or eight times slower.
    var slowFactorSwitch: some View {
        HStack(spacing: 0) {
            ForEach([2, 4, 8], id: \.self) { factor in
                Button {
                    model.controller.setSlowFactor(factor)
                } label: {
                    Text("\(factor)×")
                        .font(.system(size: 12, weight: .bold).monospaced())
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .fixedSize()
                        .background(model.controller.slowFactor == factor
                                        ? .white.opacity(0.9) : .clear,
                                    in: Capsule())
                        .foregroundStyle(model.controller.slowFactor == factor
                                            ? .black : .white.opacity(0.6))
                }
                .buttonStyle(.plain)
                .disabled(model.controller.isRecording)
            }
        }
        .padding(2)
        .background(.white.opacity(0.10), in: Capsule())
    }

    /// Normal speed for a moment at each end, as Apple's slow motion has it.
    var rampToggle: some View {
        Button {
            model.controller.slowRamp.toggle()
        } label: {
            Text("RAMP")
                .font(.system(size: 12, weight: .bold).monospaced())
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .fixedSize()
                .background(model.controller.slowRamp ? .white.opacity(0.9) : .white.opacity(0.10),
                            in: Capsule())
                .foregroundStyle(model.controller.slowRamp ? .black : .white.opacity(0.6))
        }
        .buttonStyle(.plain)
        .disabled(model.controller.isRecording)
    }

    var speedSummary: String {
        let controller = model.controller
        switch controller.videoSpeed {
        case .normal:
            return " "
        case .slowMotion:
            return String(localized: "\(controller.videoFrameRate) fps · plays \(controller.slowFactor)× slower")
                + (controller.slowRamp ? " · " + String(localized: "normal speed at each end") : "")
        case .timeLapse where controller.timeLapseInterval <= 0:
            return String(localized: "Auto · sped up as you film, the clip stays under 40 s")
        case .timeLapse:
            let interval = controller.timeLapseInterval
            let clipPerMinute = 60 / interval / 30
            let every = interval < 1 ? "½ s" : "\(Int(interval)) s"
            let clip = clipPerMinute < 1 ? String(format: "%.1f s", clipPerMinute)
                                         : "\(Int(clipPerMinute.rounded())) s"
            return String(localized: "1 frame every \(every) · 1 min → \(clip)")
        }
    }

    /// Stabilisation, offered rather than imposed.
    var stabilisationSwitch: some View {
        Button {
            let modes = model.controller.availableStabilisation
            guard let index = modes.firstIndex(of: model.controller.stabilisation) else {
                model.controller.stabilisation = modes.first ?? .off
                return
            }
            model.controller.stabilisation = modes[(index + 1) % modes.count]
            Haptics.tick()
        } label: {
            Text(stabilisationLabel)
                .font(.system(size: 12, weight: .bold).monospaced())
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(model.controller.stabilisation == .off
                                ? .white.opacity(0.10) : .white.opacity(0.9),
                            in: Capsule())
                .foregroundStyle(model.controller.stabilisation == .off
                                    ? .white.opacity(0.6) : .black)
        }
        .buttonStyle(.plain)
        .disabled(model.controller.isRecording)
    }

    var stabilisationLabel: String {
        switch model.controller.stabilisation {
        case .off: return String(localized: "STAB OFF")
        case .standard: return String(localized: "STAB LOW")
        case .cinematic: return String(localized: "STAB HIGH")
        case .cinematicExtended: return String(localized: "STAB MAX")
        default: return String(localized: "IS")
        }
    }

    /// Photo or video, above the shutter it changes the meaning of.
    /// The lit side slides across (the kit's pill); the screen itself changes
    /// at once, as before.
    var modeSwitch: some View {
        KaonaModeSwitch(isVideo: model.isVideoMode, disabled: model.controller.isRecording) { video in
            model.isVideoMode = video
        }
    }

    /// 1080 or 4K.
    var resolutionSwitch: some View {
        HStack(spacing: 0) {
            ForEach([1080, 2160], id: \.self) { lines in
                Button {
                    model.controller.setVideoHeight(lines)
                } label: {
                    Text(lines == 2160 ? "4K" : "HD")
                        .font(.system(size: 12, weight: .bold).monospaced())
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .fixedSize()
                        .background(model.controller.videoHeight == lines
                                        ? .white.opacity(0.9) : .clear,
                                    in: Capsule())
                        .foregroundStyle(model.controller.videoHeight == lines
                                            ? .black : .white.opacity(0.6))
                }
                .buttonStyle(.plain)
                .disabled(model.controller.isRecording)
            }
        }
        .padding(2)
        .background(.white.opacity(0.10), in: Capsule())
    }

    /// Frame rate, shown only when it means something.
    var frameRateSwitch: some View {
        HStack(spacing: 0) {
            ForEach(model.controller.availableFrameRates, id: \.self) { fps in
                Button {
                    model.controller.setVideoFrameRate(fps)
                } label: {
                    Text("\(fps)")
                        .font(.system(size: 12, weight: .bold).monospaced())
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .fixedSize()
                        .background(model.controller.videoFrameRate == fps
                                        ? .white.opacity(0.9) : .clear,
                                    in: Capsule())
                        .foregroundStyle(model.controller.videoFrameRate == fps
                                            ? .black : .white.opacity(0.6))
                }
                .buttonStyle(.plain)
                .disabled(model.controller.isRecording)
            }
        }
        .padding(2)
        .background(.white.opacity(0.10), in: Capsule())
    }

    /// The record button, which is the shutter wearing a different shape.
    var recordButton: some View {
        Button {
            model.toggleRecording()
        } label: {
            ZStack {
                Circle().stroke(.white, lineWidth: 3).frame(width: 68, height: 68)
                // A circle that becomes a square, which is the one piece of camera
                // iconography everybody already reads without being told.
                RoundedRectangle(cornerRadius: model.controller.isRecording ? 6 : 27)
                    .fill(.red)
                    .frame(width: model.controller.isRecording ? 28 : 54,
                           height: model.controller.isRecording ? 28 : 54)
                    .animation(.easeOut(duration: 0.18), value: model.controller.isRecording)
            }
        }
        .buttonStyle(.plain)
        .disabled(model.controller.status != .running)
    }

    var shutterButton: some View {
        Button {
            withAnimation(.easeOut(duration: 0.06)) { shutterFlash = true }
            withAnimation(.easeIn(duration: 0.18).delay(0.06)) { shutterFlash = false }
            model.shutter()
        } label: {
            ZStack {
                Circle()
                    .fill(isStacking ? Color.red.opacity(0.85) : .white)
                    .frame(width: 68, height: 68)
                    .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 3).padding(-6))
                    .opacity(model.controller.isCapturing ? 0.4 : 1)

                // The ring - the only feedback during a stack, which can run half
                // a minute - is drawn as an overlay below.

                // What this press is about to do, written on the thing being
                // pressed. A stack mode set a minute ago on a different screen is
                // invisible at the moment it matters: an eight-second exposure was
                // armed, the app was reinstalled, the selection went back to off,
                // and the next press took an ordinary photograph that looked like a
                // failure of the feature rather than of the state.
                if let label = stackingLabel, model.controller.longExposureProgress == 0 {
                    VStack(spacing: 0) {
                        Text(model.longExposure != .off ? String(localized: "REST") : String(localized: "HAND"))
                            .font(.system(size: 8, weight: .bold).monospaced())
                        Text(label)
                            .font(.system(size: 13, weight: .heavy).monospaced())
                    }
                    .foregroundStyle(.white)
                }
            }
            .frame(width: 68, height: 68)
            // An overlay, so the ring is drawn round the button without making
            // the button - and the row it sits in - any taller.
            .overlay {
                if model.controller.longExposureProgress > 0 {
                    Circle()
                        .trim(from: 0, to: model.controller.longExposureProgress)
                        .stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .frame(width: 80, height: 80)
                        .rotationEffect(.degrees(-90))
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(model.controller.isCapturing || model.controller.status != .running)
    }
}
