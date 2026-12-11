import Foundation

/// Subsequence matching for the quick picker: every query character must appear in order. Matches at word starts,
/// runs of consecutive characters and a match at the very start rank higher; long gaps rank lower.
public enum Fuzzy {
    /// Score of one query token against `text`; nil when it does not match, or matches only as letters scattered
    /// through the middle of words (below `minPerChar` a character). Case and diacritics are ignored.
    public static func score(_ query: String, _ text: String) -> Int? {
        let q = Array(fold(query)), t = Array(fold(text))
        guard !q.isEmpty else { return 0 }
        guard q.count <= t.count else { return nil }
        // Greedy from each occurrence of the first character; keep the best.
        var best: Int?
        for start in t.indices where t[start] == q[0] {
            if let s = run(q, t, from: start), s > (best ?? .min) { best = s }
        }
        return best.flatMap { $0 >= minPerChar * q.count ? $0 : nil }
    }

    /// A run inside a word scores about 7 a character, a word start 9, a scattered mid-word letter 1 or less.
    static let minPerChar = 3

    /// Score of a whole query against several fields: each whitespace-separated token must match some field, and
    /// counts with its best one. The first field (the title) gets a small bonus.
    public static func score(_ query: String, fields: [String]) -> Int? {
        var total = 0
        for token in query.split(whereSeparator: \.isWhitespace).map(String.init) {
            let scores = fields.enumerated().compactMap { i, f in score(token, f).map { $0 + (i == 0 ? 3 : 0) } }
            guard let top = scores.max() else { return nil }
            total += top
        }
        return total
    }

    /// `items` that match `query`, best first; ties keep their order. An empty query keeps them all as they are.
    public static func rank<T>(_ query: String, _ items: [T], fields: (T) -> [String]) -> [T] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return items }
        return items.enumerated()
            .compactMap { i, it in score(query, fields: fields(it)).map { (i, $0, it) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            .map(\.2)
    }

    private static func run(_ q: [Character], _ t: [Character], from start: Int) -> Int? {
        var s = start == 0 ? 10 : 0, ti = start, last = -1
        for c in q {
            while ti < t.count, t[ti] != c { ti += 1 }
            guard ti < t.count else { return nil }
            s += 1
            if last >= 0, ti == last + 1 { s += 5 } else if last >= 0 { s -= min(3, ti - last - 1) }
            if ti == 0 || !(t[ti - 1].isLetter || t[ti - 1].isNumber) { s += 8 }
            last = ti
            ti += 1
        }
        return s
    }

    private static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
}
