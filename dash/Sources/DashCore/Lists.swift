import Foundation

/// An item with the account and project it sits under.
public struct Entry: Equatable, Identifiable, Sendable {
    public let item: Item
    public let account: String
    public let project: String
    public var id: String { item.ref }
}

public struct ListSection: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable { case overdue, dueThisWeek, waiting, project }
    public let title: String
    /// The same heading as written, for a skin that does not shout ("Overdue", a project name as it is).
    public let plain: String
    public let kind: Kind
    public let entries: [Entry]
    public var id: String { title }
}

/// One row of the daemon's `ticket.recent`: an open ticket and when it last saw activity.
public struct RecentTicket: Decodable, Equatable, Sendable {
    public let key: String
    public let at: String
    public init(key: String, at: String) { self.key = key; self.at = at }
}

/// Grouping and sorting for the list screens. Uses the daemon's `overdue` / `due_this_week` flags only, so the
/// app never does date maths against its own clock. Run once per board `rev`, never in a view body.
public enum Lists {
    public static func entries(_ board: Board) -> [Entry] {
        board.accounts.flatMap { a in a.projects.flatMap { p in p.items.map { Entry(item: $0, account: a.name, project: p.name) } } }
    }

    /// The sidebar's Recent section: tasks opened here or touched by Claude or the CLI (`activity`), newest first.
    /// Done tasks and refs that are not on the board are left out.
    public static func recent(entries: [String: Entry], opened: [String: Date], activity: [RecentTicket],
                              limit: Int = Tuning.Feedback.recentLimit) -> [Entry] {
        var at = opened
        for r in activity {
            guard let d = Formatting.timestamp(r.at) else { continue }
            let ref = "cockpit:" + r.key
            at[ref] = max(at[ref] ?? d, d)
        }
        return at.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .compactMap { entries[$0.key] }
            .filter { !$0.item.isDone }
            .prefix(limit).map { $0 }
    }

    /// Overdue, Due this week, Waiting on others; empty sections are left out. Done items never appear.
    public static func now(_ board: Board) -> [ListSection] {
        let open = entries(board).filter { !$0.item.isDone }
        func section(_ title: String, _ kind: ListSection.Kind, _ keep: (Item) -> Bool) -> ListSection {
            ListSection(title: title, plain: title.prefix(1) + title.dropFirst().lowercased(), kind: kind, entries: byDue(open.filter { keep($0.item) }))
        }
        return [
            section("OVERDUE", .overdue) { $0.status != .waiting && $0.overdue },
            section("DUE THIS WEEK", .dueThisWeek) { $0.status != .waiting && !$0.overdue && $0.dueThisWeek },
            section("WAITING ON OTHERS", .waiting) { $0.status == .waiting },
        ].filter { !$0.entries.isEmpty }
    }

    /// One section per project: overdue, open, waiting, then the done items (newest first) at the bottom.
    public static func client(_ account: Account) -> [ListSection] {
        account.projects.compactMap { p in
            let es = p.items.map { Entry(item: $0, account: account.name, project: p.name) }
            guard !es.isEmpty else { return nil }
            let sorted = stableSorted(es) { a, b in
                let (ra, rb) = (rank(a.item), rank(b.item))
                if ra != rb { return ra < rb }
                if ra == 3 { return (a.item.doneAt ?? "") > (b.item.doneAt ?? "") }
                return dueBefore(a.item, b.item)
            }
            return ListSection(title: p.name.uppercased(), plain: p.name, kind: .project, entries: sorted)
        }
    }

    static func rank(_ i: Item) -> Int { i.isDone ? 3 : i.status == .waiting ? 2 : i.overdue ? 0 : 1 }

    /// Earlier due first, no due last; ties keep the daemon's order.
    private static func byDue(_ es: [Entry]) -> [Entry] { stableSorted(es) { dueBefore($0.item, $1.item) } }

    private static func dueBefore(_ a: Item, _ b: Item) -> Bool {
        switch (a.due, b.due) {
        case (let x?, let y?): x < y
        case (_?, nil): true
        default: false
        }
    }

    /// `sorted(by:)` does not promise to keep the order of equal elements; this does.
    private static func stableSorted(_ es: [Entry], by less: (Entry, Entry) -> Bool) -> [Entry] {
        es.enumerated().sorted { less($0.element, $1.element) || (!less($1.element, $0.element) && $0.offset < $1.offset) }.map(\.element)
    }
}

/// Keyboard selection over a list of row ids, shared by every list screen and Prep's Pick column.
public enum ListNav {
    /// A selection step: by n rows (negative is up), or to either end.
    public enum Move: Equatable, Sendable {
        case by(Int), first, last
    }

    public static func apply(_ m: Move, from ref: String?, in list: [String]) -> String? {
        switch m {
        case .by(let n): move(from: ref, in: list, by: n)
        case .first: list.first
        case .last: list.last
        }
    }

    /// The id the selection lands on after moving `step` rows: the ends hold, and no selection starts at the
    /// nearest end.
    public static func move(from ref: String?, in list: [String], by step: Int) -> String? {
        guard !list.isEmpty else { return nil }
        guard let ref, let i = list.firstIndex(of: ref) else { return step < 0 ? list.last : list.first }
        return list[min(list.count - 1, max(0, i + step))]
    }

    /// Where the selection goes when `ref` leaves the list (added, say): the row that takes its place, else the
    /// one before it.
    public static func after(removing ref: String, in list: [String]) -> String? {
        guard let i = list.firstIndex(of: ref) else { return nil }
        if i + 1 < list.count { return list[i + 1] }
        return i > 0 ? list[i - 1] : nil
    }
}

extension Lists {
    /// The sections with only the entries that fuzzy-match `query` (title, ticket key, account, project); empty
    /// sections go. An empty query keeps everything.
    public static func filter(_ sections: [ListSection], query: String) -> [ListSection] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return sections }
        return sections.compactMap { s in
            let es = s.entries.filter { Fuzzy.score(query, fields: [$0.item.title, $0.item.ticket ?? "", $0.account, $0.project]) != nil }
            return es.isEmpty ? nil : ListSection(title: s.title, plain: s.plain, kind: s.kind, entries: es)
        }
    }
}
