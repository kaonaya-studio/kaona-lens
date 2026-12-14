import StoreKit
import SwiftUI

/// Whether Pro is unlocked, for code that is not on the main actor - the look
/// catalogue and the camera's model, which decide what a look may be used for.
///
/// Read from the copy `Store` keeps in UserDefaults: what the app opens with
/// before StoreKit has answered, rewritten whenever StoreKit's answer changes.
enum ProAccess {
    static let proID = "com.lucasmoreau.kaona.pro"
    static let ownedKey = "kaona.store.owned"
    static let simulateFreeKey = "kaona.store.simulateFree"

    static var isUnlocked: Bool {
        let defaults = UserDefaults.standard
        #if DEBUG
        // Debug builds have everything, unless they are showing the free version.
        if !defaults.bool(forKey: simulateFreeKey) { return true }
        #endif
        return (defaults.stringArray(forKey: ownedKey) ?? []).contains(proID)
    }
}

/// What has been bought, and buying it.
///
/// One purchase unlocks Pro for good - no subscription - and Pro is everything:
/// the tools, the Pro looks that ship with the app (`LookCatalog.proIDs`), and
/// any preset pack. A pack can still be sold on its own, for someone who wants
/// its looks and not the tools, but nobody who has Pro is asked to pay again.
///
/// What is owned comes from StoreKit's own record of transactions, which is on
/// the phone and works offline. A copy is kept here only so the app opens
/// already unlocked, instead of locked for the moment StoreKit takes to answer.
@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    static let proID = ProAccess.proID

    @Published private(set) var products: [String: Product] = [:]
    @Published private(set) var owned: Set<String>
    /// Debug builds have everything unlocked; this shows them as the free
    /// version is, paywalls and all.
    @Published var simulatesFreeVersion: Bool {
        didSet {
            UserDefaults.standard.set(simulatesFreeVersion, forKey: Key.simulateFree)
            NotificationCenter.default.post(name: .kaonaProChanged, object: nil)
        }
    }

    private enum Key {
        static let owned = ProAccess.ownedKey
        static let simulateFree = ProAccess.simulateFreeKey
    }

    private var updates: Task<Void, Never>?

    private init() {
        owned = Set(UserDefaults.standard.stringArray(forKey: Key.owned) ?? [])
        simulatesFreeVersion = UserDefaults.standard.bool(forKey: Key.simulateFree)
        // Purchases finished elsewhere - approved by a parent, made on another
        // device, refunded - arrive here.
        updates = Task.detached { [weak self] in
            for await result in Transaction.updates {
                if case let .verified(transaction) = result {
                    await transaction.finish()
                    await self?.refreshOwned()
                }
            }
        }
        Task {
            await refreshOwned()
            await loadProducts()
        }
    }

    /// Everything Pro unlocks: the Pro looks, importing presets and LUTs, curves
    /// and colour, the eraser, batch looks, saving presets, backups.
    var isPro: Bool { unlockedForDevelopment || owned.contains(Self.proID) }

    /// Pro includes every pack; a pack bought on its own is owned too.
    func owns(_ pack: PresetPack) -> Bool { isPro || owned.contains(pack.productID) }

    var unlockedForDevelopment: Bool {
        #if DEBUG
        return !simulatesFreeVersion
        #else
        return false
        #endif
    }

    func loadProducts() async {
        let ids = [Self.proID] + PresetPack.all.map(\.productID)
        do {
            let found = try await Product.products(for: ids)
            products = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
            Diagnostics.log("store: \(found.count) of \(ids.count) products available")
        } catch {
            Diagnostics.log("store: products unavailable - \(error.localizedDescription)")
        }
    }

    /// What StoreKit says is owned now, refunds and revocations included.
    func refreshOwned() async {
        var found: Set<String> = []
        for await result in Transaction.currentEntitlements {
            if case let .verified(transaction) = result, transaction.revocationDate == nil {
                found.insert(transaction.productID)
            }
        }
        let changed = found != owned
        if changed { Diagnostics.log("store: owned \(found.sorted())") }
        owned = found
        UserDefaults.standard.set(Array(found), forKey: Key.owned)
        // After the copy is written: that copy is what `ProAccess` reads.
        if changed { NotificationCenter.default.post(name: .kaonaProChanged, object: nil) }
        installOwnedPacks()
    }

    enum Outcome { case purchased, pending, cancelled }

    /// What a purchase came back with, from SwiftUI's purchase action.
    func handle(_ result: Product.PurchaseResult) async throws -> Outcome {
        switch result {
        case let .success(verification):
            guard case let .verified(transaction) = verification else { throw StoreError.unverified }
            await transaction.finish()
            await refreshOwned()
            return .purchased
        case .pending:
            return .pending
        case .userCancelled:
            return .cancelled
        @unknown default:
            return .cancelled
        }
    }

    func restore() async throws {
        try await AppStore.sync()
        await refreshOwned()
    }

    /// Packs owned but not yet among the looks: put there once, in the
    /// background. Removing one of their looks afterwards is respected - the pack
    /// is not forced back; its row in the Pro screen can install it again.
    func installOwnedPacks() {
        let wanted = PresetPack.all.filter { owns($0) && !$0.isInstalled }
        guard !wanted.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            for pack in wanted { pack.install() }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .kaonaLooksChanged, object: nil)
            }
        }
    }

    enum StoreError: LocalizedError {
        case unverified, unavailable
        var errorDescription: String? {
            switch self {
            case .unverified: return String(localized: "The App Store could not confirm this purchase.")
            case .unavailable: return String(localized: "This purchase is not available right now.")
            }
        }
    }
}

