import CoreImage
import SwiftUI
import UIKit

/// Opens a gallery frame at the best quality the app still has.
///
/// In order: the negative kept in the library (a DNG when the Neutral output
/// was on), the negative kept in the app (the newest thirty), and last the
/// grid's own 1600-pixel neutral. The same choice the editor makes, as a
/// function, so several photographs can be opened one after another.
enum ShotOriginal {
    static func open(_ shot: ShotStore.Stored,
                     pipeline: RenderPipeline) async -> (image: CIImage, kind: RenderPipeline.Source)? {
        if let id = shot.neutralAssetID {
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
        if let url = shot.rawURL, let data = try? Data(contentsOf: url),
           let raw = pipeline.developNeutral(rawData: data) {
            return (raw, .neutralRAW)
        }
        if let data = shot.neutralData, let ui = UIImage(data: data), let image = CIImage(image: ui) {
            return (image, .cameraPreview)
        }
        return nil
    }
}

/// Chooses the look to give a set of photographs, and how strongly.
struct BatchLookSheet: View {
    @ObservedObject var model: CameraViewModel
    let count: Int
    let onApply: (Look?, Float) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var lookID: String?
    @State private var intensity: Float = 1

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Text("Intensity")
                        Slider(value: $intensity, in: 0...1)
                        Text("\(Int(intensity * 100))%")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                } footer: {
                    Text(String(localized: "Each photograph is re-developed from its original - the DNG when one was kept - with its own grain, white balance and the rest, and this look in place of its own. The results are saved as new photographs; the originals are not changed."))
                }

                Section("Look") {
                    row(nil, String(localized: "Neutral"))
                    ForEach(model.looks) { look in row(look.id, look.name) }
                }
            }
            .navigationTitle(count == 1 ? String(localized: "Apply to \(count) photo")
                                        : String(localized: "Apply to \(count) photos"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Apply") {
                        onApply(model.looks.first { $0.id == lookID }, intensity)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func row(_ id: String?, _ name: String) -> some View {
        Button { lookID = id } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5).fill(.gray.opacity(0.2))
                    if let id, let image = model.lookPreviews[id] {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                Text(name).foregroundStyle(.primary)
                Spacer()
                if lookID == id {
                    Image(systemName: "checkmark").foregroundStyle(.yellow)
                }
            }
        }
    }
}
