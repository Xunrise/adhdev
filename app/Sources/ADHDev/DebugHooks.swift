#if DEBUG
import AppKit
import ADHDevCore
import SwiftUI

/// Debug builds only, for checking screens without screen-recording permission (`screencapture` needs it):
/// - `ADHDEV_SCREEN=<home|day|day:YYYY-MM-DD|history|focus|now|prep|settings|chat|client:<name>|project:<account>/<project>|task:<ref>|battle:<id>|workbench[:<ticket>]>`
///   opens that screen on launch, and `ADHDEV_MANAGE=1` opens its Manage overlay;
/// - `ADHDEV_SELECT=<n>` ticks the first n open rows of a project screen;
/// - `ADHDEV_SIZE=<w>x<h>` sizes the window's content and pins its origin;
/// - `ADHDEV_SNAP=<png>` writes the key window's contents to that file every 2 s;
/// - `ADHDEV_WB_FILE=<path>` opens that file in the workbench, `ADHDEV_WB_CARET=<line>[:<col>]` puts the caret there and
///   `ADHDEV_WB_RUN=<unit|check|test|lint>` runs it once, `ADHDEV_WB_DEFINE=1` goes to the definition at the caret (read by `WorkbenchModel`);
/// - the ladder (read by `LadderModel`): `ADHDEV_WB_MODE=<auto|manual>`, `ADHDEV_WB_AUTOPLAY=<0|1>`, `ADHDEV_WB_SELECT=<unit idx>`,
///   `ADHDEV_WB_START=1` (run), `ADHDEV_WB_ROUTE=1`, `ADHDEV_WB_SHAPE=<first message>`, `ADHDEV_WB_SHAPE_FILE=1`; and
///   `ADHDEV_WB_REPLACE=<old>=><new>` edits the open buffer, `ADHDEV_WB_ITEMS=<json>` stands in for the ticket's items
///   (`{"file":…,"related":[…],"notes":{…}}`: ★, dimming and descriptions on the minimap) and `ADHDEV_WB_MAP_CLICK=<0…1>`
///   clicks the minimap that far down (all read by `WorkbenchModel`);
/// - `ADHDEV_WB_WISH_PIN=<line>,<line>…` pins the wishlang notes of those (1-based) lines once the session has loaded;
/// - `ADHDEV_PHASE=<proto|spec|plan|build|ship>` draws every boss in that workflow form;
/// - `ADHDEV_HEADLESS=1` makes every window invisible and click-through and never activates the app, so nothing is taken from the
///   user's screen; drive it with `ADHDEV_KEYS` and read it with `ADHDEV_SNAP`;
/// - `ADHDEV_QUIT_AFTER=<seconds>` quits the app that long after launch (for runs started in the background);
/// - `ADHDEV_KEYS=<keys>` types them, 0.4 s apart: `^x` is ⌃x (`^T` is ⌃Tab, `^B` ⌃⇧Tab), `@x` is ⌘x, `%x` is ⌥x, `~r` ⏎, `~e` esc, `~t` tab, `_` space,
///   `&` lets go of the modifiers (⌥ up), `#` writes the next numbered snapshot (`<ADHDEV_SNAP>` with `-1`, `-2`… before `.png`),
///   and a space waits 1.5 s;
/// - `ADHDEV_SNAP_WS=1` writes the window server's copy of this app's own window (`screencapture -l`, read-only) instead of
///   `cacheDisplay`, which keeps layer effects like the blur; the headless window then is 1 % opaque instead of 0 (a fully
///   transparent window cannot be captured). At 1 % the captured colours keep only a few levels; `ADHDEV_SNAP_WS=2` keeps
///   the window opaque and moves it far off every screen instead, so the capture has its real colours.
@MainActor
enum DebugHooks {
    private static var timer: Timer?
    private static var shots = 0
    private static let headless = ProcessInfo.processInfo.environment["ADHDEV_HEADLESS"] == "1"
    /// Read by the boss art on any thread.
    nonisolated static let phase = ProcessInfo.processInfo.environment["ADHDEV_PHASE"].flatMap(Phase.init(rawValue:))

