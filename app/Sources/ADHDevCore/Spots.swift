import Foundation

/// A place worked in: a file, the function around the line, and the (1-based) line last focused there.
public struct Spot: Equatable, Sendable {
    public var file: String
    public var function: String?
    public var line: Int
    public var at: Date

    public init(file: String, function: String? = nil, line: Int, at: Date) {
        self.file = file
        self.function = function
        self.line = line
        self.at = at
    }
}

/// The places worked in on one ticket: recent spots (one per file, newest first) and up to four pinned files in fixed slots.
public struct Spots: Equatable, Sendable {
    /// Newest first; `recent[0]` is where the editor is now. Never two spots in one file.
    public private(set) var recent: [Spot] = []
    /// ⌃1 to ⌃4. A slot holds a file, or nothing after an unpin (the others keep their numbers).
    public private(set) var slots: [String?] = Array(repeating: nil, count: Tuning.Spots.pins)

    public init() {}

    public var current: Spot? { recent.first }

    /// The editor is at `spot` now: it becomes the newest, replacing the file's earlier spot.
    public mutating func visit(_ spot: Spot) {
        recent.removeAll { $0.file == spot.file }
        recent.insert(spot, at: 0)
        if recent.count > Tuning.Spots.recent { recent.removeLast(recent.count - Tuning.Spots.recent) }
    }

    /// What ⌃Tab steps through: the recent spots, the current one first.
    public var cycle: [Spot] { recent }

    /// The index after `index` in the cycle, wrapping. The first press of ⌃Tab starts from 0 (here) and lands on 1.
    public func step(from index: Int, back: Bool = false) -> Int {
        let n = cycle.count
        guard n > 0 else { return 0 }
        return (index + (back ? -1 : 1) + n) % n
    }

    // MARK: Pins

    public func slot(of file: String) -> Int? { slots.firstIndex(of: file) }
    public var pinned: [String] { slots.compactMap { $0 } }

    /// Pins `file` in the first free slot. False when it is pinned already or all slots are taken.
    @discardableResult public mutating func pin(_ file: String) -> Bool {
        guard slot(of: file) == nil, let free = slots.firstIndex(of: nil) else { return false }
        slots[free] = file
        return true
    }

    public mutating func unpin(_ file: String) {
        if let i = slot(of: file) { slots[i] = nil }
    }

    /// Pin or unpin; false only when a pin was wanted and there is no free slot.
    @discardableResult public mutating func togglePin(_ file: String) -> Bool {
        if slot(of: file) != nil { unpin(file); return true }
        return pin(file)
    }

    /// Where ⌃n goes: the pinned file's last spot, or its top when it has none yet. Nil for an empty slot.
    public func target(slot n: Int) -> Spot? {
        guard slots.indices.contains(n), let file = slots[n] else { return nil }
        return recent.first { $0.file == file } ?? Spot(file: file, line: 1, at: .distantPast)
    }

    /// The header's dots: recent spots other than here and other than the pinned files.
    public var dots: [Spot] {
        Array(recent.dropFirst().filter { slot(of: $0.file) == nil }.prefix(Tuning.Spots.dots))
    }

    // MARK: Naming

    /// Two letters for a file's tile: "Tools.swift" → "To", "tools.rs" → "To". A dotfile drops its dot.
    public static func monogram(_ file: String) -> String {
        let name = (file as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension.drop { $0 == "." }
        return stem.prefix(1).uppercased() + stem.dropFirst().prefix(1).lowercased()
    }

    /// The function whose declaration is the nearest at or above `line` (1-based): Rust `fn`, Swift `func`, Python `def`,
    /// and a Java method (a modifier, then `name(`).
    // ponytail: a line scan, so a nested closure or a call after a modifier can fool it; tree-sitter when it matters.
    public static func function(at line: Int, in text: String) -> String? {
        let lines = text.components(separatedBy: "\n")
        guard line >= 1 else { return nil }
        for l in lines[..<min(line, lines.count)].reversed() {
            if let name = declared(l.trimmingCharacters(in: .whitespaces)) { return name }
        }
        return nil
    }

    /// What the panel and the header say after "›": the nearest item at or above `line` (1-based). Rust and Java come
    /// from the syntax outline, so a constant, a struct or an impl counts; other files fall back to `function(at:in:)`.
    public static func symbol(at line: Int, in text: String, path: String) -> String? {
        let outline = Syntax.outline(text, path: path)
        guard !outline.isEmpty else { return function(at: line, in: text) }
        return Syntax.enclosing(line: line - 1, in: outline)?.name
    }

    private static func declared(_ t: String) -> String? {
        for key in ["fn ", "func ", "def "] {
            guard let r = t.range(of: key), t[..<r.lowerBound].split(separator: " ").map(String.init).allSatisfy(Self.modifiers.contains) else { continue }
            let name = t[r.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            if !name.isEmpty { return String(name) }
        }
        let words = t.split(separator: " ")
        guard words.count >= 2, Self.modifiers.contains(String(words[0])), let paren = t.firstIndex(of: "("), !t[..<paren].contains("="), !t[..<paren].contains(":"),
              let name = t[..<paren].split(separator: " ").last, !Self.modifiers.contains(String(name)),
              t[..<paren].last != " ", name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
        return String(name)
    }

    private static let modifiers: Set<String> = [
        "pub", "pub(crate)", "async", "const", "unsafe", "extern", "private", "public", "protected", "static", "final",
        "synchronized", "abstract", "override", "fileprivate", "internal", "open", "mutating", "nonisolated", "@MainActor", "@objc",
    ]
}
