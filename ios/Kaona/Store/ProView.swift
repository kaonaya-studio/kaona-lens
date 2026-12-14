import CoreImage
import StoreKit
import SwiftUI

/// Lumière Pro, and the preset packs: what they bring, what they cost, buying
/// and restoring them.
struct ProView: View {
    @ObservedObject private var store = Store.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.purchase) private var purchase

    @State private var buying: String?
    @State private var problem: String?
    @State private var notice: String?
    @State private var previews: [String: [UIImage]] = [:]

    /// The looks Pro adds, by the names on their padlocked cards in the picker.
    private let proLooks = LookCatalog.proNames

    private static let features: [(symbol: String, title: String, detail: String)] = [
        ("square.and.arrow.down.on.square", "Your own presets and LUTs",
         "Import Lightroom presets and LUTs, calibrated to sit right on every photo."),
        ("point.topleft.down.to.point.bottomright.curvepath", "Curves and colour",
         "Point curves, and the hue, saturation and brightness of each colour."),
        ("eraser", "Erase objects",
         "Paint over a cable, a passer-by, a speck of dust - it is filled from around it."),
        ("square.stack.3d.up", "One look, many photos",
         "Apply a look to a whole selection at once."),
        ("camera.filters", "Your edits as presets",
         "Save any edit as a preset of your own, ready for the next photo."),
        ("externaldrive.badge.icloud", "Backups",
         "Your presets, LUTs and recipes in one file, in iCloud Drive or anywhere in Files."),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(.yellow)
                        Text("Kaona Pro")
                            .font(.title2.weight(.bold))
                        Text("Everything the camera and the editor can do.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }

                Section {
                    if !proLooks.isEmpty {
                        featureRow("swatchpalette", Text("\(proLooks.count) more looks"),
                                   Text(verbatim: proLooks.joined(separator: ", ")))
                    }
                    ForEach(Self.features, id: \.title) { feature in
                        featureRow(feature.symbol, Text(LocalizedStringKey(feature.title)),
                                   Text(LocalizedStringKey(feature.detail)))
                    }
                }

                Section {
                    if store.owned.contains(Store.proID) {
                        Label("Unlocked - thank you", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else {
                        buyButton(Store.proID, title: String(localized: "Unlock Kaona Pro"))
                    }
                } footer: {
                    Text("One purchase, no subscription.")
                }

                if !PresetPack.all.isEmpty {
                    Section("Preset packs") {
                        ForEach(PresetPack.all) { pack in packRow(pack) }
                    }
                }

                Section {
                    Button("Restore purchases") {
                        Task {
                            do {
                                try await store.restore()
                                notice = store.owned.isEmpty ? String(localized: "Nothing to restore on this Apple Account.")
                                                             : String(localized: "Purchases restored.")
                            } catch {
                                problem = error.localizedDescription
                            }
                        }
                    }
                    NavigationLink("Privacy policy") { PrivacyPolicyView() }
                }

                #if DEBUG
                Section {
                    Toggle("Simulate the free version", isOn: $store.simulatesFreeVersion)
                } header: {
                    Text("Development build")
                } footer: {
                    Text("This build unlocks everything. Turn this on to see the app as someone who has not bought Pro sees it. Products found: \(store.products.count).")
                }
                #endif
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Purchase", isPresented: Binding(get: { problem != nil },
                                                     set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) { problem = nil }
            } message: {
                Text(problem ?? "")
            }
            .alert(notice ?? "", isPresented: Binding(get: { notice != nil },
                                                      set: { if !$0 { notice = nil } })) {
                Button("OK", role: .cancel) { notice = nil }
            }
            .task {
                if store.products.isEmpty { await store.loadProducts() }
                await loadPreviews()
            }
        }
    }

    private func featureRow(_ symbol: String, _ title: Text, _ detail: Text) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.yellow)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                title.font(.callout.weight(.semibold))
                detail.font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func buyButton(_ id: String, title: String) -> some View {
        Button {
            guard let product = store.products[id] else {
                problem = Store.StoreError.unavailable.localizedDescription
                return
            }
            buying = id
            Task {
                defer { buying = nil }
                do {
                    let outcome = try await store.handle(try await purchase(product))
                    if outcome == .pending { notice = String(localized: "Waiting for approval.") }
                } catch {
                    problem = error.localizedDescription
                }
            }
        } label: {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                if buying == id {
                    ProgressView()
                } else if let product = store.products[id] {
                    Text(product.displayPrice).fontWeight(.semibold)
                } else {
                    Text("Unavailable").foregroundStyle(.secondary)
                }
            }
        }
        .disabled(buying != nil)
    }

    private func packRow(_ pack: PresetPack) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pack.name).font(.callout.weight(.semibold))
                    Text((pack.presets.count == 1 ? String(localized: "\(pack.presets.count) preset")
                                                  : String(localized: "\(pack.presets.count) presets")) + (pack.summary.isEmpty ? "" : " · \(pack.summary)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            if let images = previews[pack.id], !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(images.indices, id: \.self) { index in
                            Image(uiImage: images[index])
                                .resizable()
                                .scaledToFill()
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
            if store.owns(pack) {
                Button(pack.isInstalled ? String(localized: "Install again") : String(localized: "Install")) {
                    DispatchQueue.global(qos: .userInitiated).async {
                        let count = pack.install()
                        DispatchQueue.main.async {
                            NotificationCenter.default.post(name: .kaonaLooksChanged, object: nil)
                            notice = count == 1 ? String(localized: "\(count) preset added to your looks.")
                                                : String(localized: "\(count) presets added to your looks.")
                        }
                    }
                }
                .font(.callout)
            } else {
                buyButton(pack.productID, title: String(localized: "Buy the pack"))
            }
        }
        .padding(.vertical, 4)
    }

    /// Each pack's presets on the sample photograph, as the look cards show them.
    private func loadPreviews() async {
        guard !PresetPack.all.isEmpty,
              let url = Bundle.main.url(forResource: "LookSample", withExtension: "jpg"),
              let sample = CIImage(contentsOf: url) else { return }
        let packs = PresetPack.all
        let rendered: [String: [UIImage]] = await Task.detached(priority: .utility) {
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let context = CIContext(options: [.workingColorSpace: space])
            var result: [String: [UIImage]] = [:]
            for pack in packs {
                result[pack.id] = pack.presets.prefix(8).compactMap { url -> UIImage? in
                    guard let text = try? String(contentsOf: url, encoding: .utf8),
                          let preset = try? LightroomPreset(xmp: text, name: url.lastPathComponent),
                          let filter = preset.lut(dimension: 17).makeFilter(colorSpace: space)
                    else { return nil }
                    filter.setValue(sample, forKey: kCIInputImageKey)
                    guard let output = filter.outputImage,
                          let cg = context.createCGImage(output, from: sample.extent) else { return nil }
                    return UIImage(cgImage: cg)
                }
            }
            return result
        }.value
        previews = rendered
    }
}

/// A lock on a Pro feature: the feature's place in the interface, with a way
/// to unlock it.
struct ProLocked: View {
    let title: String
    let detail: String
    @State private var showsPro = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .font(.title3)
                .foregroundStyle(.yellow)
            Text(title).font(.callout.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
            Button("Unlock Kaona Pro") { showsPro = true }
                .font(.callout.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(.yellow)
                .foregroundStyle(.black)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .sheet(isPresented: $showsPro) { ProView() }
    }
}
