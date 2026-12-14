import ADHDevCore
import SwiftUI
import WebKit

/// Review's core: the ticket's Waypoint case screen (ticket and bounties, board and journey, evidence drawer, review
/// bar) in Waypoint's host mode. A code source opened with ⌘ comes back as `(path, 1-based line)`.
struct ReviewCanvas: NSViewRepresentable {
    let url: URL
    let open: (String, Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: NSViewRepresentableContext<ReviewCanvas>) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "adhdev")
        #if DEBUG
        // `ADHDEV_CANVAS_JS=<js>` runs in the page 6 s after it loaded (to drive it headless); its value is logged.
        if let js = ProcessInfo.processInfo.environment["ADHDEV_CANVAS_JS"],
           let lit = try? String(decoding: JSONEncoder().encode(js), as: UTF8.self) {
            let post = "window.webkit.messageHandlers.adhdev.postMessage"
            let run = "setTimeout(()=>{try{\(post)({type:'log',message:String(eval(\(lit)))})}catch(e){\(post)({type:'log',message:'error: '+e})}},6000);"
            cfg.userContentController.addUserScript(WKUserScript(source: run, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        #endif
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.setValue(false, forKey: "drawsBackground")
        #if DEBUG
        // `ADHDEV_CANVAS_FOCUS=1` gives the page the keys 6 s in, as a click into it would.
        if ProcessInfo.processInfo.environment["ADHDEV_CANVAS_FOCUS"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { web.window?.makeFirstResponder(web) }
        }
        #endif
        web.load(URLRequest(url: url))
        context.coordinator.shown = url
        return web
    }

    func updateNSView(_ web: WKWebView, context: NSViewRepresentableContext<ReviewCanvas>) {
        context.coordinator.open = open
        if context.coordinator.shown != url {
            context.coordinator.shown = url
            web.load(URLRequest(url: url))
        }
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "adhdev")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var open: ((String, Int) -> Void)?
        var shown: URL?

        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let body = m.body as? [String: Any] else { return }
            switch body["type"] as? String {
            case "open":
                if let path = body["path"] as? String { open?(path, (body["line"] as? Int) ?? 1) }
            case "log":
                NSLog("review canvas: %@", body["message"] as? String ?? "")
            default:
                break
            }
        }
    }
}

/// The ticket's Waypoint case: found or made through the daemon (`review.case`), then fed the ticket's notes and
/// My path (`WaypointFeed`) each time Review opens.
@MainActor @Observable
final class ReviewCase {
    enum State: Equatable {
        case loading
        case ready(URL)
        case unavailable(String)
    }

    private(set) var state: State = .loading
    @ObservationIgnored private let api = API(timeout: 40)
    @ObservationIgnored private var ticket: String?
    @ObservationIgnored private var caseID: String?
    @ObservationIgnored private var server: URL?
    @ObservationIgnored private var symbols: [String: [Syntax.Symbol]] = [:]

    private struct Found: Decodable, Sendable {
        let caseId: String?
        let url: String?
        let error: String?
    }

    /// Finds (or has Waypoint make) the case, then feeds it.
    func open(ticket: String, path: VisitPath, root: URL?) async {
        if ticket != self.ticket { (self.ticket, caseID, server) = (ticket, nil, nil) }
        if caseID == nil {
            state = .loading
            do {
                let f = try await api.tool("review.case", ["key": ticket], as: Found.self)
                guard let id = f.caseId, let s = f.url, let url = URL(string: s) else {
                    state = .unavailable(f.error ?? "No Waypoint case for this ticket.")
                    return
                }
                caseID = id
                server = URL(string: "\(url.scheme ?? "http")://\(url.host ?? "127.0.0.1"):\(url.port ?? 80)")
                state = .ready(url)
            } catch {
                state = .unavailable(error.localizedDescription)
                return
            }
        }
        await feed(ticket: ticket, path: path, root: root)
    }

    /// One batch of actions bringing the case up to date with the notes and the path.
    private func feed(ticket: String, path: VisitPath, root: URL?) async {
        guard let caseID, let server else { return }
        do {
            let notes = try await api.notes(ticket)
            let (data, _) = try await URLSession.shared.data(from: server.appendingPathComponent("api/cases/\(caseID)"))
            let existing = try JSONDecoder().decode(WaypointCase.self, from: data)
            let batch = WaypointFeed.actions(notes: notes, path: path, symbol: { [self] in symbol($0, line: $1, root: root) },
                                             existing: existing, by: Self.me, at: ISO8601DateFormatter().string(from: Date()))
            var r = URLRequest(url: server.appendingPathComponent("api/cases/\(caseID)/actions"))
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "content-type")
            r.httpBody = try JSONSerialization.data(withJSONObject: [
                "action": JSONSerialization.jsonObject(with: JSONEncoder().encode(batch)), "by": Self.me,
            ])
            _ = try await URLSession.shared.data(for: r)
        } catch {
            NSLog("review case feed: %@", "\(error)")
        }
    }

    /// Waypoint's person id for the user.
    private static let me = "martin"

    private func symbol(_ path: String, line: Int, root: URL?) -> String? {
        if symbols[path] == nil {
            let text = root.flatMap { try? String(contentsOf: $0.appendingPathComponent(path), encoding: .utf8) } ?? ""
            symbols[path] = Syntax.outline(text, path: path)
        }
        return symbols[path]?.first { $0.line == line }?.name
    }
}

extension NSWindow {
    /// The keys go to a web page (Review's case screen): plain keys are the page's, as in a text field.
    var typingInWeb: Bool {
        var v = firstResponder as? NSView
        while let view = v, !(view is WKWebView) { v = view.superview }
        return v != nil
    }
}
