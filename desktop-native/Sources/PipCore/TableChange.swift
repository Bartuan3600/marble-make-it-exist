import Foundation

/// A change to the rows under review that a model read out of the person's words.
public struct TableChange: Decodable, Equatable, Sendable {
    public let understood: Bool
    /// IDs of the rows that stay.
    public let keep: [String]
    /// The new day for all of them, as yyyy-mm-dd.
    public let date: String?

    public init(understood: Bool, keep: [String], date: String? = nil) {
        self.understood = understood
        self.keep = keep
        self.date = date
    }
}