    static func install(nav: Navigator) {
        let env = ProcessInfo.processInfo.environment
        if env["ADHDEV_MANAGE"] == "1" { nav.manageOnOpen = true }
        if let s = env["ADHDEV_SCREEN"].flatMap(screen) { nav.go(s) }
        if let size = env["ADHDEV_SIZE"].flatMap(parseSize), let w = window() {
            // A fixed origin as well: a restored fractional frame shifts text by half a point between launches.
            w.setContentSize(size)
            w.setFrameTopLeftPoint(NSPoint(x: 40, y: (NSScreen.main?.visibleFrame.maxY ?? 900) - 40))
        }
        if let keys = env["ADHDEV_KEYS"] { feed(keys) }
        if let s = env["ADHDEV_QUIT_AFTER"].flatMap(Double.init) {
            Task { @MainActor in try? await Task.sleep(for: .seconds(s)); NSApp.terminate(nil) }
        }
        guard let path = env["ADHDEV_SNAP"], timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { snapshot(to: path) }
        }
    }

    /// Every window the app opens stays invisible and ignores the mouse; the app never activates itself.
    static func hideWindowsIfHeadless() {
        guard ProcessInfo.processInfo.environment["ADHDEV_HEADLESS"] == "1" else { return }
        NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { n in
            guard let w = n.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                let ws = ProcessInfo.processInfo.environment["ADHDEV_SNAP_WS"].flatMap { Double($0) }
                let alpha: CGFloat = ws.map { CGFloat($0 == 2 ? 1 : $0 < 1 ? $0 : 0.01) } ?? 0
                if w.alphaValue != alpha { w.alphaValue = alpha }
                // Off every screen, so an opaque window still takes nothing from the user's.
                if ws == 2, w.frame.minX > -20000 { w.setFrameOrigin(NSPoint(x: -30000, y: w.frame.minY)) }
                if !w.ignoresMouseEvents { w.ignoresMouseEvents = true }
            }
        }
    }

    private static func window() -> NSWindow? { NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible } }

    static func screen(_ name: String) -> Screen? {
        let (head, arg) = name.split(separator: ":", maxSplits: 1).map(String.init).pair
        switch head {
        case "home": return .home
        case "history": return .history
        case "focus": return .focus
        case "now": return .now
        case "tickets": return .tickets
        case "prep": return .prep
        case "settings": return .settings
        case "chat": return .chat(nil)
        case "day": return .day(arg ?? Self.today)
        case "client": return arg.map(Screen.client)
        case "project":
            let p = (arg ?? "").split(separator: "/", maxSplits: 1).map(String.init)
            return p.count == 2 ? .project(p[0], p[1]) : nil
        case "task": return arg.map(Screen.task)
        case "workbench": return .workbench(arg)
        case "battle": return arg.flatMap(Int.init).map(Screen.battle)
        default: return nil
        }
    }

    private static var today: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private static func parseSize(_ s: String) -> CGSize? {
        let p = s.lowercased().split(separator: "x").compactMap { Double($0) }
        return p.count == 2 ? CGSize(width: p[0], height: p[1]) : nil
    }

    private static func snapshot(to path: String) {
        if ProcessInfo.processInfo.environment["ADHDEV_SNAP_WS"] != nil, let w = window() {
            let n = w.windowNumber
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l\(n)", path]
            try? p.run()
            p.waitUntilExit()
            return
        }
        guard let view = window()?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
    }
}

private extension Array where Element == String {
    var pair: (String, String?) { (first ?? "", count > 1 ? self[1] : nil) }
}
extension DebugHooks {
    static func feed(_ keys: String) {
        Task { @MainActor in
            var chars = Array(keys)[...]
            while let c = chars.popFirst() {
                try? await Task.sleep(for: .seconds(c == " " ? 1.5 : 0.4))
                if c == "#", let path = ProcessInfo.processInfo.environment["ADHDEV_SNAP"] {
                    shots += 1
                    snapshot(to: path.replacingOccurrences(of: ".png", with: "-\(shots).png"))
                    continue
                }
                guard c != " ", let w = window() else { continue }
                // Command keys only reach a key window; an invisible one can be key without the app taking the screen.
                if headless, !w.isKeyWindow { w.makeKey() }
                var flags: NSEvent.ModifierFlags = [], code: UInt16 = 0, s = String(c)
                var types: [NSEvent.EventType] = [.keyDown, .keyUp]
                if c == "&" {
                    types = [.flagsChanged]; s = ""
                } else if c == "_" {
                    (code, s) = (49, " ")
                } else if "^@%~".contains(c), let k = chars.popFirst() {
                    s = String(k)
                    switch c {
                    case "^":
                        flags = .control
                        if k == "T" || k == "B" { (code, s) = (48, "\t"); if k == "B" { flags.insert(.shift) } }
                    case "@": flags = .command
                    case "%": flags = .option; if k == "t" { (code, s) = (48, "\t") }
                    default: (code, s) = k == "r" ? (36, "\r") : k == "t" ? (48, "\t") : (53, "\u{1b}")
                    }
                }
                if s.first?.isUppercase == true { flags.insert(.shift) }
                if c == "&" {
                    // ⌥ up: a flagsChanged event cannot be made with keyEvent, so it comes from a CGEvent with no flags.
                    if let cg = CGEvent(source: nil) { cg.type = .flagsChanged; cg.flags = []; if let e = NSEvent(cgEvent: cg) { NSApp.postEvent(e, atStart: false) } }
                    continue
                }
                for t in types {
                    if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: w.windowNumber,
                                                context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
            }
        }
    }
}
#endif
