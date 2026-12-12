import Foundation

/// The top of the menu-bar menu: what Eti can see right now, and the one thing that needs the
/// person. It never says "watching" about an app Eti cannot read.
public struct MenuStatus: Equatable, Sendable {
    /// The one button under the status, if something needs the person.
    public enum Fix: Equatable, Sendable { case setUp, numbers, mailAccess, mailSettings }

    public let title: String
    public let detail: String
    public let fix: Fix?

    /// `numbersDenied`: macOS said no to Automation of Numbers. `apps`: the watched list, "Mail, Safari".
    public init(welcomed: Bool, watching: Bool, numbersOn: Bool, numbersDenied: Bool,
                mailOn: Bool, apps: String, backend: BackendStatus) {
        guard welcomed else {
            (title, detail, fix) = ("Eti is not set up yet", "It sees nothing", .setUp)
            return
        }
        guard watching else {
            (title, detail, fix) = ("Eti is paused", "It sees nothing", nil)
            return
        }
        guard numbersOn || mailOn else {
            (title, detail, fix) = ("Eti makes no offers", "Both routines are paused", nil)
            return
        }
        let list = apps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let mail = Self.joined(list.isEmpty ? ["Mail"] : list)
        var seen: [String] = []
        var problems: [(text: String, fix: Fix?)] = []
        if numbersOn {
            if numbersDenied { problems.append(("Numbers needs Automation access", .numbers)) } else { seen.append("Numbers") }
        }
        if mailOn {
            let need = list.count > 1 ? "need" : "needs"
            switch backend {
            case .watching: seen += list.isEmpty ? ["Mail"] : list
            case .needsAccessibility: problems.append(("\(mail) \(need) Accessibility access", .mailAccess))
            case .starting, .off, .paused: problems.append(("\(mail) \(list.count > 1 ? "are" : "is") starting", nil))
            case .noRepo, .serverStopped, .watcherStopped, .failed:
                problems.append(("\(mail) \(list.count > 1 ? "are" : "is") not watched", .mailSettings))
            }
        }
        fix = problems.lazy.compactMap(\.fix).first
        if problems.isEmpty {
            (title, detail) = ("Eti is watching", Self.joined(seen))
        } else {
            title = seen.isEmpty ? "Eti sees nothing yet" : "Eti is watching \(Self.joined(seen))"
            detail = problems.map(\.text).joined(separator: " · ")
        }
    }

    private static func joined(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }
}
