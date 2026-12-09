import Foundation

/// A ladder unit as `unit.list` returns it (decode with `Board.decoder`, snake_case).
public struct LadderUnit: Decodable, Identifiable, Equatable, Sendable {
    public enum Status: String, Decodable, Sendable { case todo, stopped, failing = "red", passing = "green" }
    public struct Step: Decodable, Equatable, Sendable {
        public let kind: String
        public let what: String
        public let why: String
    }

    public let id: Int
    public let idx: Int
    public let title: String
    public let testName: String
    public let testCode: String
    /// A filed unit keeps its red description here until its test is written.
    public let checkCmd: String
    public let card: String
    public let files: [String]
    public let status: Status
    public let tries: Int
    public let helpLevel: Int
    public let redMsg: String?
    public let greenMsg: String?
    public let secs: Double?
    public let diff: String?
    public let change: String?
    public let steps: [Step]
    public let started: String?
    public let greened: String?

    /// A unit with a test name can be run and made green; a filed one waits for its red test.
    public var runnable: Bool { !testName.isEmpty }
    /// Where its test lives: the first file it names, else the crate's lib.
    public var testFile: String { files.first ?? "src/lib.rs" }
}

public struct LadderList: Decodable, Sendable { public let units: [LadderUnit] }

/// `auto.status`.
public struct AutoStatus: Decodable, Equatable, Sendable {
    public let ticket: String
    public let session: String
    public let running: Bool
    public let autoplay: Bool?
    public let unit: Int?
    public let idx: Int?
    public let attempt: Int
    public let phase: String

    private enum CodingKeys: String, CodingKey { case ticket, session, running, autoplay, unit, idx, attempt = "try", phase }

    /// The right column's status line; empty before any run.
    public var line: String {
        if phase == "idle" { return "" }
        return running ? "⟳ \(phase)" : phase
    }
}

/// `shape.file`.
public struct ShapeFiled: Decodable, Sendable {
    public let ticket: String
    public let title: String
    public let body: String
    public let units: [LadderUnit]
}

public enum Ladder {
    /// The unit the workbench works on: the running one, else the picked one, else the first that is not green yet.
    public static func current(_ units: [LadderUnit], picked: Int?, running: Int?) -> LadderUnit? {
        if let running, let u = units.first(where: { $0.id == running }) { return u }
        if let picked, let u = units.first(where: { $0.id == picked }) { return u }
        return units.first { $0.status != .passing && $0.runnable } ?? units.first { $0.status != .passing } ?? units.last
    }

    /// "red → green in 2 tries · 41s", the stop reason, or "try 2 running…".
    public static func summary(_ u: LadderUnit, runningTry: Int?) -> String {
        switch u.status {
        case .passing:
            let t = max(u.tries, 1)
            return "red → green in \(t) \(t == 1 ? "try" : "tries")" + (u.secs.map { " · \(Int($0.rounded()))s" } ?? "")
        case .stopped: return "stopped: still red after \(u.tries) tries"
        case .failing: return runningTry.map { "try \($0) running…" } ?? "red, not green yet"
        case .todo: return "not started"
        }
    }

    /// The fixed prompts of the four help buttons, in order.
    public static let helpLevels: [(label: String, ask: String)] = [
        ("Nudge", "Give me a nudge: one hint about what to look at, without naming the fix."),
        ("Point to line", "Point to the line (or lines) where my problem is, without writing the fix."),
        ("Similar code", "Show similar code from a different example, not this task's solution, so I can adapt it."),
        ("Pair", "Pair with me: walk through the next small step with me and ask what I would do."),
    ]

    public static let tutor = """
        You are the tutor for this unit. Never write the solution and never edit files. Explain the pieces in Java terms. \
        Keep it short and ask what I would try next.
        """

    /// What every Ask question carries: the tutor brief, the unit, the open file with its diagnostics and the run tail.
    public static func tutorPrompt(question: String, unit: LadderUnit?, file: String, diagnostics: [String], runTail: String?) -> String {
        var s = tutor + "\n\n"
        if let unit { s += "Unit \(unit.idx): \(unit.title)\nTest: \(unit.testName)\nCard: \(unit.card)\n" }
        s += "Open file: \(file)\n"
        if !diagnostics.isEmpty { s += "Diagnostics:\n" + diagnostics.prefix(8).map { "- \($0)" }.joined(separator: "\n") + "\n" }
        if let runTail, !runTail.isEmpty { s += "Last run (tail):\n" + runTail + "\n" }
        return s + "\nQuestion: " + question
    }

    /// The last lines of a run's output.
    public static func tail(_ output: String, lines: Int = 12) -> String {
        output.components(separatedBy: "\n").suffix(lines).joined(separator: "\n")
    }
}
