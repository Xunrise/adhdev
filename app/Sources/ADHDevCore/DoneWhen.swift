import Foundation

/// The "Done when" list of a unit: "compiles", then one line per assert of its test function.
public enum DoneWhen {
    public enum State: Sendable, Equatable {
        case pass, fail, unknown
        public var mark: String { switch self { case .pass: "✓"; case .fail: "✕"; case .unknown: "○" } }
    }

    public struct Item: Sendable, Equatable {
        public let label: String
        public let state: State
    }

    public struct Assert: Sendable, Equatable {
        /// 1-based source line of the `assert…!` statement.
        public let line: Int
        /// The assert's message, or its statement when it has none.
        public let label: String
    }

    /// The asserts inside `fn <test>(`, from its line to the closing brace at the same indent.
    public static func asserts(in source: String, test: String) -> [Assert] {
        let lines = source.components(separatedBy: "\n")
        guard let fn = lines.firstIndex(where: { $0.contains("fn \(test)(") }) else { return [] }
        let indent = lines[fn].prefix(while: { $0 == " " })
        let end = lines[fn...].firstIndex { $0 == indent + "}" } ?? lines.count
        var out: [Assert] = []
        for i in (fn + 1)..<max(fn + 1, end) where lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("assert") {
            var statement = ""
            for j in i..<lines.count {
                statement += lines[j]
                if lines[j].trimmingCharacters(in: .whitespaces).hasSuffix(");") { break }
            }
            let quoted = statement.components(separatedBy: "\"")
            let label = quoted.count >= 3 ? quoted[quoted.count - 2] : statement.trimmingCharacters(in: .whitespaces)
            out.append(Assert(line: i + 1, label: label))
        }
        return out
    }

    /// The line a failed assert panicked at in `testFile`, from `panicked at <testFile>:<line>:<col>`.
    public static func panicLine(in output: String, testFile: String) -> Int? {
        for l in output.components(separatedBy: "\n") {
            guard let r = l.range(of: "panicked at \(testFile):") else { continue }
            if let n = Int(l[r.upperBound...].prefix(while: \.isNumber)) { return n }
        }
        return nil
    }

    /// `run` is nil before the unit has been run. Asserts before the panicking line count as passed, the panicking one
    /// failed and those after it stay unknown. A build error leaves every assert unknown; a green run passes them all.
    public static func items(source: String, test: String, testFile: String, run: (ok: Bool, output: String)?) -> [Item] {
        let asserts = asserts(in: source, test: test)
        guard let run else {
            return [Item(label: "compiles", state: .unknown)] + asserts.map { Item(label: $0.label, state: .unknown) }
        }
        let compiled = !(run.output.contains("error[") || run.output.contains("could not compile"))
        let panic = panicLine(in: run.output, testFile: testFile)
        return [Item(label: "compiles", state: compiled ? .pass : .fail)] + asserts.map { a in
            let state: State = switch (compiled, run.ok, panic) {
            case (false, _, _): .unknown
            case (_, true, _): .pass
            case (_, _, let p?): a.line < p ? .pass : a.line == p ? .fail : .unknown
            default: .unknown
            }
            return Item(label: a.label, state: state)
        }
    }
}
