import AVKit
import CoreImage
import PhotosUI
import SwiftUI

extension CameraScreen {
    /// Says which kind of empty this is.
    ///
    /// Without read access the grid can never fill, and silence there reads as "you
    /// have taken no photographs" rather than "this app is not allowed to look" -
    /// a difference the person who made that choice deserves to see.
    @ViewBuilder
    var emptyGalleryNotice: some View {
        VStack(spacing: 10) {
            Image(systemName: model.canReadLibrary ? "photo.on.rectangle" : "lock")
                .font(.largeTitle)
                .foregroundStyle(.white.opacity(0.3))

            Text(model.canReadLibrary
                    ? String(localized: "Nothing yet. Photographs you take appear here.")
                    : String(localized: "Kaona cannot read your library, so it cannot show what it has taken. Grant access in Settings, Privacy, Photos."))
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.6))
                .padding(.horizontal, 40)

            if !model.canReadLibrary,
               let url = URL(string: UIApplication.openSettingsURLString) {
                Link("Open Settings", destination: url)
                    .font(.callout.weight(.semibold))
            }
        }
    }

    var galleryTitle: String {
        let clips = model.shots.filter(\.isVideo).count
        let photos = model.shots.count - clips
        if model.shots.isEmpty { return String(localized: "History") }
        var parts: [String] = []
        if photos > 0 {
            parts.append(photos == 1 ? String(localized: "\(photos) photo")
                                     : String(localized: "\(photos) photos"))
        }
        if clips > 0 {
            parts.append(clips == 1 ? String(localized: "\(clips) video")
                                    : String(localized: "\(clips) videos"))
        }
        return parts.joined(separator: " · ")
    }

    static func clipLength(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// This session's frames only. The app holds add-only permission, so reading
    /// back the whole library is not something it can - or should - do.
    var gallery: some View {
        NavigationStack {
            ScrollView {
                // The count, above the grid: in the title it was cut off between
                // the toolbar's four buttons.
                if !model.shots.isEmpty {
                    Text(galleryTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                        .padding(.top, 2)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 3)], spacing: 3) {
                    ForEach(model.shots) { shot in
                        Button {
                            if selecting {
                                guard !shot.isVideo else { return }
                                if batchSelection.contains(shot.id) {
                                    batchSelection.remove(shot.id)
                                } else {
                                    batchSelection.insert(shot.id)
                                }
                            } else {
                                selectedShot = shot
                            }
                        } label: {
                            ZStack {
                                Rectangle().fill(.white.opacity(0.08))
                                if let image = model.thumbnails[shot.id] {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                }
                            }
                            .frame(height: 120)
                            .clipped()
                            // Chosen, or not choosable: clips take no look here.
                            .overlay(alignment: .topTrailing) {
                                if selecting && !shot.isVideo {
                                    Image(systemName: batchSelection.contains(shot.id)
                                          ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(batchSelection.contains(shot.id)
                                                         ? Color.yellow : .white)
                                        .shadow(radius: 2)
                                        .padding(6)
                                }
                            }
                            .opacity(selecting && shot.isVideo ? 0.35 : 1)
                            // Clips marked as clips, with how long they run.
                            .overlay(alignment: .bottomLeading) {
                                if let video = shot.video {
                                    HStack(spacing: 3) {
                                        Image(systemName: video.kind.hasPrefix("Slow")
                                              ? "slowmo"
                                              : video.kind.hasPrefix("Time") ? "timelapse" : "play.fill")
                                        Text(Self.clipLength(video.duration))
                                    }
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(.black.opacity(0.55), in: Capsule())
                                    .padding(5)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
            }
            .background(Color.black)
            .overlay { if model.shots.isEmpty { emptyGalleryNotice } }
            .safeAreaInset(edge: .bottom) {
                if let progress = model.batchProgress {
                    // The kit's ring of graduations (s4·a5), one more lit per
                    // photograph, then the check drawn in its place (s3·c2).
                    HStack(spacing: 10) {
                        KaonaRing(fraction: Double(progress.done) / Double(max(progress.total, 1)))
                        Text("\(progress.done)/\(progress.total)")
                            .font(.caption.monospacedDigit())
                        Spacer(minLength: 0)
                    }
                    .padding()
                    .background(.ultraThinMaterial)
                } else if let saved = model.batchFinished, saved > 0 {
                    HStack(spacing: 10) {
                        KaonaCheck(size: 22)
                            .foregroundStyle(.yellow)
                        Text(saved == 1 ? String(localized: "\(saved) photo saved")
                                        : String(localized: "\(saved) photos saved"))
                            .font(.callout)
                        Spacer(minLength: 0)
                    }
                    .padding()
                    .background(.ultraThinMaterial)
                } else if selecting {
                    HStack {
                        Text(batchSelection.isEmpty ? String(localized: "Choose photos")
                             : String(localized: "\(batchSelection.count) selected"))
                            .font(.callout)
                        Spacer()
                        Button {
                            if store.isPro { showsBatchSheet = true } else { showsProFromGallery = true }
                        } label: {
                            Label("Apply look", systemImage: "camera.filters")
                                .font(.callout.weight(.semibold))
                        }
                        .disabled(batchSelection.isEmpty)
                    }
                    .padding()
                    .background(.ultraThinMaterial)
                }
            }
            .sheet(isPresented: $showsBatchSheet) {
                BatchLookSheet(model: model, count: batchSelection.count) { look, intensity in
                    let chosen = model.shots.filter { batchSelection.contains($0.id) }
                    model.applyLook(look, intensity: intensity, to: chosen)
                    selecting = false
                    batchSelection = []
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    PhotosPicker(selection: $importItem, matching: .images,
                                 photoLibrary: .shared()) {
                        Image(systemName: "square.and.arrow.down")
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { showsPhotoMap = true } label: {
                        Image(systemName: "map")
                    }
                    .disabled(model.shots.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showsGallery = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selecting ? String(localized: "Cancel") : String(localized: "Select")) {
                        selecting.toggle()
                        batchSelection = []
                    }
                    .disabled(model.batchProgress != nil)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showsPresetManagerFromGallery = true } label: {
                        Image(systemName: "camera.filters")
                    }
                }
            }
            .sheet(isPresented: $showsProFromGallery) { ProView() }
            .sheet(isPresented: $showsPresetManagerFromGallery) {
                NavigationStack {
                    PresetManager(model: model)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Done") { showsPresetManagerFromGallery = false }
                            }
                        }
                }
            }
            .onChange(of: importItem) { _, item in
                guard let item else { return }
                Task {
                    // `.applyOrientationProperty` is the whole fix for imports
                    // coming back rotated: a portrait photograph is stored as
                    // landscape pixels plus an EXIF tag, and re-encoding without
                    // honouring that tag lays the picture on its side.
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = CIImage(data: data,
                                           options: [.applyOrientationProperty: true]) {
                        // Straight into the session, so an import is visible in the
                        // grid the moment it lands rather than only inside an editor
                        // the user has to guess is there.
                        model.addImported(image)
                        importedPhoto = ImportedPhoto(image: image, assetID: item.itemIdentifier)
                    }
                    importItem = nil
                }
            }
            .fullScreenCover(isPresented: $showsPhotoMap, onDismiss: {
                if let pick = mapPick {
                    mapPick = nil
                    selectedShot = pick
                }
            }) {
                PhotoMapView(shots: model.shots) { shot in
                    mapPick = shot
                    showsPhotoMap = false
                }
            }
            .fullScreenCover(item: $importedPhoto) { imported in
                PhotoEditor(source: imported.image,
                            pipeline: model.pipeline,
                            looks: model.looks,
                            originNote: String(localized: "Imported at full resolution."),
                            onSaved: { model.recordEdit($0) },
                            editSource: ShotStore.EditSource(assetID: imported.assetID))
            }
            .fullScreenCover(item: $selectedShot) { shot in
                ShotPager(shots: model.shots,
                          startID: shot.id,
                          pipeline: model.pipeline,
                          looks: model.looks,
                          onDelete: { model.removeShot($0) },
                          onEdited: { model.recordEdit($0) },
                          lookName: { id in model.looks.first { $0.id == id }?.name },
                          onAdopt: { recipe, name in model.adoptRecipe(recipe, named: name) },
                          onClipEdited: { shot, note in model.updateClip(shot, note: note) })
            }
        }
        .preferredColorScheme(.dark)
    }

}
