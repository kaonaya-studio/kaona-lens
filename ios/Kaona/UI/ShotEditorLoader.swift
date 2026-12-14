import CoreImage
import SwiftUI

/// Opens a gallery frame in the editor from its original, not from its thumbnail.
///
/// The editor used to be handed the neutral copy this app keeps for its grid,
/// which is 1600 pixels on its long edge. Re-grading a photograph after the fact -
/// applying a preset to yesterday's shot, say - therefore produced a 1.9-megapixel
/// file from a 12- or 48-megapixel capture, and the only warning was a note in the
/// corner.
///
/// The original is the DNG or full-size neutral in the library when the Neutral
/// output was kept, or the negative the app kept itself. An edit records which,
/// with all its settings, so reopening it starts from that same original with
/// every slider, curve and crop where it was left - and saving updates it.
struct ShotEditorLoader: View {
    let shot: ShotStore.Stored
    let pipeline: RenderPipeline
    let looks: [Look]
    var onSaved: ((PhotoEditor.Result) -> Void)?

    private struct Opened {
        let source: CIImage
        let kind: RenderPipeline.Source
        let note: String?
    }

    @State private var opened: Opened?

    /// The original this frame's edit is made from: an edit's own record, or
    /// for a photograph not yet edited, its own kept originals.
    private var editSource: ShotStore.EditSource {
        shot.edit?.source ?? ShotStore.EditSource(assetID: shot.neutralAssetID,
                                                  rawFile: shot.rawURL?.lastPathComponent)
    }

    var body: some View {
        Group {
            if let opened {
                PhotoEditor(source: opened.source,
                            sourceKind: opened.kind,
                            pipeline: pipeline,
                            looks: looks,
                            originNote: opened.note,
                            onSaved: onSaved,
                            editSource: editSource,
                            initialState: shot.edit?.state,
                            replacing: shot.edit == nil ? nil : shot)
            } else {
                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text(shot.edit == nil ? String(localized: "Opening the original…")
                                              : String(localized: "Reopening your edit…"))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
        }
        .onAppear(perform: open)
    }

    private func open() {
        guard opened == nil else { return }
        let source = editSource
        let isEdit = shot.edit != nil
        Task {
            let original = await Self.load(source, pipeline: pipeline)
            Diagnostics.log("editor: original opened at "
                            + (original.map { "\($0.image.extent.size)" } ?? "nothing")
                            + (isEdit ? ", reopening an edit" : ""))
            await MainActor.run {
                if let original {
                    opened = Opened(source: original.image, kind: original.kind,
                                    note: isEdit ? String(localized: "Your earlier edit, as you left it. Saving updates this photo.")
                                                 : nil)
                } else {
                    opened = fromThumbnail(isEdit: isEdit)
                }
            }
        }
    }

    /// The library's original, then the kept negative.
    static func load(_ source: ShotStore.EditSource,
                     pipeline: RenderPipeline) async -> (image: CIImage, kind: RenderPipeline.Source)? {
        if let id = source.assetID {
            let (data, type): (Data?, String?) = await withCheckedContinuation { continuation in
                PhotoLibrary.originalData(for: id) { continuation.resume(returning: ($0, $1)) }
            }
            if let data {
                let kind = (type ?? "").lowercased()
                if kind.contains("raw") || kind.contains("dng"),
                   let raw = pipeline.developNeutral(rawData: data) {
                    return (raw, .neutralRAW)
                }
                if let image = CIImage(data: data, options: [.applyOrientationProperty: true]) {
                    return (image, .cameraPreview)
                }
            }
        }
        if let file = source.rawFile {
            let url = ShotStore.directory.appendingPathComponent(file)
            if let data = try? Data(contentsOf: url), let raw = pipeline.developNeutral(rawData: data) {
                return (raw, .neutralRAW)
            }
        }
        return nil
    }

    /// The retained 1600-pixel neutral, and a plain statement that it is that.
    private func fromThumbnail(isEdit: Bool) -> Opened? {
        guard let data = shot.neutralData,
              let ui = UIImage(data: data),
              let ci = CIImage(image: ui)
        else { return nil }
        return Opened(source: ci, kind: .cameraPreview,
                      note: isEdit
                        ? String(localized: "The original is no longer kept - editing the \(Int(ui.size.width))x\(Int(ui.size.height)) copy of this edit.")
                        : String(localized: "No original kept for this frame - editing the \(Int(ui.size.width))x\(Int(ui.size.height)) preview. Keep Neutral on when shooting to edit at full size."))
    }
}
