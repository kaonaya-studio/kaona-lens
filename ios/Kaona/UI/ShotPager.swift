import CoreLocation
import AVKit
import CoreImage
import PhotosUI
import SwiftUI


/// Wraps a picked image so `fullScreenCover(item:)` has something Identifiable.
struct ImportedPhoto: Identifiable {
    let id = UUID()
    let image: CIImage
    /// The library photograph it came from, so an edit of it can be reopened.
    var assetID: String? = nil
}

/// The session's frames, swipeable.
///
/// Paging rather than one shot at a time: comparing two frames of the same scene
/// is the whole reason to look at them on the phone, and going back to a grid
/// between each one destroys that.
struct ShotPager: View {
    let shots: [CameraViewModel.Shot]
    let startID: String
    let pipeline: RenderPipeline
    let looks: [Look]
    let onDelete: (CameraViewModel.Shot) -> Void
    let onEdited: (PhotoEditor.Result) -> Void
    let lookName: (String?) -> String?
    let onAdopt: (Recipe, String) -> Void
    var onClipEdited: (CameraViewModel.Shot, ShotStore.VideoNote) -> Void = { _, _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var selection: String = ""
    @State private var editing: CameraViewModel.Shot?
    @State private var namingRecipe = false
    @State private var newRecipeName = ""
    @State private var infoRequest: PageWithInfo<EmptyView>.InfoRequest?
    @State private var editingClip: CameraViewModel.Shot?
    @State private var sharingPhoto: CameraViewModel.Shot?
    @State private var sharing: SharedFile?
    @State private var preparingShare = false
    /// The map of every photograph, opened from one's information.
    @State private var mapFocus: MapFocus?
    /// The current photograph's place among the library's favourites; nil when
    /// the library cannot say, and then there is no heart.
    @State private var favorite: Bool?
    /// Whether it has Lens's own star (`Starred`).
    @State private var starred = false
    /// Whether the heart may write to the library: asked on its first tap.
    @State private var heartConsent = LibraryHeart.consent
    @State private var askingHeart = false
    /// Whether the photograph on screen is zoomed in: then neither the pages
    /// nor the information and pull-to-close scroll - one finger pans it.
    @State private var zoomed = false

    private struct MapFocus: Identifiable {
        let id = UUID()
        let coordinate: CLLocationCoordinate2D
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                header

                TabView(selection: $selection) {
                    ForEach(shots) { shot in
                        PageWithInfo(shot: shot, lookName: lookName,
                                     infoRequest: infoRequest.map {
                                         .init(shotID: $0.shotID, count: $0.count)
                                     },
                                     onDismiss: { dismiss() },
                                     onOpenMap: { mapFocus = MapFocus(coordinate: $0.coordinate) }) {
                            if shot.isVideo {
                                ClipDetail(shot: shot, isCurrent: selection == shot.id)
                            } else {
                                ShotDetail(shot: shot,
                                           pipeline: pipeline,
                                           looks: looks,
                                           lookName: lookName,
                                           isCurrent: selection == shot.id,
                                           zoomed: $zoomed)
                            }
                        }
                        .tag(shot.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                // Also reaches each page's vertical scroll (information, pull
                // down to close), which is inside it.
                .scrollDisabled(zoomed)
            }
        }
        .statusBarHidden()
        // Read from the library for the photograph on screen only.
        .onChange(of: selection) { _, _ in
            favorite = currentShot.flatMap { PhotoLibrary.isFavorite($0.assetID) }
            starred = currentShot.map { Starred.contains($0.id) } ?? false
            zoomed = false
        }
        .onAppear {
            selection = startID
            #if DEBUG
            // The App Store screenshots of the editor. See `Demo`.
            if Demo.isOn, Demo.opensEditor {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { editing = currentShot }
            }
            #endif
        }
        .alert("Save as recipe", isPresented: $namingRecipe) {
            TextField("Name", text: $newRecipeName)
            Button("Save") {
                if let settings = currentShot?.settings {
                    onAdopt(settings, newRecipeName)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Adds this frame's settings to your recipes and applies them.")
        }
        .fullScreenCover(item: $mapFocus) { focus in
            PhotoMapView(shots: shots, focus: focus.coordinate) { shot in
                selection = shot.id
                mapFocus = nil
            }
        }
        .fullScreenCover(item: $editingClip) { shot in
            ClipEditor(shot: shot) { note in onClipEdited(shot, note) }
        }
        .sheet(item: $sharingPhoto) { shot in
            ShareOptionsSheet(assetID: shot.assetID)
        }
        .sheet(item: $sharing) { file in
            ActivitySheet(items: [file.url])
                .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $editing) { shot in
            // From the original in the library when one was kept, at full size;
            // from the grid's small copy otherwise, and saying so.
            ShotEditorLoader(shot: shot, pipeline: pipeline, looks: looks,
                             onSaved: onEdited)
        }
    }

    private var currentShot: CameraViewModel.Shot? {
        shots.first { $0.id == selection }
    }

    /// Set at once, given back if the library refuses.
    private func setHeart(_ shot: CameraViewModel.Shot, _ wanted: Bool) {
        favorite = wanted
        Task {
            let done = await PhotoLibrary.setFavorite(shot.assetID, wanted)
            if !done, selection == shot.id { favorite = !wanted }
        }
    }

    /// With the star and the heart, the row no longer fits a 6.1-inch iPhone in
    /// every language: there, Edit loses its word and the gaps narrow.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            headerRow(roomy: true)
            headerRow(roomy: false)
        }
    }

    private func headerRow(roomy: Bool) -> some View {
        HStack(spacing: roomy ? 18 : 12) {
            Button("Done") { dismiss() }
            Spacer()
            HStack(spacing: 2) {
                // Lens's own favourite, kept in the app: no library, no permission.
                if let shot = currentShot {
                    KaonaStarButton(isOn: starred, onResetHeart: {
                        LibraryHeart.consent = .unasked
                        heartConsent = .unasked
                    }) {
                        starred.toggle()
                        Starred.set(shot.id, starred)
                    }
                }
                // The library's own favourite (the kit's like, with `drop`), which
                // Photos shows too: asked once in a sentence, gone if refused.
                if heartConsent != .refused, let favorite, let shot = currentShot {
                    KaonaLikeButton(isOn: favorite, plays: heartConsent == .allowed,
                                    label: "Photo library favorite") {
                        if heartConsent == .allowed {
                            setHeart(shot, !favorite)
                        } else {
                            askingHeart = true
                        }
                    }
                    .alert("Like it in your photo library too?", isPresented: $askingHeart) {
                        Button("Allow") {
                            heartConsent = .allowed
                            LibraryHeart.consent = .allowed
                            if !favorite { KaonaSounds.play(.drop) }
                            setHeart(shot, !favorite)
                        }
                        Button("Don't allow", role: .cancel) {
                            heartConsent = .refused
                            LibraryHeart.consent = .refused
                        }
                    } message: {
                        Text("The heart also marks this photo as a favorite in your phone's photo library, where your other apps see it. The star keeps it among your favorites in this app only.")
                    }
                }
            }
            Button {
                // Scrolls this page down to its information, as swiping up does.
                infoRequest = .init(shotID: selection, count: (infoRequest?.count ?? 0) + 1)
            } label: {
                Image(systemName: "info.circle")
            }
            // Turns a photograph you like back into a treatment you can reuse.
            if currentShot?.settings != nil {
                Button {
                    newRecipeName = currentShot?.settings?.name ?? ""
                    namingRecipe = true
                } label: {
                    Image(systemName: "bookmark")
                }
            }

            if currentShot?.isVideo == true {
                // Clips: cut, and for slow motion, re-time - then share.
                Button {
                    if let shot = currentShot { editingClip = shot }
                } label: {
                    if roomy {
                        Label("Edit", systemImage: "scissors")
                            .labelStyle(.titleAndIcon)
                    } else {
                        Label("Edit", systemImage: "scissors")
                            .labelStyle(.iconOnly)
                    }
                }
                Button {
                    guard let shot = currentShot else { return }
                    preparingShare = true
                    Task {
                        let url = await PhotoLibrary.shareableClip(for: shot.assetID)
                        await MainActor.run {
                            preparingShare = false
                            sharing = url.map(SharedFile.init(url:))
                        }
                    }
                } label: {
                    if preparingShare {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .disabled(preparingShare)
            } else {
                Button {
                    if let shot = currentShot { editing = shot }
                } label: {
                    if roomy {
                        Label("Edit", systemImage: "slider.horizontal.3")
                            .labelStyle(.titleAndIcon)
                    } else {
                        Label("Edit", systemImage: "slider.horizontal.3")
                            .labelStyle(.iconOnly)
                    }
                }
            }
            if let shot = currentShot, !shot.isVideo {
                // The photograph from the library at full size, with a choice of
                // size, format and what metadata goes with it - not the grid's
                // 1600-pixel copy.
                Button {
                    sharingPhoto = shot
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
            }

            Button(role: .destructive) {
                guard let shot = currentShot else { return }
                onDelete(shot)
                dismiss()
            } label: {
                Image(systemName: "trash")
            }
        }
        .font(.callout)
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }
}

/// One frame, large, with the look on or off under your thumb.
///
/// Press-and-hold rather than a toggle: comparing a grade against its neutral is
/// something you do by flicking back and forth, and a button that has to be found
/// and pressed twice breaks that rhythm.
struct ShotDetail: View {
    let shot: CameraViewModel.Shot
    let pipeline: RenderPipeline
    let looks: [Look]
    let lookName: (String?) -> String?
    /// Whether this is the page on screen: one that is not goes back to 1x.
    var isCurrent = true
    @Binding var zoomed: Bool

    @State private var showingNeutral = false
    @State private var neutral: UIImage?
    @State private var graded: UIImage?
    /// The zoom (1x to 6x) and where the photograph has moved from the
    /// centre; and both as they were when the fingers came down.
    @State private var zoom: CGFloat = 1
    @State private var shift: CGSize = .zero
    @State private var zoomAtStart: CGFloat = 1
    @State private var shiftAtStart: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            // Falls back to the neutral while the grade renders, so the frame is on
            // screen immediately rather than after a blank beat.
            if let image = showingNeutral ? neutral : (graded ?? neutral) {
                GeometryReader { geo in
                    zoomable(image, in: geo.size)
                }
                .clipped()
            } else {
                Spacer()
                ProgressView().tint(.white)
                Spacer()
            }

            VStack(spacing: 4) {
                Text(showingNeutral ? String(localized: "NEUTRAL") : String(localized: "HOLD TO COMPARE"))
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(showingNeutral ? .yellow : .white.opacity(0.55))

                if let settings = shot.settings {
                    Text(settings.summary(lookName: lookName(settings.lookID)))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white.opacity(0.4))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
            .padding(.bottom, 30)
        }
        .onChange(of: isCurrent) { _, current in
            if !current { setZoom(1, shift: .zero, fitted: .zero, in: .zero) }
        }
        .task(id: shot.id) { rebuild() }
        // An edit updated in place keeps its id; its new render is shown.
        .onChange(of: shot.edit) { _, _ in rebuild() }
    }

    /// The photograph, to pinch, move about and double-tap, as in Photos.
    private func zoomable(_ image: UIImage, in box: CGSize) -> some View {
        let fitted = fittedSize(image.size, in: box)
        let centre = CGPoint(x: box.width / 2, y: box.height / 2)
        return Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .scaleEffect(zoom)
            .offset(shift)
            .frame(width: box.width, height: box.height)
            .contentShape(Rectangle())
            // A hold that stays put compares; a finger that moves is a
            // swipe to the next photograph. The drag gesture this replaces
            // caught every touch, so swiping showed the neutral instead of
            // turning the page.
            .onLongPressGesture(minimumDuration: 0.18, maximumDistance: 12,
                                perform: { showingNeutral = true },
                                onPressingChanged: { pressing in
                                    if !pressing { showingNeutral = false }
                                })
            // In to 2.5x where tapped, and back to 1x.
            .onTapGesture(count: 2) { location in
                let x = location.x - centre.x
                let y = location.y - centre.y
                withAnimation(.easeOut(duration: 0.25)) {
                    if zoom > 1 {
                        setZoom(1, shift: .zero, fitted: fitted, in: box)
                    } else {
                        setZoom(2.5, shift: CGSize(width: -x * 1.5, height: -y * 1.5),
                                fitted: fitted, in: box)
                    }
                }
                zoomAtStart = zoom
                shiftAtStart = shift
            }
            // Pinched in towards the fingers: the point under them stays put.
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        let x = value.startLocation.x - centre.x
                        let y = value.startLocation.y - centre.y
                        let target = min(max(zoomAtStart * value.magnification, 1), 6)
                        let ratio = target / zoomAtStart
                        setZoom(target,
                                shift: CGSize(width: x - (x - shiftAtStart.width) * ratio,
                                              height: y - (y - shiftAtStart.height) * ratio),
                                fitted: fitted, in: box)
                    }
                    .onEnded { _ in
                        if zoom < 1.05 {
                            withAnimation(.easeOut(duration: 0.2)) {
                                setZoom(1, shift: .zero, fitted: fitted, in: box)
                            }
                        }
                        zoomAtStart = zoom
                        shiftAtStart = shift
                    }
            )
            // One finger moves it about, only once zoomed: at 1x a swipe
            // still turns the page.
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        setZoom(zoom,
                                shift: CGSize(width: shiftAtStart.width + value.translation.width,
                                              height: shiftAtStart.height + value.translation.height),
                                fitted: fitted, in: box)
                    }
                    .onEnded { _ in shiftAtStart = shift },
                including: zoom > 1 ? .all : .subviews
            )
    }

