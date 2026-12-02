import Foundation

// MARK: - Pick

/// What the Pick column lists and how the keyboard walks it.
public enum PrepPick {
    public struct Group: Equatable, Identifiable, Sendable {
        public let account: String
        public let project: String
        public let entries: [Entry]
        public var id: String { "\(account)·\(project)" }
        public var title: String { "\(account) · \(project)" }
    }

    /// Open items grouped by account and project. `query` matches title, ref, project and account; `account` keeps
    /// one client; `lateOnly` keeps overdue items; `excluding` holds the ticket keys already in the lineup.
    public static func groups(board: Board?, query: String, account: String?, lateOnly: Bool, excluding: Set<String>) -> [Group] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        var out: [Group] = []
        for a in board?.accounts ?? [] where account == nil || account == a.name {
            for p in a.projects {
                let es = p.items.filter { i in
                    !i.isDone && !(i.ticket.map(excluding.contains) ?? false) && (!lateOnly || i.overdue)
                        && (needle.isEmpty || [i.title, i.ref, p.name, a.name].contains { $0.localizedCaseInsensitiveContains(needle) })
                }
                .map { Entry(item: $0, account: a.name, project: p.name) }
                if !es.isEmpty { out.append(Group(account: a.name, project: p.name, entries: es)) }
            }
        }
        return out
    }

    /// The accounts that have an open item: one chip each.
    public static func accounts(board: Board?) -> [String] {
        (board?.accounts ?? []).filter { $0.projects.contains { $0.items.contains { !$0.isDone } } }.map(\.name)
    }

    public static func flat(_ groups: [Group]) -> [Entry] { groups.flatMap(\.entries) }

    /// The ref the selection lands on after ↑ (`-1`) or ↓ (`+1`): the ends hold, and no selection starts at the
    /// nearest end.
    public static func move(from ref: String?, in list: [Entry], by step: Int) -> String? {
        guard !list.isEmpty else { return nil }
        guard let ref, let i = list.firstIndex(where: { $0.item.ref == ref }) else { return (step < 0 ? list.last : list.first)?.item.ref }
        return list[min(list.count - 1, max(0, i + step))].item.ref
    }

    /// Where the selection goes when `ref` leaves the list (added, say): the item that takes its place, else the one
    /// before it.
    public static func after(removing ref: String, in list: [Entry]) -> String? {
        guard let i = list.firstIndex(where: { $0.item.ref == ref }) else { return nil }
        if i + 1 < list.count { return list[i + 1].item.ref }
        return i > 0 ? list[i - 1].item.ref : nil
    }

    /// `keys` with `key` moved in front of `target` (to the end when `target` is nil or unknown).
    public static func reordered(_ keys: [String], moving key: String, before target: String?) -> [String] {
        guard keys.contains(key), key != target else { return keys }
        var out = keys.filter { $0 != key }
        out.insert(key, at: target.flatMap(out.firstIndex(of:)) ?? out.count)
        return out
    }
}

// MARK: - Start

public enum PrepStart {
    public enum Reason: Equatable, Sendable { case emptyLineup, roundRunning, starting }
    public enum State: Equatable, Sendable {
        case ready(bosses: Int, claude: Int)
        case disabled(Reason)
        public var enabled: Bool { if case .ready = self { true } else { false } }
    }

    public static func state(lineup: Int, claude: Int, roundRunning: Bool, starting: Bool) -> State {
        if roundRunning { return .disabled(.roundRunning) }
        if starting { return .disabled(.starting) }
        if lineup == 0 { return .disabled(.emptyLineup) }
        return .ready(bosses: lineup, claude: claude)
    }
}

// MARK: - Quick Look

public struct TicketObjective: Equatable, Sendable {
    public let text: String
    public let done: Bool
}

public enum TicketObjectives {
    /// The `- [ ] …` / `- [x] …` lines of a ticket body, in order.
    public static func parse(_ body: String) -> [TicketObjective] {
        body.split(separator: "\n", omittingEmptySubsequences: true).compactMap { raw in
            let t = raw.trimmingCharacters(in: .whitespaces)
            for (mark, done) in [("- [ ]", false), ("* [ ]", false), ("- [x]", true), ("- [X]", true), ("* [x]", true)] where t.hasPrefix(mark) {
                let text = t.dropFirst(mark.count).trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : TicketObjective(text: text, done: done)
            }
            return nil
        }
    }
}

public enum LastSession {
    public struct Summary: Equatable, Sendable {
        /// The first three non-empty lines of the newest stored turn's reply, markdown stripped.
        public let reply: String
        /// The text of the ticket's last `closed` event.
        public let closed: String?
        public var isEmpty: Bool { reply.isEmpty && closed == nil }
    }

    public static func summary(turn: Turn?, events: [TicketEvent]) -> Summary {
        // Fenced code is left out; the rest is read line by line.
        let lines = MD.blocks(turn?.reply ?? "").flatMap { b -> [String] in
            switch b {
            case .heading(_, let t), .paragraph(let t), .quote(let t): t.split(separator: "\n").map(String.init)
            case .bullets(let items), .numbered(let items): items
            case .code: []
            }
        }
        .map(MD.plain).filter { !$0.isEmpty }
        let closed = events.last { $0.kind == "closed" }?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return Summary(reply: lines.prefix(3).joined(separator: " "), closed: closed?.isEmpty == false ? closed : nil)
    }
}
