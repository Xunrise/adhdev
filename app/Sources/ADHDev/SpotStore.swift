import ADHDevCore
import Foundation
import Observation

/// The tickets' spots, kept for the whole session, and the ⌃Tab cycle in progress. The workbench screen binds the open
/// ticket's editor (where it is, how to go to a spot); the keys and views only talk to this.
@MainActor @Observable
final class SpotStore {
    struct Cycle: Equatable {
        var index: Int
        /// The panel is up (⌃ held past the flick delay, or opened with ␣s).
        var shown = false
        /// Opened with ␣s: letting go of ⌃ means nothing, j k ↵ and Esc drive it.
        var sticky = false
    }

    private(set) var byTicket: [String: Spots] = [:]
    private(set) var cycle: Cycle?
    private(set) var ticket: String?
    @ObservationIgnored private var here: () -> Spot? = { nil }
    @ObservationIgnored private var go: (Spot) -> Void = { _ in }
    @ObservationIgnored private var showTask: Task<Void, Never>?

    /// The workbench of `ticket` is on screen: `here` is the editor's place now, `go` opens a spot in it.
    func bind(ticket: String, here: @escaping () -> Spot?, go: @escaping (Spot) -> Void) {
        cancel()
        self.ticket = ticket
        self.here = here
        self.go = go
        refresh()
    }

    /// Its screen went away; a newer ticket's `bind` may already have run.
    func unbind(_ ticket: String) { if self.ticket == ticket { cancel(); self.ticket = nil } }

    var spots: Spots { ticket.flatMap { byTicket[$0] } ?? Spots() }

    /// The editor moved to a file (or the caret to a line): that is the newest spot.
    func visit(_ spot: Spot) {
        guard let ticket else { return }
        byTicket[ticket, default: Spots()].visit(spot)
    }

    private func refresh() { if let s = here() { visit(s) } }

    // MARK: ⌃Tab

    /// The first press picks the previous spot (or the oldest going back); more presses walk on, wrapping.
    func advance(back: Bool = false) {
        refresh()
        let all = spots.cycle
        guard all.count > 1 else { return }
        if let c = cycle {
            cycle = Cycle(index: spots.step(from: c.index, back: back), shown: true, sticky: c.sticky)
            return
        }
        cycle = Cycle(index: spots.step(from: 0, back: back))
        // A quick flick jumps back without the panel; holding ⌃ shows it.
        showTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Tuning.Spots.hudDelay))
            if !Task.isCancelled { self?.cycle?.shown = true }
        }
    }

    /// ␣s: the panel at once, held open for j k ↵ and Esc.
    func openSticky() {
        refresh()
        guard spots.cycle.count > 1 else { return }
        cycle = Cycle(index: 1, shown: true, sticky: true)
    }

    func move(by step: Int) {
        guard let c = cycle else { return }
        cycle = Cycle(index: spots.step(from: c.index, back: step < 0), shown: true, sticky: c.sticky)
    }

    /// ⌃ released (or ↵): go to the chosen spot.
    func commit() {
        guard let c = cycle else { return }
        let list = spots.cycle
        cancel()
        if c.index > 0, list.indices.contains(c.index) { go(list[c.index]) }
    }

    func cancel() {
        showTask?.cancel()
        cycle = nil
    }

    var selected: Spot? { cycle.flatMap { spots.cycle.indices.contains($0.index) ? spots.cycle[$0.index] : nil } }

    // MARK: Pins

    /// ⌃1 to ⌃4 (and ␣1 to ␣4): the pinned file's last spot. Nothing for an empty slot or the file already open.
    func jump(slot: Int) {
        refresh()
        guard let target = spots.target(slot: slot), target.file != spots.current?.file else { return }
        cancel()
        go(target)
    }

    func open(_ spot: Spot) { cancel(); go(spot) }

    func togglePin(_ file: String) {
        guard let ticket else { return }
        byTicket[ticket, default: Spots()].togglePin(file)
    }

    /// Pin the file open now (or unpin it), or, with the panel up, the one selected there.
    func togglePinHere() {
        refresh()
        if let file = selected?.file ?? spots.current?.file { togglePin(file) }
    }

    // MARK: Leader

    /// The keys after ␣ that belong here: `s` opens the panel, `a` pins or unpins the open file, `1`–`4` jump to a pin.
    /// True when `key` was one of them. The editor's leader table calls this for those keys (Code and Review only).
    func leader(_ key: Character) -> Bool {
        switch key {
        case "s": openSticky()
        case "a": togglePinHere()
        case "1", "2", "3", "4": jump(slot: Int(String(key))! - 1)
        default: return false
        }
        return true
    }
}
