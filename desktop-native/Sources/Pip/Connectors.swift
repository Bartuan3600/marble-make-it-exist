import PipCore
import SwiftUI

/// The apps Eti works with. "Works now" holds only connections that exist, with macOS's real
/// permission state and the button that asks for it. "Coming next" is the plan: it has no button.
struct ConnectorsView: View {
    let model: AppModel

    var body: some View {
        Page(title: "Connectors") {
            VStack(alignment: .leading, spacing: 8) {
                Quiet("Eti works in the apps you already use. It connects through macOS, only where you allow it.")
                    .padding(.bottom, 10)
                PanelTitle("Works now")
                grid(Connector.now, columns: 2) { item in
                    if item.id == "files" {
                        HStack(spacing: 8) {
                            if let files = model.documentFiles {
                                Tag("Connected", on: true)
                                Text(files.name).font(Theme.small(.medium)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                Button("Stop") { model.stopUsingDocumentFiles() }.buttonStyle(EtiButtonStyle())
                                    .accessibilityLabel("Stop using \(files.name)")
                            } else {
                                Button("Choose files…") { model.chooseDocumentFiles() }.buttonStyle(EtiButtonStyle(kind: .honey))
                            }
                        }
                    } else if let kind = item.permission { PermissionControl(model: model, kind: kind, connects: true) }
                }
                PanelTitle("Coming next").padding(.top, 16)
                grid(Connector.next) { _ in Tag("Next") }
            }
        }
        .onAppear { model.refreshAccess() }
    }

    private func grid<Trailing: View>(_ items: [Connector], columns: Int = 3, @ViewBuilder trailing: @escaping (Connector) -> Trailing) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: columns), spacing: 12) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        AppLogo(stop: item.stop, size: 32)
                        Text(item.name).font(Theme.body(.semibold)).lineLimit(1)
                        Spacer(minLength: 4)
                        if !item.worksNow { trailing(item) }
                    }
                    Quiet(item.does).frame(maxHeight: .infinity, alignment: .top)
                    if item.worksNow { trailing(item) }
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: item.worksNow ? 112 : 84, alignment: .topLeading)
                .background(item.worksNow ? .white : Theme.wash.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
                .accessibilityElement(children: .contain)
            }
        }
    }
}

struct Connector: Identifiable {
    var id: String
    var name: String
    var bundleID: String?
    var does: String
    /// What macOS must allow. nil: nothing, or the connection is not built yet.
    var permission: PermissionKind?
    var worksNow = false

    /// `AppLogo` shows the installed app's icon, else a bundled logo, else the first letter.
    var stop: SetupTour.Stop {
        SetupTour.Stop(id: id, name: name, bundleID: bundleID, layout: .list, worksNow: worksNow)
    }

    static var now: [Connector] {
        [Connector(id: "numbers", name: "Numbers", bundleID: NumbersApp.id,
                   does: "You do the first row. Eti finishes the table and checks it.", permission: .numbers, worksNow: true),
         Connector(id: "files", name: "Files", bundleID: "com.apple.finder",
                   does: "The same for saved Excel, Word, CSV and text files. PDFs to copy from.", worksNow: true),
         Connector(id: "mail", name: "Mail", bundleID: "com.apple.mail",
                   does: "Notices a promised payment and offers a follow-up.", permission: .accessibility, worksNow: true),
         Connector(id: "reminders", name: "Reminders", bundleID: "com.apple.reminders",
                   does: "Saves the follow-ups you said yes to.", permission: .reminders, worksNow: true)]
    }

    static let next: [Connector] = [
        Connector(id: "outlook", name: "Outlook", bundleID: "com.microsoft.Outlook", does: "Answer mails the way you do."),
        Connector(id: "excel", name: "Excel", bundleID: "com.microsoft.Excel", does: "Finish the open sheet while you work in it."),
        Connector(id: "word", name: "Word", bundleID: "com.microsoft.Word", does: "Write drafts in the open document."),
        Connector(id: "teams", name: "Teams", bundleID: "com.microsoft.teams2", does: "Turn agreed steps into tasks."),
        Connector(id: "slack", name: "Slack", bundleID: "com.tinyspeck.slackmacgap", does: "Draft the update you post every week."),
        Connector(id: "notion", name: "Notion", bundleID: "notion.id", does: "Keep pages and lists up to date."),
        Connector(id: "salesforce", name: "Salesforce", does: "Add next steps to your deals."),
        Connector(id: "sap", name: "SAP", does: "Enter invoices that came by mail."),
        Connector(id: "browser", name: "Any website", bundleID: "com.apple.Safari", does: "Click and type where there is no other way in."),
    ]
}
