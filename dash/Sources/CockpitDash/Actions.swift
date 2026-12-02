import DashCore
import Foundation

/// Mutations: a tool call, then a refresh. Sounds and the undo offer live here so every entry point (list row,
/// task view, toast) behaves the same.
extension BoardStore {
    private struct Ref: Encodable { let ref: String }
    private struct Close: Encodable { let key: String; let summary: String? }
    private struct Add: Encodable { let project: String; let title: String; let body: String }
    private struct Mirror: Encodable { let ref: String; let project: String }
    private struct Comment: Encodable { let key: String; let text: String }
    struct Update: Encodable {
        let key: String
        var title: String?
        var body: String?
        var status: String?
        var priority: Int?
    }
    struct Done: Decodable, Sendable { let ref: String; let earned: Int }
    struct Undone: Decodable, Sendable { let ref: String; let taken: Int }
    struct Ignored: Decodable, Sendable {}

    /// Slider completion. The chord plays here, right after the slam; false when the daemon refused.
    func complete(_ ref: String) async -> Bool {
        offerUndo(ref)
        Sound.done(combo: combo)
        guard await call("item.done", Ref(ref: ref), as: Done.self) != nil else { undoOffer = nil; return false }
        await refresh()
        return true
    }

    func undo(_ ref: String) async {
        if undoOffer?.ref == ref { undoOffer = nil }
        Sound.undo()
        _ = await call("item.undo", Ref(ref: ref), as: Undone.self)
        await refresh()
    }

    /// Closes a cockpit ticket with an optional summary (the task view's slider).
    func close(ticket key: String, summary: String) async -> Bool {
        let s = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        offerUndo("cockpit:\(key)", fallback: key)
        Sound.done(combo: combo)
        guard await call("ticket.close", Close(key: key, summary: s.isEmpty ? nil : s), as: TicketDetail.self) != nil else {
            undoOffer = nil; return false
        }
        await refresh()
        return true
    }

    func ticket(_ key: String) async -> TicketDetail? { await call("ticket.get", ["key": key], as: TicketDetail.self) }

    func update(_ u: Update) async { _ = await call("ticket.update", u, as: Ignored.self); await refresh() }

    func comment(_ key: String, _ text: String) async -> TicketDetail? { await call("ticket.comment", Comment(key: key, text: text), as: TicketDetail.self) }

    func projects() async -> [String] { (await call("project.list", as: [ProjectInfo].self) ?? []).map(\.name) }

    /// Creates a cockpit ticket; returns its key.
    func create(project: String, title: String, body: String) async -> String? {
        let r = await call("ticket.add", Add(project: project, title: title, body: body), as: CreatedTicket.self)
        await refresh()
        if r != nil { Sound.relief(); Haptics.thud() }
        return r?.key
    }

    /// Mirrors an external item as a ticket of `project`; returns the ticket key.
    func mirror(_ ref: String, project: String) async -> String? {
        let r = await call("item.mirror", Mirror(ref: ref, project: project), as: Mirrored.self)
        await refresh()
        if r != nil { Sound.relief(); Haptics.thud() }
        return r?.ticket
    }

    private func offerUndo(_ ref: String, fallback: String? = nil) {
        undoOffer = UndoOffer(ref: ref, title: entries[ref]?.item.title ?? fallback ?? ref)
    }
}
