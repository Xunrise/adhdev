import ADHDevCore
import Foundation
import Observation

/// A markdown block ready to draw: inline styling is already resolved, so a view never parses while drawing.
enum RBlock {
    case heading(Int, AttributedString)
    case paragraph(AttributedString)
    case bullets([AttributedString])
    case numbered([AttributedString])
    case quote(AttributedString)
    case code(lang: String?, lines: [String], isDiff: Bool)

    init(_ b: MD.Block) {
        func inline(_ s: String) -> AttributedString {
            (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        }
        switch b {
        case .heading(let l, let t): self = .heading(l, inline(t))
        case .paragraph(let t): self = .paragraph(inline(t))
        case .bullets(let i): self = .bullets(i.map(inline))
        case .numbered(let i): self = .numbered(i.map(inline))
        case .quote(let t): self = .quote(inline(t))
        case .code(let lang, let lines, let isDiff): self = .code(lang: lang, lines: lines, isDiff: isDiff)
        }
    }
}

/// One message of the thread with everything its view needs, built once when the message changes.
struct ReaderItem: Identifiable {
    enum Part {
        case markdown([RBlock])
        case ask(String)
        case note(kind: String, text: String)
        case tools(Int, [String])
    }
    let message: ThreadMessage
    let parts: [Part]
    let questions: [String]
    let words: Int
    var id: String { message.id }

    init(_ m: ThreadMessage) {
        message = m
        parts = m.blocks.map {
            switch $0 {
            case .text(let t): .markdown(MD.blocks(t).map(RBlock.init))
            case .ask(let t): .ask(t)
            case .note(let k, let t): .note(kind: k, text: t)
            case .tools(let n, let titles): .tools(n, titles)
            }
        }
        questions = m.questions
        words = MD.plain(m.text).split(whereSeparator: \.isWhitespace).count
    }
}

/// The stored turns of one ticket's session plus the live one, as the Reader shows them. Stored messages are built
/// when turns change, the live message when the session view does; `items` is both, oldest first.
@MainActor @Observable
final class ThreadModel {
    let key: String
    private(set) var turns: [Turn] = []
    private(set) var more = false
    private(set) var loading = false
    private(set) var loaded = false
    private(set) var items: [ReaderItem] = []
    /// `items` through `ThreadClean`: no tool runs or warnings, the briefing as what you saw.
    private(set) var cleanItems: [ReaderItem] = []
    /// Change cards by the turn they close, from the route.
    private(set) var cards: [Int: ChangeCard] = [:]
    /// The whole route, for the canvas.
    private(set) var route = RouteGraph(nodes: [], edges: [])
    /// The session's notes, by id.
    private(set) var notes: [Note] = []
    /// The newest stored turn the cards were fetched for.
    var routedAt: Int?
    private(set) var history: [ThreadHistory.Group] = []
    @ObservationIgnored private var stored: [ReaderItem] = []
    @ObservationIgnored private var live: [ReaderItem] = []

    init(key: String) { self.key = key }

    /// The live message, if any (shown above the history in reading mode).
    var liveItems: [ReaderItem] { live }

    func merge(_ page: ThreadPage, older: Bool) {
        let first = turns.isEmpty
        turns = ThreadPaging.merge(turns, with: page.turns)
        if first || older { more = page.more }
        loaded = true
        history = ThreadHistory.groups(turns)
        stored = Conversation.assemble(stored: turns, live: nil).map(ReaderItem.init)
        refresh()
    }

    func setNotes(_ n: [Note]) { if n != notes { notes = n } }
    func setRoute(_ r: RouteGraph) { if r != route { route = r } }
    func setCards(_ c: [Int: ChangeCard]) { if c != cards { cards = c } }

    func setLive(_ v: SessionView?) {
        let messages = Conversation.assemble(stored: [], live: v)
        guard messages != live.map(\.message) else { return }
        live = messages.map(ReaderItem.init)
        refresh()
    }

    private func refresh() {
        items = stored + live
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        cleanItems = ThreadClean.messages(items.map(\.message)).map { m in
            if let i = byID[m.id], i.message == m { i } else { ReaderItem(m) }
        }
    }

    func begin() -> Bool {
        guard !loading else { return false }
        loading = true
        return true
    }
    func end() { loading = false }

    func turn(_ id: Int) -> Turn? { turns.first { $0.id == id } }
}
