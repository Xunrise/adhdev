import ADHDevCore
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

    /// `item.unblock`: a waiting item (blocker) goes back to todo.
    func unblock(_ ref: String) async {
        _ = await call("item.unblock", Ref(ref: ref), as: AnyJSON.self)
        await refresh()
    }

    func undo(_ ref: String) async {
        if undoOffer?.ref == ref { undoOffer = nil }
        Sound.undo()
        _ = await call("item.undo", Ref(ref: ref), as: Undone.self)
        await refresh()
    }

    /// Closes an ADHDev ticket with an optional summary (the task view's slider).
    func close(ticket key: String, summary: String) async -> Bool {
        let s = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        offerUndo("adhd:\(key)", fallback: key)
        Sound.done(combo: combo)
        guard await call("ticket.close", Close(key: key, summary: s.isEmpty ? nil : s), as: TicketDetail.self) != nil else {
            undoOffer = nil; return false
        }
        await refresh()
        return true
    }

    func ticket(_ key: String) async -> TicketDetail? { await call("ticket.get", ["key": key], as: TicketDetail.self) }

    /// `ticket.where`: where the ticket's code is in git. Nil when the daemon cannot tell (no repo).
    func whereIs(_ key: String) async -> Where? { await call("ticket.where", ["key": key], as: Where.self) }

    func update(_ u: Update) async { _ = await call("ticket.update", u, as: Ignored.self); await refresh() }

    // MARK: Tickets screen

    private struct Scope: Encodable { let project: String? }
    private struct Bulk: Encodable { let keys: [String]; var status: String?; var priority: Int? }
    private struct Move: Encodable { let keys: [String]; let project: String }
    private struct Keys: Encodable { let keys: [String] }
    private struct ProjectName: Encodable { let project: String }
    private struct Rename: Encodable { let project: String; let to: String }
    /// Accepts any JSON (array or object) for results we do not read.
    struct AnyJSON: Decodable, Sendable { init(from decoder: Decoder) throws {} }
    private struct Unassigned: Decodable, Sendable { let unassigned: Int }

    func tickets(project: String?) async -> [TicketRow]? { await call("ticket.list", Scope(project: project), as: [TicketRow].self) }

    func updateTickets(_ keys: [String], status: String? = nil, priority: Int? = nil) async {
        _ = await call("ticket.update", Bulk(keys: keys, status: status, priority: priority), as: AnyJSON.self)
        await refresh()
    }

    func moveTickets(_ keys: [String], to project: String) async {
        _ = await call("ticket.set_project", Move(keys: keys, project: project), as: AnyJSON.self)
        await refresh()
    }

    func deleteTickets(_ keys: [String]) async {
        _ = await call("ticket.delete", Keys(keys: keys), as: AnyJSON.self)
        await refresh()
    }

    func createProject(_ name: String) async -> Bool {
        let ok = await call("project.create", ProjectName(project: name), as: AnyJSON.self) != nil
        await refresh()
        return ok
    }

    func renameProject(_ name: String, to new: String) async -> Bool {
        let ok = await call("project.rename", Rename(project: name, to: new), as: AnyJSON.self) != nil
        await refresh()
        return ok
    }

    /// Returns how many tickets lost their project; nil when the daemon refused.
    func deleteProject(_ name: String) async -> Int? {
        let r = await call("project.delete", ProjectName(project: name), as: Unassigned.self)
        await refresh()
        return r?.unassigned
    }

    func comment(_ key: String, _ text: String) async -> TicketDetail? { await call("ticket.comment", Comment(key: key, text: text), as: TicketDetail.self) }

    func projects() async -> [String] { (await call("project.list", as: [ProjectInfo].self) ?? []).map(\.name) }

    /// Creates an ADHDev ticket; returns its key.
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

    // MARK: Due dates, bulk completion, import

    private struct Dues: Encodable { let dues: [String: JSONValue] }
    private struct MirrorMany: Encodable { let refs: [String]; let project: String }
    struct MirroredRef: Decodable, Sendable { let ref: String; let ticket: String }

    /// One date per ref (nil clears); all or nothing. False when the daemon refused, e.g. local tasks only (409).
    func setDues(_ dues: [String: String?]) async -> Bool {
        guard !dues.isEmpty else { return true }
        let ok = await call("item.set_due", Dues(dues: dues.mapValues { $0.map(JSONValue.string) ?? .null }), as: AnyJSON.self) != nil
        await refresh()
        return ok
    }

    /// Completes several items (the selection bar); one chord, one refresh.
    func complete(many refs: [String]) async {
        Sound.done(combo: combo)
        for r in refs { _ = await call("item.done", Ref(ref: r), as: Done.self) }
        await refresh()
    }

    /// Mirrors `refs` into the local project `target`, remembering it as the board project's import target when it
    /// changed. Returns how many became tickets; nil when the daemon refused.
    func importItems(_ refs: [String], account: String, project: String, saved: String?, into target: String) async -> Int? {
        if target != saved, !(await updateProject(account, project, ManagePayload(project: ["import_target": .string(target)]))) { return nil }
        let r = await call("item.mirror", MirrorMany(refs: refs, project: target), as: [MirroredRef].self)
        await refresh()
        if r != nil { Sound.relief(); Haptics.thud() }
        return r?.count
    }

    // MARK: Account and project settings

    /// `account.update`; null values clear. False when the daemon refused (the message shows in the top bar).
    func updateAccount(_ name: String, _ fields: [String: JSONValue]) async -> Bool {
        guard !fields.isEmpty else { return true }
        var args = fields
        args["account"] = .string(name)
        let ok = await call("account.update", args, as: AnyJSON.self) != nil
        await refresh()
        return ok
    }

    /// `board_project.update`; the payload's account fields travel in the same transaction.
    func updateProject(_ account: String, _ project: String, _ p: ManagePayload) async -> Bool {
        guard !p.project.isEmpty || !p.account.isEmpty else { return true }
        var args = p.project
        args["account"] = .string(account)
        args["project"] = .string(project)
        if !p.account.isEmpty { args["account_fields"] = .object(p.account) }
        let ok = await call("board_project.update", args, as: AnyJSON.self) != nil
        await refresh()
        return ok
    }

    /// Saves a Manage draft at the right level.
    func save(_ draft: ManageDraft, account: String, project: String?) async -> Bool {
        let p = draft.payload()
        guard let project, draft.mode != .account else { return await updateAccount(account, p.account) }
        return await updateProject(account, project, p)
    }

    private func offerUndo(_ ref: String, fallback: String? = nil) {
        undoOffer = UndoOffer(ref: ref, title: entries[ref]?.item.title ?? fallback ?? ref)
    }
}

