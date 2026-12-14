import SwiftUI

/// Kaona ID: signing in, what it brings, signing another Kaona app in, and
/// leaving - signing out, or deleting the account altogether.
///
/// Optional from end to end. Nothing in the camera or the editor asks for it,
/// and this screen says so before it asks for an address.
struct AccountView: View {
    @ObservedObject private var account = KaonaAccount.shared
    @ObservedObject private var store = Store.shared

    @State private var email = ""
    @State private var code = ""
    @State private var codeSent = false
    @State private var busy = false
    @State private var problem: String?
    @State private var showsPro = false
    @State private var pairing = ""
    @State private var pairingRequest: PairingRequest?
    @State private var confirmingSignOut = false
    @State private var confirmingDelete = false

    var body: some View {
        Form {
            if account.isSignedIn { signedIn } else { signedOut }
            Section {
                NavigationLink("Privacy policy") { PrivacyPolicyView() }
            }
        }
        .navigationTitle("Kaona ID")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsPro) { ProView() }
        .sheet(item: $pairingRequest) { PairingSheet(request: $0) }
        .alert("Kaona ID", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) { problem = nil }
        } message: {
            Text(problem ?? "")
        }
        .task { await account.refresh() }
    }

    // MARK: - Signed out

    @ViewBuilder
    private var signedOut: some View {
        Section {
            TextField("E-mail address", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(codeSent)
            if codeSent {
                HStack {
                    TextField("Six-digit code", text: $code)
                        .textContentType(.oneTimeCode)
                        .keyboardType(.numberPad)
                    // The code copied from the mail or its notification, in one touch.
                    PasteButton(payloadType: String.self) { strings in
                        code = String((strings.first ?? "").filter(\.isNumber).prefix(6))
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                }
                Button {
                    run { try await account.signIn(email: cleanEmail, code: code.filter(\.isNumber)) }
                } label: {
                    HStack {
                        Text("Sign in").fontWeight(.semibold)
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(busy || code.filter(\.isNumber).count != 6)
                Button("Use another address") {
                    codeSent = false
                    code = ""
                }
                .disabled(busy)
            } else {
                Button {
                    run {
                        try await account.requestCode(email: cleanEmail)
                        codeSent = true
                    }
                } label: {
                    HStack {
                        Text("Send me a code").fontWeight(.semibold)
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(busy || !cleanEmail.contains("@"))
            }
        } header: {
            Text("Sign in")
        } footer: {
            Text(codeSent
                 ? String(localized: "A code was sent to \(cleanEmail). It is good for a few minutes.") + " "
                   + String(localized: "Type it here, or touch the link in the e-mail on this iPhone.")
                 : String(localized: "No password: a code is sent to your address each time you sign in. The same Kaona ID works in every Kaona app."))
        }
        Section {
            Label("Your camera settings and recipes, on every phone you sign in on",
                  systemImage: "slider.horizontal.3")
            Label("With Kaona Pro, the presets and LUTs you imported", systemImage: "camera.filters")
            Label("Your photos are never sent: they stay on your iPhone", systemImage: "lock")
        } header: {
            Text("What an account is for")
        } footer: {
            Text("An account is optional. Kaona Lens works fully without one.")
        }
        .font(.callout)
    }

    private var cleanEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: - Signed in

    @ViewBuilder
    private var signedIn: some View {
        Section {
            HStack {
                Image(systemName: "person.crop.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: account.user?.email ?? account.user?.handle ?? "Kaona ID")
                    Text("Signed in").font(.caption).foregroundStyle(.secondary)
                }
            }
        }

        Section {
            Button {
                account.sync()
            } label: {
                HStack {
                    Label("Synchronise now", systemImage: "arrow.triangle.2.circlepath")
                    if account.isSyncing { Spacer(); ProgressView() }
                }
            }
            .disabled(account.isSyncing)
            if !store.isPro {
                Button { showsPro = true } label: {
                    Label("Your imported presets and LUTs follow you with Kaona Pro", systemImage: "lock.fill")
                        .font(.callout)
                }
            }
        } header: {
            Text("Synchronisation")
        } footer: {
            Text(syncFooter)
        }

        Section {
            TextField("ABCD-EFGH", text: $pairing)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                // No .oneTimeCode: this code is read on another screen, never
                // received - iOS would offer a code from a text message here,
                // the one field that signs a device in to this account.
                .submitLabel(.go)
                .font(.body.monospaced())
                // Only the 8 letters and digits are typed; the hyphen comes by itself.
                .onChange(of: pairing) { old, new in
                    let formatted = PairingCode.reformat(old: old, new: new)
                    if formatted != new { pairing = formatted }
                }
                .onSubmit {
                    if PairingCode.characters(pairing).count == 8 { pairingRequest = PairingRequest(code: pairing) }
                }
            Button("Sign that device in") {
                pairingRequest = PairingRequest(code: pairing)
            }
            .disabled(PairingCode.characters(pairing).count < 8)
        } header: {
            Text("Another Kaona app")
        } footer: {
            Text("To sign another Kaona app in without typing your address there, enter the code it shows - or point this camera at its QR code.")
        }

        Section {
            NavigationLink {
                ConnectedDevicesView()
            } label: {
                Label("Signed-in devices", systemImage: "laptopcomputer.and.iphone")
            }
        } footer: {
            Text("Every device where your Kaona ID is open. Sign out the ones you don't recognise.")
        }

        Section {
            Button("Sign out") { confirmingSignOut = true }
                .confirmationDialog("Sign out of Kaona ID?", isPresented: $confirmingSignOut,
                                    titleVisibility: .visible) {
                    Button("Sign out") { Task { await account.signOut() } }
                    Button("Cancel", role: .cancel) {}
                }
            Button("Delete my Kaona ID…", role: .destructive) { confirmingDelete = true }
                .confirmationDialog("Delete your Kaona ID?", isPresented: $confirmingDelete,
                                    titleVisibility: .visible) {
                    Button("Delete my Kaona ID", role: .destructive) {
                        run { try await account.deleteAccount() }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The account is deleted at once, with everything kept with it for every Kaona app: settings, looks, and what the other apps saved. It cannot be undone. Your photos and what is on this iPhone stay.")
                }
        } footer: {
            Text("Signing out leaves everything on this iPhone as it is. Deleting removes the account and everything kept with it, for every Kaona app.")
        }
    }

    private var syncFooter: String {
        var lines: [String] = []
        if let date = account.lastSync {
            lines.append(String(localized: "Last synchronised \(date.formatted(date: .abbreviated, time: .shortened))."))
        }
        if let note = account.syncNote { lines.append(note) }
        lines.append(String(localized: "Settings, recipes and looks only - never a photo."))
        lines.append(String(localized: "Presets made in Kaona Frame come here as recipes."))
        return lines.joined(separator: " ")
    }

    /// One thing at a time, with what went wrong said in an alert.
    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await work()
            } catch let failure as KaonaAPI.Failure where failure.status == 400 || failure.status == 404 {
                problem = String(localized: "That code is wrong or has expired. Ask for a new one.")
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// The row that opens the account, for the Settings screen.
struct AccountRow: View {
    @ObservedObject private var account = KaonaAccount.shared

    var body: some View {
        NavigationLink {
            AccountView()
        } label: {
            HStack {
                Label("Kaona ID", systemImage: "person.crop.circle")
                Spacer()
                Text(account.user.map { $0.email ?? $0.handle } ?? String(localized: "Not signed in"))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

/// A device code typed by hand: `ABCD-EFGH`, of which only the 8 letters and
/// digits are typed. The alphabet is not checked here - the server answers for
/// a code it does not know.
enum PairingCode {
    /// Upper case, spaces and hyphens dropped, 8 at most.
    static func characters(_ text: String) -> String {
        String(text.uppercased().filter { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }.prefix(8))
    }

    /// The hyphen after the 4th character, as soon as there is one.
    static func format(_ characters: String) -> String {
        characters.count < 4 ? characters : String(characters.prefix(4)) + "-" + String(characters.dropFirst(4))
    }

    /// The field after an edit. Backspace right after the hyphen removes the
    /// 4th character with it, or the hyphen would only come straight back.
    static func reformat(old: String, new: String) -> String {
        var kept = characters(new)
        if old.hasSuffix("-"), new == String(old.dropLast()) { kept = String(kept.dropLast()) }
        return format(kept)
    }
}

/// A pairing code to confirm: typed in the account screen, or read from a QR
/// code in the viewfinder.
struct PairingRequest: Identifiable {
    let id = UUID()
    let code: String
}

/// Signing another Kaona app in to this account, after showing which device
/// asked: a code can come from a screen that is not one's own. Beside the name
/// the other device chose for itself, what the server knows of the code - how
/// long ago it was asked for, and a warning when it was asked from another
/// network than this iPhone's.
struct PairingSheet: View {
    let request: PairingRequest
    @ObservedObject private var account = KaonaAccount.shared
    @Environment(\.dismiss) private var dismiss

    private enum Stage { case looking, found(PairingInfo), failed(String), done }
    @State private var stage: Stage = .looking
    @State private var busy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                        .font(.system(size: 46))
                        .foregroundStyle(.yellow)
                    switch stage {
                    case .looking:
                        ProgressView()
                    case let .found(info):
                        found(info)
                    case let .failed(message):
                        Text(message).multilineTextAlignment(.center)
                    case .done:
                        Text("Done. The other device is signing in.")
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        Text("You can sign it out at any time in Kaona ID › Signed-in devices.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(24)
            }
            .navigationTitle("Kaona ID")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .task {
                guard account.isSignedIn else {
                    stage = .failed(String(localized: "Sign in to your Kaona ID first, in Settings, then show this code again."))
                    return
                }
                do {
                    stage = .found(try await account.lookUp(pairingCode: request.code))
                } catch {
                    stage = .failed(Self.message(for: error))
                }
            }
        }
        // Room for the warning and the button below it: the sheet can open taller.
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func found(_ info: PairingInfo) -> some View {
        if info.otherNetwork {
            VStack(alignment: .leading, spacing: 6) {
                Label("Careful: this code was requested from another network.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.red)
                Text("Only approve it if the device is in front of you, showing this code on its own screen. Otherwise, someone else would be signing their device in to your account.")
                    .font(.callout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
        }
        Text("Sign this device in to your Kaona ID?")
            .font(.headline)
            .multilineTextAlignment(.center)
        VStack(spacing: 4) {
            Text("Presents itself as:")
                .font(.callout)
                .foregroundStyle(.secondary)
            let name = DeviceSession.deviceLabel(info.device)
            if name.isEmpty {
                Text("Unnamed device").font(.title3.weight(.semibold))
            } else {
                Text(verbatim: name).font(.title3.weight(.semibold))
            }
            // The code's age, kept current while the sheet is open.
            TimelineView(.periodic(from: .now, by: 15)) { context in
                if let minutes = info.ageMinutes(now: context.date) {
                    Group {
                        if minutes < 1 {
                            Text("Requested less than a minute ago")
                        } else {
                            Text("Requested \(minutes) min ago")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .multilineTextAlignment(.center)
        Text("It will have your Kaona ID as this iPhone does. Only approve a device that is yours.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        Button {
            busy = true
            Task {
                defer { busy = false }
                do {
                    try await account.approve(pairingCode: request.code)
                    stage = .done
                } catch {
                    stage = .failed(Self.message(for: error))
                }
            }
        } label: {
            Text("Sign it in").fontWeight(.semibold).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.yellow)
        .foregroundStyle(.black)
        .disabled(busy)
    }

    private static func message(for error: Error) -> String {
        if let failure = error as? KaonaAPI.Failure, failure.status == 404 || failure.status == 400 {
            return String(localized: "This code is unknown or has expired. Show a new one on the other device.")
        }
        return error.localizedDescription
    }
}