/// A set of presets shipped inside the app, unlocked by Pro or by its own
/// purchase.
///
/// To add one: a folder in `Resources/Packs` named after the pack, holding a
/// `pack.json` - `{"name": …, "summary": …, "productID": …}` - and the presets as
/// Lightroom `.xmp` files; then a non-consumable in App Store Connect with that
/// product ID. Nothing else changes: the pack appears in the Pro screen, and
/// once Pro or the pack is bought its presets are imported, calibrated, like any
/// other.
///
/// The looks that come with Pro itself are not packs: they ship in
/// `Resources/Looks`, among the built-in ones - see `LookCatalog.proIDs`.
struct PresetPack: Identifiable, Decodable {
    var id: String { folder.lastPathComponent }
    let name: String
    let summary: String
    let productID: String
    /// Raised when a pack's presets change, so an update reaches those who own it.
    var version: Int = 1
    private(set) var folder = URL(fileURLWithPath: "/")

    private enum CodingKeys: String, CodingKey { case name, summary, productID, version }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        summary = try values.decodeIfPresent(String.self, forKey: .summary) ?? ""
        productID = try values.decode(String.self, forKey: .productID)
        version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
    }

    /// Every pack in the app, by name.
    static let all: [PresetPack] = {
        guard let root = Bundle.main.url(forResource: "Packs", withExtension: nil),
              let folders = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey])
        else { return [] }
        return folders.compactMap { folder -> PresetPack? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("pack.json")),
                  var pack = try? JSONDecoder().decode(PresetPack.self, from: data) else { return nil }
            pack.folder = folder
            return pack
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }()

    /// The presets, in the order a person reads their names.
    var presets: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "xmp" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private static let installedKey = "kaona.packs.installed"

    var isInstalled: Bool {
        let installed = UserDefaults.standard.dictionary(forKey: Self.installedKey) as? [String: Int] ?? [:]
        return (installed[id] ?? 0) >= version
    }

    /// Imports the presets among the person's own looks. Returns how many came in.
    @discardableResult
    func install() -> Int {
        var count = 0
        for url in presets {
            do {
                _ = try LookCatalog.importPreset(from: url)
                count += 1
            } catch {
                Diagnostics.log("pack \(id): \(url.lastPathComponent) failed - \(error.localizedDescription)")
            }
        }
        var installed = UserDefaults.standard.dictionary(forKey: Self.installedKey) as? [String: Int] ?? [:]
        installed[id] = version
        UserDefaults.standard.set(installed, forKey: Self.installedKey)
        Diagnostics.log("pack \(id): installed \(count) presets")
        return count
    }
}
