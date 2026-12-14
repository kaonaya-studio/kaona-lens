import SwiftUI

/// Where imported presets and LUTs are looked after.
///
/// Importing used to be a "+" at the far end of the look strip, and nothing else
/// could be done to what came in: no renaming, no removing, no getting a preset
/// back out. This gathers all of it in one list, reachable from Settings, from the
/// gallery and from the look strip - wherever someone happens to be when they
/// think of it.
///
/// Export hands over the preset's own XMP, so a preset brought in from Lightroom
/// can be sent back to it, or to another phone running this app.
struct PresetManager: View {
    @ObservedObject var model: CameraViewModel

    @State private var importing = false
    @State private var renaming: Look?
    @State private var newName = ""
    @State private var problem: String?
    @State private var exporting = false
    @State private var backup: BackupDocument?
    @State private var restoring = false
    @State private var notice: String?
    @ObservedObject private var store = Store.shared
    @State private var showsPro = false
    /// Choosing several imported looks, to delete them together: with dozens of
    /// presets in, one swipe per row is not a way to tidy up.
    @State private var selecting = false
    @State private var picked: Set<String> = []
    @State private var confirmingDelete = false

    private var imported: [Look] { model.looks.filter { LookCatalog.isImported(id: $0.id) } }
    private var builtIn: [Look] { model.looks.filter { !LookCatalog.isImported(id: $0.id) } }

    var body: some View {
        List {
            Section {
                if imported.isEmpty {
                    Text("Nothing imported yet.")
                        .foregroundStyle(.secondary)
                }
                if selecting {
                    Button("Select all") { picked = Set(imported.map(\.id)) }
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Text("Delete the selection (\(picked.count))")
                    }
                    .disabled(picked.isEmpty)
                }
                ForEach(imported) { look in
                    if selecting { pickRow(look) } else { row(look) }
                }
            } header: {
                HStack {
                    Text("Imported")
                    Spacer()
                    if !imported.isEmpty {
                        Button(selecting ? "Done" : "Select") {
                            selecting.toggle()
                            picked = []
                        }
                        .font(.footnote.weight(.semibold))
                        .textCase(nil)
                    }
                }
            } footer: {
                Text("Swipe a row to rename or delete it; the arrow shares it. Lightroom presets (.xmp) and LUTs (.cube) can both be imported, several at once, from the Files app.")
            }

            Section {
                Button {
                    guard store.isPro else { showsPro = true; return }
                    if let data = model.makeBackup() {
                        backup = BackupDocument(data: data)
                        exporting = true
                    }
                } label: {
                    Label("Back up to Files…", systemImage: "externaldrive.badge.icloud")
                }
                Button {
                    if store.isPro { restoring = true } else { showsPro = true }
                } label: {
                    Label("Restore a backup…", systemImage: "arrow.counterclockwise.icloud")
                }
            } header: {
                Text("Backup")
            } footer: {
                Text("One file with your presets, LUTs and recipes. Keep it in iCloud Drive or anywhere in Files; restoring adds them back, replacing any with the same name.")
            }

            Section("Built in") {
                ForEach(builtIn) { look in
                    HStack(spacing: 12) {
                        thumbnail(look)
                        Text(look.name)
                        if look.isPro && !store.isPro {
                            Spacer()
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(.yellow)
                        }
                    }
                }
            }
        }
        .fileExporter(isPresented: $exporting, document: backup, contentType: .json,
                      defaultFilename: "Kaona backup "
                        + Date().formatted(.iso8601.year().month().day())) { result in
            if case let .failure(error) = result { problem = error.localizedDescription }
            else { notice = String(localized: "Backup saved.") }
        }
        .fileImporter(isPresented: $restoring, allowedContentTypes: [.json],
                      allowsMultipleSelection: false) { result in
            switch result {
            case let .success(urls):
                guard let url = urls.first else { return }
                model.restoreBackup(from: url) { notice = $0 }
            case let .failure(error):
                problem = error.localizedDescription
            }
        }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil },
                                                  set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) { notice = nil }
        }
        .sheet(isPresented: $showsPro) { ProView() }
        .confirmationDialog("Delete \(picked.count) imported looks?", isPresented: $confirmingDelete,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                model.deleteLooks(Array(picked))
                picked = []
                selecting = false
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Their recipes are deleted with them. Photos already taken do not change.")
        }
        .navigationTitle("Presets & LUTs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if store.isPro { importing = true } else { showsPro = true }
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data],
                      allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls):
                model.importLooks(from: urls) { problem = $0 }
            case let .failure(error):
                problem = error.localizedDescription
            }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil },
                                              set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let look = renaming {
                    if let error = model.renameLook(look.id, to: newName) { problem = error }
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Something went wrong", isPresented: Binding(get: { problem != nil },
                                                            set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private func row(_ look: Look) -> some View {
        HStack(spacing: 12) {
            thumbnail(look)
            VStack(alignment: .leading, spacing: 2) {
                Text(look.name)
                Text(look.isPreset ? String(localized: "Lightroom preset") : "LUT")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            ShareLink(item: LookCatalog.exportURL(for: look.id)) {
                Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(.borderless)
        }
        .swipeActions {
            Button(role: .destructive) { model.deleteLook(look.id) } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                newName = look.name
                renaming = look
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .tint(.blue)
        }
        .contextMenu {
            Button { newName = look.name; renaming = look } label: {
                Label("Rename", systemImage: "pencil")
            }
            ShareLink(item: LookCatalog.exportURL(for: look.id)) {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) { model.deleteLook(look.id) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    /// A row while several are being chosen: a tap ticks it, nothing else.
    private func pickRow(_ look: Look) -> some View {
        let on = picked.contains(look.id)
        return Button {
            if on { picked.remove(look.id) } else { picked.insert(look.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(on ? Color.accentColor : .secondary)
                thumbnail(look)
                Text(look.name).foregroundStyle(.primary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func thumbnail(_ look: Look) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(.gray.opacity(0.2))
            if let image = model.lookPreviews[look.id] {
                Image(uiImage: image).resizable().scaledToFill()
            }
        }
        .frame(width: 38, height: 38)
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}
