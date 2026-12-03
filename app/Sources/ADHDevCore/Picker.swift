import Foundation

/// One line of the ⌘K quick picker.
public struct PickerItem: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case screen, fight, task, client, day }

    /// Where the line leads. Screens go by name: home, focus, now, prep, history, today, settings.
    public enum Target: Hashable, Sendable {
        case screen(String), task(String), client(String), day(String), fight(Int)
    }

    public let kind: Kind
    public let title: String
    /// Ticket key, account and project, or a hint; searched as well.
    public let subtitle: String
    public let target: Target
    public var id: String { String(describing: target) }

    public init(kind: Kind, title: String, subtitle: String, target: Target) {
        (self.kind, self.title, self.subtitle, self.target) = (kind, title, subtitle, target)
    }
}

/// What the quick picker searches: screens, running fights, open tasks (Now order first), clients and active days.
public enum Picker {
    public static let screens: [(name: String, title: String)] = [
        ("home", "Home"), ("focus", "Focus"), ("now", "Now"), ("tickets", "Tickets"), ("prep", "Prep the round"),
        ("history", "History"), ("today", "Today"), ("settings", "Settings"),
    ]

    public static func items(board: Board?, now: [ListSection], activeDays: [String], fights: [(id: Int, title: String)]) -> [PickerItem] {
        var out = screens.map { PickerItem(kind: .screen, title: $0.title, subtitle: "screen", target: .screen($0.name)) }
        out += fights.map { PickerItem(kind: .fight, title: $0.title, subtitle: "fight", target: .fight($0.id)) }
        let titles = Dictionary(uniqueKeysWithValues: (board?.accounts ?? []).map { ($0.name, $0.title) })
        let open = (board.map(Lists.entries) ?? []).filter { !$0.item.isDone }
        let first = now.flatMap(\.entries)
        let seen = Set(first.map(\.id))
        out += (first + open.filter { !seen.contains($0.id) }).map { e in
            let where_ = "\(titles[e.account] ?? e.account) · \(e.project)"
            return PickerItem(kind: .task, title: e.item.title, subtitle: e.item.ticket.map { "\($0) · \(where_)" } ?? where_, target: .task(e.item.ref))
        }
        out += (board?.accounts ?? []).map {
            // The display name is shown; the ingest's name stays searchable.
            PickerItem(kind: .client, title: $0.title, subtitle: $0.title == $0.name ? "client" : "client · \($0.name)", target: .client($0.name))
        }
        out += activeDays.map { PickerItem(kind: .day, title: $0, subtitle: "day", target: .day($0)) }
        return out
    }

    /// `items` ranked against `query` on title and subtitle.
    public static func rank(_ query: String, _ items: [PickerItem]) -> [PickerItem] {
        Fuzzy.rank(query, items) { [$0.title, $0.subtitle] }
    }
}
