import SwiftUI

/// Kaona ID › Signed-in devices: every device the account is open on, and a
/// way to sign one out - above all one approved here by mistake with a pairing
/// code. This iPhone's own session is shown first and is never signed out from
/// here: "Sign out" on the account screen does that.
struct ConnectedDevicesView: View {
    @ObservedObject private var account = KaonaAccount.shared
    @Environment(\.dismiss) private var dismiss

    @State private var sessions: [DeviceSession]?
    @State private var loadProblem: String?
    @State private var problem: String?
    @State private var note: String?
    @State private var busy = false
    @State private var closing: DeviceGroup?
    @State private var confirmingOthers = false

    var body: some View {
        Form {
            Section {
                if let sessions {
                    ForEach(DeviceGroup.groups(sessions)) { group in
                        row(group)
                    }
                } else if let loadProblem {
                    Text(loadProblem)
                } else {
                    ProgressView()
                }
            } footer: {
                Text("Every device where your Kaona ID is open. Sign out the ones you don't recognise.")
            }
            if othersCount > 0 {
                Section {
                    Button(role: .destructive) {
                        confirmingOthers = true
                    } label: {
                        HStack {
                            Text("Sign out everywhere else")
                            if busy { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(busy)
                } footer: {
                    if let note { Text(note) }
                }
            } else if sessions != nil {
                Section {
                    EmptyView()
                } footer: {
                    Text([note, String(localized: "No other device is signed in.")].compactMap { $0 }.joined(separator: " "))
                }
            }
        }
        .navigationTitle("Signed-in devices")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        // Signed out meanwhile - here, or the session found ended: nothing left to show.
        .onChange(of: account.isSignedIn) { _, signedIn in
            if !signedIn { dismiss() }
        }
        .confirmationDialog(Text("Sign out “\(closingName)”? It will have to sign in again."),
                            isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }),
                            titleVisibility: .visible, presenting: closing) { group in
            Button("Sign it out", role: .destructive) {
                act { for session in group.sessions { try await account.signOut(session: session.id) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(Text("Sign out all other devices (\(othersCount))? They will have to sign in again."),
                            isPresented: $confirmingOthers, titleVisibility: .visible) {
            Button("Sign out everywhere else", role: .destructive) {
                act {
                    let revoked = try await account.signOutOtherSessions()
                    note = String(localized: "Devices signed out: \(revoked)")
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Kaona ID", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private var othersCount: Int { sessions?.filter { !$0.current }.count ?? 0 }

    /// The device about to be signed out, as the dialog names it.
    private var closingName: String {
        guard let label = closing?.label, !label.isEmpty else { return String(localized: "Unnamed device") }
        return label
    }

    @ViewBuilder
    private func row(_ group: DeviceGroup) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if group.label.isEmpty {
                    Text("Unnamed device")
                } else {
                    Text(verbatim: group.label)
                }
                details(group)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !group.current {
                Button("Sign it out", role: .destructive) { closing = group }
                    .buttonStyle(.borderless)
                    .disabled(busy)
            }
        }
    }

    private func details(_ group: DeviceGroup) -> Text {
        var parts: [Text] = []
        if group.current {
            parts.append(Text("This device"))
        } else if let seen = group.lastSeen {
            parts.append(Text("Last seen \(seen.formatted(date: .abbreviated, time: .shortened))"))
        }
        if group.sessions.count > 1 {
            parts.append(Text("\(group.sessions.count) sign-ins"))
        }
        guard var text = parts.first else { return Text(verbatim: "") }
        for part in parts.dropFirst() { text = text + Text(verbatim: " · ") + part }
        return text
    }

    private func load() async {
        do {
            sessions = try await account.sessions()
            loadProblem = nil
        } catch {
            loadProblem = error.localizedDescription
        }
    }

    /// One sign-out at a time; the list is read again after it, whatever happened.
    private func act(_ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            do {
                try await work()
            } catch let failure as KaonaAPI.Failure where failure.status == 404 {
                // Already signed out elsewhere: the list read again shows it.
            } catch {
                problem = error.localizedDescription
            }
            await load()
            busy = false
        }
    }
}

/// The sessions of one device, as the list shows them: one row each.
struct DeviceGroup: Identifiable {
    let id: String
    let label: String
    let current: Bool
    let sessions: [DeviceSession]
    let lastSeen: Date?

    /// This iPhone first, alone; then the other sessions grouped by their
    /// device's name - every sign-in is a session, so one phone could otherwise
    /// show up a dozen times - the most recently seen first.
    static func groups(_ sessions: [DeviceSession]) -> [DeviceGroup] {
        let current = sessions.filter(\.current).map {
            DeviceGroup(id: $0.id, label: $0.device, current: true, sessions: [$0], lastSeen: $0.lastSeen)
        }
        var order: [String] = []
        var byName: [String: [DeviceSession]] = [:]
        for session in sessions where !session.current {
            if byName[session.device] == nil { order.append(session.device) }
            byName[session.device, default: []].append(session)
        }
        let others = order.map { name -> DeviceGroup in
            let list = byName[name] ?? []
            return DeviceGroup(id: list.first?.id ?? name, label: name, current: false, sessions: list,
                               lastSeen: list.compactMap(\.lastSeen).max())
        }
        .sorted { ($0.lastSeen ?? .distantPast) > ($1.lastSeen ?? .distantPast) }
        return current + others
    }
}
