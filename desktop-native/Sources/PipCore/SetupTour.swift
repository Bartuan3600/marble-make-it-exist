import Foundation

/// The stops of the first-start walk, and what Eti may say at each of them.
///
/// A normal first start only looks up which work apps are installed. It opens and reads none of
/// them, so it never reports a finding. `preview` is the made-up scene for `--demo-setup`.
public struct SetupTour: Equatable, Sendable {
    /// How the little window is drawn.
    public enum Layout: Equatable, Sendable { case sheet, list, chat, form, board }

    public struct Stop: Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var bundleID: String?
        public var layout: Layout
        /// Eti can offer something in this app today.
        public var worksNow: Bool
        /// Preview only: what Eti would be doing here, and which parts light up.
        public var line: String?
        public var hits: [Int] = []

        public init(id: String, name: String, bundleID: String? = nil, layout: Layout, worksNow: Bool,
                    line: String? = nil, hits: [Int] = []) {
            self.id = id
            self.name = name
            self.bundleID = bundleID
            self.layout = layout
            self.worksNow = worksNow
            self.line = line
            self.hits = hits
        }
    }

    /// Preview only: work that belongs together in two apps.
    public struct Link: Equatable, Identifiable, Sendable {
        public var id: String { from + to }
        public var from: String
        public var to: String
        public var title: String
        public var evidence: String
        public var gap: String
    }

    public var stops: [Stop]
    public var links: [Link] = []
    public var isPreview = false

    public static let empty = SetupTour(stops: [])

    public var working: [Stop] { stops.filter(\.worksNow) }
    public var later: [Stop] { stops.filter { !$0.worksNow } }

    /// The sentence under the title while the dog is at a stop.
    public func line(at stop: Stop) -> String {
        if let line = stop.line { return "\(stop.name): \(line)" }
        return stop.worksNow ? "\(stop.name): Eti can help here" : "\(stop.name): not connected yet"
    }

    /// The sentence when the walk is over.
    public var summary: String {
        if isPreview { return "Found \(links.count) routines in \(stops.count) apps" }
        switch working.count {
        case 0: return "None of the apps Eti works with are on this Mac"
        case 1: return "Eti can start in \(working[0].name)"
        default: return "Eti can start in \(working.dropLast().map(\.name).joined(separator: ", ")) and \(working.last!.name)"
        }
    }

    /// Work apps Eti looks for, in the order it visits them.
    static let known: [(name: String, bundleID: String, layout: Layout)] = [
        ("Numbers", NumbersApp.ids[0], .sheet),
        ("Numbers", NumbersApp.ids[1], .sheet),
        ("Mail", "com.apple.mail", .list),
        ("Outlook", "com.microsoft.Outlook", .list),
        ("Excel", "com.microsoft.Excel", .sheet),
        ("Teams", "com.microsoft.teams2", .chat),
        ("Slack", "com.tinyspeck.slackmacgap", .chat),
        ("Word", "com.microsoft.Word", .form),
        ("Notion", "notion.id", .board),
    ]

    /// The walk over this Mac's own apps. Eti fills tables in Numbers and reads replies in the
    /// `watched` apps; everything else is shown as not connected yet.
    public static func thisMac(watched: String, limit: Int = 6, installed: (String) -> Bool) -> SetupTour {
        let reads = Set(watched.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        var names = Set<String>()
        let found = known.filter { installed($0.bundleID) && names.insert($0.name).inserted }.map { app in
            Stop(id: app.bundleID, name: app.name, bundleID: app.bundleID, layout: app.layout,
                 worksNow: app.name == "Numbers" || reads.contains(app.name.lowercased()))
        }
        // What works comes first, so the limit never hides it.
        return SetupTour(stops: Array((found.filter(\.worksNow) + found.filter { !$0.worksNow }).prefix(limit)))
    }

    /// `--demo-setup`: where this goes. Made-up data; Eti is not connected to these apps.
    public static let preview = SetupTour(
        stops: [
            Stop(id: "outlook", name: "Outlook", layout: .list, worksNow: false, line: "reading invoices and replies", hits: [0, 2]),
            Stop(id: "sap", name: "SAP", layout: .form, worksNow: false, line: "checking invoice entries", hits: [0, 1, 4]),
            Stop(id: "teams", name: "Teams", layout: .chat, worksNow: false, line: "looking for agreed next steps", hits: [1, 2]),
            Stop(id: "salesforce", name: "Salesforce", layout: .board, worksNow: false, line: "matching them to open deals", hits: [1, 4, 5]),
        ],
        links: [
            Link(from: "outlook", to: "sap", title: "Enter emailed invoices in SAP",
                 evidence: "6 of 8 invoices in Outlook already have an entry. 2 are missing.", gap: "2 missing"),
            Link(from: "teams", to: "salesforce", title: "Add agreed next steps to Salesforce",
                 evidence: "4 of 5 next steps in Teams are on the deal. 1 is missing.", gap: "1 missing"),
        ],
        isPreview: true)
}
