#if DEBUG
import AppKit
import DashCore
import SwiftUI

/// Debug builds only, for checking screens without screen-recording permission (`screencapture` needs it):
/// - `COCKPIT_SCREEN=<home|day|day:YYYY-MM-DD|history|focus|now|prep|settings|client:<name>|task:<ref>|battle:<id>>`
///   opens that screen on launch;
/// - `COCKPIT_SIZE=<w>x<h>` sizes the window's content and pins its origin;
/// - `COCKPIT_SNAP=<png>` writes the key window's contents to that file every 2 s.
@MainActor
enum DebugHooks {
    private static var timer: Timer?

    static func install(nav: Navigator) {
        let env = ProcessInfo.processInfo.environment
        if let s = env["COCKPIT_SCREEN"].flatMap(screen) { nav.go(s) }
        if let size = env["COCKPIT_SIZE"].flatMap(parseSize), let w = window() {
            // A fixed origin as well: a restored fractional frame shifts text by half a point between launches.
            w.setContentSize(size)
            w.setFrameTopLeftPoint(NSPoint(x: 40, y: (NSScreen.main?.visibleFrame.maxY ?? 900) - 40))
        }
        guard let path = env["COCKPIT_SNAP"], timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { snapshot(to: path) }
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
        case "day": return .day(arg ?? Self.today)
        case "client": return arg.map(Screen.client)
        case "task": return arg.map(Screen.task)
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
        guard let view = window()?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
    }
}

private extension Array where Element == String {
    var pair: (String, String?) { (first ?? "", count > 1 ? self[1] : nil) }
}
#endif
