import Foundation
import Testing
@testable import ADHDevCore

/// Serves canned responses; one handler at a time, so the suite is serialized.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        let (status, body) = Self.handler!(request)
        let r = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) struct APITests {
    func api(_ handler: @escaping (URLRequest) -> (Int, Data)) -> API {
        StubProtocol.handler = handler
        StubProtocol.requests = []
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        return API(port: 4748, session: URLSession(configuration: c))
    }

    @Test func unchangedRevIsNotDecodedAgain() async throws {
        let sample = try fixture("board-sample")
        var calls = 0
        let api = api { _ in
            calls += 1
            // The second body shares the rev but would not decode as a board.
            return (200, calls == 1 ? sample : Data(#"{"rev":"cc93db0028fc9235"}"#.utf8))
        }
        let first = try await api.board()
        #expect(first?.rev == "cc93db0028fc9235")
        #expect(try await api.board() == nil)
    }

    @Test func theLiveFieldsComeThroughEvenWhenTheRevIsUnchanged() async throws {
        let sample = try fixture("board-sample")
        var calls = 0
        let api = api { _ in
            calls += 1
            if calls == 1 { return (200, sample) }
            return (200, Data(#"{"rev":"cc93db0028fc9235","focus":{"active":null,"last":null},"round":null}"#.utf8))
        }
        let first = try await api.poll()
        #expect(first.board != nil && first.live.focus?.active?.id == 2 && first.live.round?.id == 1)
        let second = try await api.poll()
        #expect(second.board == nil)
        #expect(second.live.focus == FocusLive(active: nil, last: nil) && second.live.round == nil)
    }

    @Test func aToolCallForcesTheNextBoardThrough() async throws {
        let sample = try fixture("board-sample")
        let api = api { r in r.url!.path == "/api/board" ? (200, sample) : (200, Data(#"{"earned":10}"#.utf8)) }
        _ = try await api.board()
        struct R: Decodable, Sendable { let earned: Int }
        let r: R = try await api.tool("item.done", ["ref": "adhd:R-2"])
        #expect(r.earned == 10)
        #expect(try await api.board() != nil)
    }

    @Test func recentTicketsKeepTheBoardRev() async throws {
        let sample = try fixture("board-sample")
        let api = api { r in
            r.url!.path == "/api/board" ? (200, sample) : (200, Data(#"[{"key":"R-2","at":"2026-12-01T10:00:00.000Z"}]"#.utf8))
        }
        _ = try await api.board()
        #expect(try await api.recentTickets() == [RecentTicket(key: "R-2", at: "2026-12-01T10:00:00.000Z")])
        #expect(StubProtocol.requests.last?.url?.path == "/api/tools/ticket.recent")
        #expect(try await api.board() == nil)
    }

    @Test func sendsGuardHeadersAndToolBody() async throws {
        let api = api { _ in (200, Data("{}".utf8)) }
        struct E: Decodable, Sendable {}
        let _: E = try await api.tool("item.undo", ["ref": "secretary:n1"])
        let r = try #require(StubProtocol.requests.first)
        #expect(r.url?.absoluteString == "http://127.0.0.1:4748/api/tools/item.undo")
        #expect(r.httpMethod == "POST")
        #expect(r.value(forHTTPHeaderField: "x-tk") == "1")
        #expect(r.value(forHTTPHeaderField: "Host") == "localhost:4748")
    }

    private func body(_ r: URLRequest) -> [String: Any] {
        var data = r.httpBody ?? Data()
        if data.isEmpty, let s = r.httpBodyStream {
            s.open(); defer { s.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    @Test func ticketUpdateEncodesKeys() async throws {
        struct U: Encodable { let keys: [String]; let status: String }
        struct E: Decodable, Sendable {}
        let api = api { _ in (200, Data("[]".utf8)) }
        let _: E? = try? await api.tool("ticket.update", U(keys: ["A-1", "A-2"], status: "todo"))
        let r = try #require(StubProtocol.requests.first)
        #expect(r.url?.path == "/api/tools/ticket.update")
        let b = body(r)
        #expect(b["keys"] as? [String] == ["A-1", "A-2"] && b["status"] as? String == "todo")
    }

    @Test func projectRenameSendsProjectAndTo() async throws {
        struct E: Decodable, Sendable {}
        let api = api { _ in (200, Data("{}".utf8)) }
        let _: E = try await api.tool("project.rename", ["project": "old", "to": "new"])
        let r = try #require(StubProtocol.requests.first)
        #expect(r.url?.path == "/api/tools/project.rename")
        #expect(body(r) as? [String: String] == ["project": "old", "to": "new"])
    }

    @Test func surfacesTheDaemonsErrorMessage() async {
        let api = api { _ in (409, Data(#"{"error":"ticket R-1 has a live session"}"#.utf8)) }
        await #expect(throws: APIError.server(status: 409, message: "ticket R-1 has a live session")) { try await api.board() }
    }

    @Test func fallsBackToTheStatusWhenThereIsNoErrorBody() async {
        let api = api { _ in (502, Data("<html>".utf8)) }
        await #expect(throws: APIError.server(status: 502, message: "HTTP 502")) { try await api.board() }
    }

    @Test func garbageIsADecodingError() async {
        let api = api { _ in (200, Data("nope".utf8)) }
        do { _ = try await api.board(); Issue.record("expected a throw") } catch let e as APIError {
            if case .decoding = e {} else { Issue.record("wrong error \(e)") }
        } catch { Issue.record("wrong error \(error)") }
    }

    @Test func portDefaultsAndOverrides() {
        let d = UserDefaults(suiteName: "dash-test-\(UUID())")!
        #expect(API.port(defaults: d) == 4747)
        d.set(4748, forKey: "port")
        #expect(API.port(defaults: d) == 4748)
    }

    @Test func focusHistoryDecodesAndToleratesAnOlderDaemon() async throws {
        let body = #"[{"id":3,"ref":null,"kind":"focus","planned_min":25,"started":"2026-12-02T09:00:00.000Z","ended":"2026-12-02T09:25:00.000Z","outcome":"completed","round":null,"xp":25}]"#
        let ok = api { _ in (200, Data(body.utf8)) }
        let blocks = try await ok.focusHistory(limit: 50)
        #expect(blocks.first?.plannedMin == 25 && blocks.first?.ref == nil)
        #expect(StubProtocol.requests.last?.url?.path == "/api/focus/history" && StubProtocol.requests.last?.url?.query == "limit=50")
        let old = api { _ in (404, Data()) }
        #expect(try await old.focusHistory().isEmpty)
    }

    @Test func identicalFightBodiesAreNotDecodedAgain() async throws {
        let sample = try fixture("fights-sample")
        let api = api { _ in (200, sample) }
        #expect(try await api.fights()?.count == 1)
        #expect(try await api.fights() == nil)
    }

    @Test func sessionRoutesEncodeTheKeyAndPostActions() async throws {
        let api = api { _ in (200, Data(#"{"key":"quest:p q","state":"working"}"#.utf8)) }
        let v = try await api.acp("quest:p q", "prompt", ["text": "hi"])
        #expect(v.state == .working)
        let r = try #require(StubProtocol.requests.first)
        #expect(r.url?.absoluteString == "http://127.0.0.1:4748/api/acp/quest%3Ap%20q/prompt", "\(r.url!.absoluteString)")
        #expect(r.httpMethod == "POST")
        _ = try await api.session("K-1")
        #expect(StubProtocol.requests.last?.url?.path == "/api/acp/K-1" && StubProtocol.requests.last?.httpMethod == "GET")
    }

    @Test func threadQueryAndMissingRoute() async throws {
        let sample = try fixture("thread-sample")
        let ok = api { _ in (200, sample) }
        let page = try await ok.thread("K-1", before: 9, limit: 5)
        #expect(page.turns.count == 3)
        #expect(StubProtocol.requests.last?.url?.absoluteString == "http://127.0.0.1:4748/api/acp/K-1/thread?limit=5&before=9")
        let old = api { _ in (404, Data(#"{"error":"not found"}"#.utf8)) }
        #expect(try await old.thread("K-1") == ThreadPage(turns: [], more: false))
    }
}

extension APITests {
    @Test func routeGetsAndMissingIsEmpty() async throws {
        let sample = try fixture("route-sample")
        let ok = api { _ in (200, sample) }
        #expect(try await ok.route("K-1").nodes.count == 5)
        #expect(StubProtocol.requests.last?.url?.path == "/api/acp/K-1/route")
        let old = api { _ in (404, Data(#"{"error":"not found"}"#.utf8)) }
        #expect(try await old.route("K-1").nodes.isEmpty)
    }
}

extension APITests {
    @Test func notesGetAndMissingIsEmpty() async throws {
        let body = Data(#"{"notes":[{"id":1,"key":"K-1","title":"Fast","lines":[{"text":"a","mark":"ok","ev":"c3-0"}],"was":["Slow"],"pinned":true,"suggested":false,"away":false,"by":"you","turn":null,"x":null,"y":null,"created":"t"}]}"#.utf8)
        let ok = api { _ in (200, body) }
        let n = try await ok.notes("K-1")
        #expect(n.map(\.title) == ["Fast"])
        #expect(n[0].lines == [Note.Line(text: "a", mark: "ok", ev: "c3-0")])
        #expect(n[0].was == ["Slow"])
        #expect(StubProtocol.requests.last?.url?.path == "/api/acp/K-1/notes")
        let old = api { _ in (404, Data(#"{"error":"not found"}"#.utf8)) }
        #expect(try await old.notes("K-1").isEmpty)
    }
}
