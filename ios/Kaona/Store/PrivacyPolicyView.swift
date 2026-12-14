import SwiftUI

/// The privacy policy, inside the app as the App Store asks, and the same text
/// as `docs/privacy.md` for its web page.
struct PrivacyPolicyView: View {
    static let updated = "3 December 2026"

    private static let sections: [(title: String, body: String)] = [
        ("In short",
         "Kaona collects nothing about you unless you choose to sign in with a Kaona ID, which "
         + "is optional. It has no analytics, no advertising and no tracking. Without an "
         + "account, it sends nothing to its developer or to anyone else - unless you send a "
         + "bug report yourself."),
        ("Photos and videos",
         "The camera and microphone are used only to take the photos and videos you ask for. "
         + "They are saved to the photo library on your iPhone. Kaona reads your library to "
         + "show its gallery and to edit what you choose. Nothing leaves your iPhone unless you "
         + "share it yourself."),
        ("Location",
         "If you allow it, the place where a photo is taken is written into that photo, as the "
         + "Camera app does. It stays in the photo, on your iPhone; you can turn it off in "
         + "Settings. When you share a photo from Kaona, its location is removed unless you "
         + "choose to keep it."),
        ("Presets, LUTs and backups",
         "Presets and LUTs you import, and the recipes you save, stay on your iPhone, unless "
         + "you sign in with a Kaona ID (see Kaona ID). A backup goes only where you put it - "
         + "iCloud Drive or another place in Files."),
        ("Kaona ID",
         "Signing in is optional. If you do, your e-mail address is kept to identify your "
         + "account, with the name of your phone and the dates you signed in. A code is e-mailed "
         + "to you each time, through an e-mail delivery service that sees your address for that "
         + "purpose only. Your camera settings and your recipes - and, with Kaona Pro, the "
         + "presets and LUTs you imported - are kept with the account on the developer's server, "
         + "so that you find them again on another phone or after reinstalling. They are not "
         + "shared with anyone and not used for anything else. Your photos and videos are never "
         + "sent. You can sign out at any time, and delete the account and everything kept with "
         + "it at once, from Settings > Kaona ID."),
        ("Purchases",
         "Purchases are made through the App Store and handled by Apple. Kaona learns only "
         + "which purchases are yours, never your payment details."),
        ("Diagnostics",
         "Kaona keeps a technical log on your phone to help find faults. It is never sent "
         + "anywhere unless you share it yourself or include it in a bug report; it is deleted "
         + "with the app."),
        ("Bug reports",
         "If you report a bug with the button beside Settings, what you write, the type of "
         + "problem you chose, the contact you give if any, your iPhone's model, its iOS version "
         + "and Kaona's version - and the last lines of the technical log, if you leave it on - "
         + "are sent to the Kaona suite's server, only then, and only to fix what went wrong. "
         + "The server passes the report to the developer's Discord channel and keeps the 200 "
         + "most recent reports; older ones are deleted as new ones arrive."),
        ("Children",
         "Kaona collects nothing from anyone who has not signed in, children included. Kaona "
         + "ID is not meant for children."),
        ("Changes",
         "If this policy changes, the new version will be in the app and on its web page, with "
         + "the date it was updated."),
    ]

    var body: some View {
        List {
            ForEach(Self.sections, id: \.title) { section in
                Section(LocalizedStringKey(section.title)) {
                    Text(LocalizedStringKey(section.body))
                        .font(.callout)
                }
            }
            Section {
                Text("Updated \(Text(LocalizedStringKey(Self.updated)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Privacy policy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
