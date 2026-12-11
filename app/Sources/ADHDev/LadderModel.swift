import ADHDevCore
import Foundation
import Observation

/// The ladder of one ticket: its units from the daemon, which one is current, the manual runs and the automatic run's
/// status. The daemon owns all of it; this is a view that polls about once a second while a run is live.
@MainActor @Observable
final class LadderModel {
    /// What Code and Review show in the middle: the editor, or the route canvas.
    enum Center { case editor, route }

    private(set) var ticket = ""
    private(set) var units: [LadderUnit] = []
    private(set) var auto: AutoStatus?
    private(set) var picked: Int?
    var center: Center = .editor
    var automatic = false
    var autoplay = true
    private(set) var error: String?
    private(set) var running = false

    @ObservationIgnored private let api = API(timeout: 60)
    @ObservationIgnored private var poll: Task<Void, Never>?
    /// Called on every poll while a run is live, so the editor can reload what Claude changed.
    @ObservationIgnored var onTick: (() -> Void)?

    var liveRun: Bool { auto?.running == true }
    var current: LadderUnit? { Ladder.current(units, picked: picked, running: liveRun ? auto?.unit : nil) }
    var ready: Bool { units.contains { $0.runnable && $0.status != .passing } }

    func load(ticket: String) async {
        self.ticket = ticket
        units = []
        auto = nil
        picked = nil
        center = .editor
        await refresh()
        if liveRun { automatic = true }
        startPolling()
    }

    func stop() { poll?.cancel(); poll = nil }

    private func startPolling() {
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                if self.liveRun { await self.refresh(); self.onTick?() }
            }
        }
    }

    func refresh() async {
        guard !ticket.isEmpty else { return }
        do {
            let list = try await api.tool("unit.list", ["ticket": ticket], as: LadderList.self).units
            let status = try await api.tool("auto.status", ["ticket": ticket], as: AutoStatus.self)
            let wasLive = liveRun
            // The first red → green of a unit is the relief.
            for u in list where u.status == .passing && units.first(where: { $0.id == u.id })?.status == .failing { Sound.relief() }
            units = list
            auto = status
            error = nil
            if wasLive && !status.running { onTick?() }
        } catch { self.error = error.localizedDescription }
    }

    // MARK: Units

    func select(_ u: LadderUnit, in wb: WorkbenchModel) {
        guard !liveRun, u.runnable else { return }
        picked = u.id
        center = .editor
        wb.open(u.testFile)
        if let line = wb.testLines.first(where: { $0.value == u.testName })?.key { wb.jump(to: u.testFile, line: line - 1, character: 0) }
    }

    /// Runs the current unit's test and records what it found.
    func runCurrent(in wb: WorkbenchModel) async {
        guard let u = current, u.runnable, !liveRun, !running else { return }
        running = true
        defer { running = false }
        await wb.run(.unit, test: u.testName)
        guard let r = wb.last, r.kind == .unit else { return }
        let now = ISO8601DateFormatter().string(from: Date())
        var upd = UnitPatch(id: u.id, secs: r.result.secs)
        if r.result.ok {
            (upd.status, upd.greenMsg, upd.greened) = ("green", "\(u.testName) passes", now)
        } else {
            upd.status = "red"
            upd.redMsg = r.result.firstError ?? r.result.output.components(separatedBy: "\n").last { !$0.isEmpty } ?? "failed"
            if u.started == nil { upd.started = now }
        }
        await update(upd)
    }

    func raiseHelp(_ u: LadderUnit, to level: Int) async {
        if level > u.helpLevel { await update(UnitPatch(id: u.id, helpLevel: level)) }
    }

    private func update(_ args: UnitPatch) async {
        do { _ = try await api.tool("unit.update", args, as: Ignored.self) } catch { self.error = error.localizedDescription }
        await refresh()
    }

    // MARK: Automatic

    func start(in wb: WorkbenchModel) async {
        wb.save()
        struct Args: Encodable { let ticket: String; let autoplay: Bool }
        do {
            auto = try await api.tool("auto.start", Args(ticket: ticket, autoplay: autoplay), as: AutoStatus.self)
            error = nil
        } catch { self.error = error.localizedDescription }
        await refresh()
    }

    func stopRun() async {
        do { auto = try await api.tool("auto.stop", ["ticket": ticket], as: AutoStatus.self) } catch { self.error = error.localizedDescription }
        await refresh()
    }
}

#if DEBUG
extension LadderModel {
    /// `ADHDEV_WB_MODE=<auto|manual>`, `ADHDEV_WB_AUTOPLAY=<0|1>`, `ADHDEV_WB_SELECT=<unit idx>` picks a unit,
    /// `ADHDEV_WB_START=1` starts the automatic run (or runs the current unit by hand), `ADHDEV_WB_ROUTE=1` opens Route,
    /// `ADHDEV_WB_SHAPE=<text>` opens Plan with that first message and `ADHDEV_WB_SHAPE_FILE=1` files the task once Claude's first turn ends.
    func applyDebug(_ env: [String: String], wb: WorkbenchModel, shape: ShapeModel, fights: FightStore, workspace: WorkspaceStore) {
        if let m = env["ADHDEV_WB_MODE"] { automatic = m == "auto" }
        if let a = env["ADHDEV_WB_AUTOPLAY"] { autoplay = a == "1" }
        if let i = env["ADHDEV_WB_SELECT"].flatMap(Int.init), let u = units.first(where: { $0.idx == i }) { select(u, in: wb) }
        if env["ADHDEV_WB_ROUTE"] == "1" { center = .route }
        if env["ADHDEV_WB_START"] == "1" {
            Task { try? await Task.sleep(for: .seconds(2)); if automatic { await start(in: wb) } else { await runCurrent(in: wb) } }
        }
        if let text = env["ADHDEV_WB_SHAPE"] {
            workspace.setMode(.plan, for: ticket)
            shape.first = text
            Task {
                await shape.start(project: wb.project ?? wb.repoName, repo: wb.repoName)
                guard env["ADHDEV_WB_SHAPE_FILE"] == "1", let key = shape.key else { return }
                let api = API(timeout: 30)
                for _ in 0..<900 {
                    try? await Task.sleep(for: .seconds(1))
                    if let s = try? await api.session(key), s.state == .turn { break }
                }
                await shape.file(fights: fights)
            }
        }
    }
}
#endif

struct Ignored: Decodable, Sendable { init(from decoder: Decoder) throws {} }

/// The fields of `unit.update` the app writes by hand (nil fields are left out).
struct UnitPatch: Encodable, Sendable {
    let id: Int
    var status: String?
    var redMsg: String?
    var greenMsg: String?
    var secs: Double?
    var greened: String?
    var started: String?
    var helpLevel: Int?
    enum CodingKeys: String, CodingKey { case id, status, secs, greened, started, redMsg = "red_msg", greenMsg = "green_msg", helpLevel = "help_level" }
}
