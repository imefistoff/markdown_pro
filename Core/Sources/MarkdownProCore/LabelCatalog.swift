import Foundation

/// The tag vocabulary the app offers while typing. Tags used to be reachable
/// only through the MCP server, so the board grew a vocabulary the UI could not
/// spell; this is that vocabulary, written down, plus type-ahead ranking over
/// whatever the board already uses.
///
/// Not a constraint: any string is still a valid label. These are suggestions
/// and stable colours, nothing more.
public enum LabelCatalog {
    public struct Entry: Sendable, Equatable {
        public let name: String
        public let color: String
    }

    /// Colour for a tag nobody has assigned one to.
    public static let defaultColor = "#8B5CF6"

    public static let builtIn: [Entry] = [
        Entry(name: "bug", color: "#EF4444"),
        Entry(name: "feature", color: "#22C55E"),
        Entry(name: "spec", color: "#3B82F6"),
        Entry(name: "plan", color: "#0EA5E9"),
        Entry(name: "core", color: "#6366F1"),
        Entry(name: "ui", color: "#EC4899"),
        Entry(name: "design", color: "#F472B6"),
        Entry(name: "mcp", color: "#8B5CF6"),
        Entry(name: "sync", color: "#14B8A6"),
        Entry(name: "launch", color: "#F59E0B"),
        Entry(name: "review-center", color: "#A855F7"),
        Entry(name: "tests", color: "#64748B"),
        Entry(name: "qa", color: "#84CC16"),
        Entry(name: "docs", color: "#94A3B8"),
        Entry(name: "security", color: "#DC2626"),
        Entry(name: "workflow", color: "#06B6D4"),
        Entry(name: "chore", color: "#78716C"),
    ]

    /// The built-in colour for a tag, or `defaultColor` for anything else.
    public static func color(for name: String) -> String {
        builtIn.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.color ?? defaultColor
    }

    /// Type-ahead over the built-ins plus the board's existing tags.
    ///
    /// Prefix matches rank above substring matches so typing "spec" offers
    /// `spec` before `needs-spec`; within a rank, the board's own tags come
    /// first because they are the ones actually in use. Matching, de-duplication
    /// and the `applied` exclusion are all case-insensitive.
    public static func suggestions(query: String,
                                   known: [String],
                                   applied: [String],
                                   limit: Int = 8) -> [String] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let appliedSet = Set(applied.map { $0.lowercased() })

        var seen = Set<String>()
        var prefix: [String] = []
        var contains: [String] = []
        for name in known + builtIn.map(\.name) {
            let lower = name.lowercased()
            guard !appliedSet.contains(lower), seen.insert(lower).inserted else { continue }
            if q.isEmpty || lower.hasPrefix(q) { prefix.append(name) }
            else if lower.contains(q) { contains.append(name) }
        }
        return Array((prefix + contains).prefix(limit))
    }
}
