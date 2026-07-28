import Foundation

public enum LineChange: Equatable, Sendable { case added, modified }

/// A run of consecutive changed lines in the NEW document (1-based, inclusive).
public struct ChangedRange: Equatable, Sendable {
    public let startLine: Int
    public let endLine: Int
    public let kind: LineChange
    public init(startLine: Int, endLine: Int, kind: LineChange) {
        self.startLine = startLine; self.endLine = endLine; self.kind = kind
    }
}

public enum LineDiff {
    /// Diff summary of `new` relative to `old`.
    public struct Changes: Equatable, Sendable {
        /// Added/modified runs, in document order — the navigable set.
        public let ranges: [ChangedRange]
        /// NEW-document line numbers after which lines were removed with
        /// nothing added in their place (0 = before the first line). Rendered
        /// as thin "content removed" markers; not navigable.
        public let removedAfter: [Int]
        public init(ranges: [ChangedRange], removedAfter: [Int]) {
            self.ranges = ranges; self.removedAfter = removedAfter
        }
        public static let none = Changes(ranges: [], removedAfter: [])
    }

    public static func changes(old: String, new: String) -> Changes {
        let a = old.isEmpty ? [] : old.components(separatedBy: "\n")
        let b = new.isEmpty ? [] : new.components(separatedBy: "\n")
        let n = a.count, m = b.count
        // Guard against quadratic LCS blowup on huge documents: bail to "no diff"
        // rather than beachball the main thread (the disabled Changes toggle
        // explains itself via its tooltip).
        guard a.count * b.count <= 4_000_000 else { return .none }
        // lcs[i][j] = LCS length of a[i...] vs b[j...].
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lcs[i][j] = a[i] == b[j] ? lcs[i+1][j+1] + 1 : max(lcs[i+1][j], lcs[i][j+1])
                }
            }
        }
        // Walk: classify each new-side line as matched or added; track where
        // old-side lines were deleted relative to the new document.
        var addedB = Array(repeating: false, count: m)
        var deleteBefore = Array(repeating: false, count: m + 1)
        var i = 0, j = 0
        while i < n && j < m {
            if a[i] == b[j] { i += 1; j += 1 }
            else if lcs[i+1][j] >= lcs[i][j+1] { deleteBefore[j] = true; i += 1 }
            else { addedB[j] = true; j += 1 }
        }
        while j < m { addedB[j] = true; j += 1 }
        if i < n { deleteBefore[m] = true }
        // Coalesce added runs; a deletion touching a run makes it "modified".
        var ranges: [ChangedRange] = []
        var k = 0
        while k < m {
            if !addedB[k] { k += 1; continue }
            let start = k
            while k < m && addedB[k] { k += 1 }
            let end = k - 1
            let touchedDelete = deleteBefore[start] || deleteBefore[end + 1]
            ranges.append(ChangedRange(startLine: start + 1, endLine: end + 1,
                                       kind: touchedDelete ? .modified : .added))
        }
        // Pure removals: deletions not adjacent to any added run.
        var removedAfter: [Int] = []
        for j in 0...m where deleteBefore[j] {
            let adjacentAdd = (j > 0 && addedB[j-1]) || (j < m && addedB[j])
            if !adjacentAdd { removedAfter.append(j) }
        }
        return Changes(ranges: ranges, removedAfter: removedAfter)
    }
}