    /// The photograph's size on screen at 1x.
    private func fittedSize(_ image: CGSize, in box: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0 else { return box }
        let scale = min(box.width / image.width, box.height / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    /// Sets the zoom and the shift, held so the photograph never shows black
    /// inside the frame beyond its own edges, and tells the pager whether it
    /// is zoomed.
    private func setZoom(_ value: CGFloat, shift wanted: CGSize, fitted: CGSize, in box: CGSize) {
        zoom = value
        let roomX = max(0, (fitted.width * value - box.width) / 2)
        let roomY = max(0, (fitted.height * value - box.height) / 2)
        shift = CGSize(width: min(max(wanted.width, -roomX), roomX),
                       height: min(max(wanted.height, -roomY), roomY))
        if value <= 1 {
            zoomAtStart = 1
            shiftAtStart = .zero
        }
        if isCurrent, zoomed != (value > 1) { zoomed = value > 1 }
    }

    /// Rebuilds the graded view from the stored neutral and the stored recipe.
    ///
    /// This is the work that used to happen at the shutter for every frame whether
    /// or not it was ever looked at. Doing it here costs one render of a photograph
    /// the user has just chosen to open, which is a moment that can afford it.
    private func rebuild() {
        guard let data = shot.neutralData, let base = UIImage(data: data) else { return }
        neutral = base
        graded = nil

        // An edit is shown as it was rendered: its grade is a cube baked from
        // curves and sliders, which no recipe can reproduce.
        if let data = shot.gradedData, let edited = UIImage(data: data) {
            graded = edited
            return
        }

        guard let recipe = shot.settings, let source = CIImage(image: base) else {
            // No recipe recorded - frames from before the app kept them. The neutral
            // is all there is, and showing it is honest.
            graded = base
            return
        }

        let rendered = pipeline.process(source, source: .cameraPreview,
                                        settings: recipe.settings(resolving: looks))
        graded = pipeline.thumbnail(from: rendered,
                                    maxEdge: max(base.size.width, base.size.height)) ?? base
    }
}