/// Pomodoro. The daemon owns the block and completes it when it runs out; these only start, change and end it.
extension BoardStore {
    private struct StartBlock: Encodable {
        let plannedMin: Int
        let kind: String
        let ref: String?
        enum CodingKeys: String, CodingKey { case plannedMin = "planned_min", kind, ref }
    }
    private struct Planned: Encodable {
        let plannedMin: Int
        enum CodingKeys: String, CodingKey { case plannedMin = "planned_min" }
    }
    private struct Outcome: Encodable { let outcome: String }

    /// Starts a focus block of `focusLength` minutes, about `ref` when given.
    func startFocus(ref: String? = nil) async {
        Sound.start()
        _ = await call("focus.start", StartBlock(plannedMin: focusLength, kind: "focus", ref: ref), as: Ignored.self)
        await refresh()
    }

    /// Starts the offered break.
    func startBreak(_ minutes: Int) async {
        Sound.start()
        _ = await call("focus.start", StartBlock(plannedMin: minutes, kind: "break", ref: nil), as: Ignored.self)
        await refresh()
    }

    /// +/-5 minutes on the running block; refused (with a sound) outside 5...120 or when it would end it already.
    func adjustFocus(by delta: Int) async {
        guard let b = focus?.active, let m = FocusTimer.adjusted(b, by: delta, now: Date()) else { Sound.release(0.3); return }
        Sound.click()
        _ = await call("focus.adjust", Planned(plannedMin: m), as: Ignored.self)
        await refresh()
    }

    func stopFocus(completed: Bool) async {
        if !completed { Sound.release(0.5) }
        _ = await call("focus.stop", Outcome(outcome: completed ? "completed" : "abandoned"), as: Ignored.self)
        await refresh()
    }
}
