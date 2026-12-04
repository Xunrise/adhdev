import Foundation
import Testing
@testable import ADHDevCore

private func tool(_ title: String, at offset: Int?, id: String = "t") -> ToolCall {
    let o = offset.map(String.init) ?? "null"
    return try! JSONDecoder().decode(ToolCall.self, from: Data(#"{"id":"\#(id)","title":"\#(title)","kind":"read","status":"completed","offset":\#(o)}"#.utf8))
}

private func turn(_ id: Int, kind: String = "user", started: String = "2026-12-02T10:00:00.000Z", prompt: String = "p", reply: String, tools: [ToolCall] = [], error: String? = nil, round: Int? = nil) -> Turn {
    var o: [String: Any] = ["id": id, "session": "s", "kind": kind, "started": started, "ended": started, "prompt": prompt, "reply": reply, "stop_reason": "end_turn"]
    o["error"] = error
    o["round"] = round
    o["tools"] = tools.map { ["id": $0.id, "title": $0.title ?? "", "kind": "read", "status": "completed", "offset": $0.offset ?? NSNull()] as [String: Any] }
    return try! Board.decoder.decode(Turn.self, from: JSONSerialization.data(withJSONObject: o.compactMapValues { $0 }))
}

private func view(_ state: String, message: String, tools: [ToolCall] = [], user: String? = nil) -> SessionView {
    var log = ""
    if let user { log = #","log":[{"role":"user","text":"\#(user)"}]"# }
    let json = #"{"key":"K-1","state":"\#(state)","message":\#(String(data: try! JSONEncoder().encode(message), encoding: .utf8)!)\#(log)}"#
    var v = try! Board.decoder.decode(SessionView.self, from: Data(json.utf8))
    if !tools.isEmpty {
        let t = tools.map { #"{"id":"\#($0.id)","title":"\#($0.title ?? "")","offset":\#($0.offset ?? 0)}"# }.joined(separator: ",")
        v = try! Board.decoder.decode(SessionView.self, from: Data((json.dropLast() + #","tools":[\#(t)]}"#).utf8))
    }
    return v
}

struct ConversationTests {
    @Test func aLiveBriefingIsCleanedToWhatYouSaw() throws {
        let json = #"{"key":"K-1","state":"working","message":"","log":[{"role":"user","text":"fix it\n\n---\nname the ticket","seed":true,"shown":"fix it"}]}"#
        let v = try Board.decoder.decode(SessionView.self, from: Data(json.utf8))
        let all = Conversation.assemble(stored: [], live: v)
        #expect(all.map(\.role) == [.briefing])
        #expect(ThreadClean.messages(all).map(\.plainText) == ["fix it"])
        #expect(ThreadClean.messages(all).map(\.role) == [.you])
    }

    @Test func tagsAreStrippedAndStatusDropped() {
        let p = ReplyTags.split("[[status]] reading files\n[[say]] Hello there\nsecond line\n[[ask]]\nwhich branch?\n[[warn]] careful")
        #expect(p == [
            .init(kind: "say", text: "Hello there\nsecond line"),
            .init(kind: "ask", text: "which branch?"),
            .init(kind: "warn", text: "careful"),
        ])
    }

    @Test func whitespaceIsPreserved() {
        let p = ReplyTags.split("Intro\n\n    indented\n\n\nafter gap\n")
        #expect(p == [.init(kind: "say", text: "Intro\n\n    indented\n\n\nafter gap")])
        // An indented tag still counts; a status continuation line goes with its status.
        #expect(ReplyTags.split("  [[status]] a\nstill status\n[[say]] b") == [.init(kind: "say", text: "b")])
    }

    @Test func streamedSayChunksBecomeOneMessage() {
        // The stored reply is the raw concatenation of chunks, so tags can sit mid-stream.
        let m = Conversation.message(from: turn(1, reply: "[[say]] he" + "llo\n[[say]] world\n[[status]] last"))
        #expect(m.blocks == [.text("hello"), .text("world")])
        #expect(m.text == "hello\n\nworld")
    }

    @Test func toolsSplitTheReplyAndFold() {
        let reply = "before\n\nafter"
        let m = Conversation.message(from: turn(1, reply: reply, tools: [tool("A", at: 6, id: "1"), tool("B", at: 6, id: "2"), tool("C", at: 6, id: "3")]))
        #expect(m.blocks == [.text("before"), .tools(3, ["A", "B", "C"]), .text("after")])
    }

    @Test func toolRunsSeparatedByTextStaySeparate() {
        let m = Conversation.message(from: turn(1, reply: "ab", tools: [tool("A", at: 0, id: "1"), tool("B", at: 1, id: "2"), tool("C", at: 2, id: "3")]))
        #expect(m.blocks == [.tools(1, ["A"]), .text("a"), .tools(1, ["B"]), .text("b"), .tools(1, ["C"])])
    }

    @Test func offsetsAreUTF8BytesNotCharacters() {
        let reply = "Grüße 🎉 ok done"
        let at = "Grüße 🎉 ".utf8.count  // 6 characters + emoji: far fewer characters than bytes
        #expect(at > "Grüße 🎉 ".count)
        let m = Conversation.message(from: turn(1, reply: reply, tools: [tool("T", at: at)]))
        #expect(m.blocks == [.text("Grüße 🎉"), .tools(1, ["T"]), .text("ok done")])
    }

    @Test func aMidCharacterOffsetSnapsBack() {
        let m = Conversation.message(from: turn(1, reply: "a🎉b", tools: [tool("T", at: 3)]))  // inside the emoji
        #expect(m.blocks == [.text("a"), .tools(1, ["T"]), .text("🎉b")])
        // Missing and out-of-range offsets go to the end.
        let n = Conversation.message(from: turn(2, reply: "hi", tools: [tool("T", at: nil), tool("U", at: 99)]))
        #expect(n.blocks == [.text("hi"), .tools(2, ["T", "U"])])
    }

    @Test func aTagKindSurvivesAToolCall() {
        let m = Conversation.message(from: turn(1, reply: "[[ask]] first\nsecond", tools: [tool("T", at: 13)]))
        #expect(m.blocks == [.ask("first"), .tools(1, ["T"]), .ask("second")])
    }

    @Test func aTurnErrorIsAppended() {
        let m = Conversation.message(from: turn(1, reply: "", error: "boom"))
        #expect(m.blocks == [.note(kind: "error", text: "boom")])
    }

    @Test func theSeedFoldsIntoABriefing() {
        let all = Conversation.assemble(stored: [turn(1, kind: "seed", prompt: "Ticket K-1: t\n\nbody", reply: "ok"), turn(2, prompt: "do it", reply: "done")], live: nil)
        #expect(all.map(\.role) == [.briefing, .claude, .you, .claude])
        #expect(all[0].text == "Ticket K-1: t\n\nbody")
        // A user-supplied first prompt is not a briefing.
        #expect(Conversation.assemble(stored: [turn(1, kind: "user", prompt: "hi", reply: "yo")], live: nil).first?.role == .you)
    }

    @Test func storedTurnsComeOldestFirstWhateverTheirOrder() {
        let all = Conversation.assemble(stored: [turn(3, reply: "c"), turn(1, reply: "a"), turn(2, reply: "b")], live: nil)
        #expect(all.filter { $0.role == .claude }.map(\.text) == ["a", "b", "c"])
    }

    @Test func theLiveTurnIsAppendedOnlyWhileWorkingOrNeeding() {
        let stored = [turn(1, reply: "done")]
        for (state, shown) in [("working", true), ("needs", true), ("turn", false), ("ended", false), ("starting", false), ("none", false)] {
            let all = Conversation.assemble(stored: stored, live: view(state, message: "[[say]] typing", user: "next"))
            #expect(all.contains { $0.live } == shown, "\(state)")
        }
        let all = Conversation.assemble(stored: stored, live: view("working", message: "typing", user: "next"))
        #expect(all.suffix(2).map(\.role) == [.you, .claude] && all.last?.text == "typing" && all.last?.live == true)
        // Nothing streamed yet and no prompt in the log: nothing to add.
        #expect(Conversation.assemble(stored: stored, live: view("working", message: "")).count == 2)
    }

    @Test func liveToolsUseTheirOffsets() {
        let all = Conversation.assemble(stored: [], live: view("working", message: "ab", tools: [tool("T", at: 1)]))
        #expect(all.last?.blocks == [.text("a"), .tools(1, ["T"]), .text("b")])
    }

    @Test func questionsMergeAsksAndSentences() {
        let m = Conversation.message(from: turn(1, reply: "Done. Should I push?\n[[ask]] Should I push?\n[[ask]] Which branch?"))
        #expect(m.questions == ["Should I push?", "Which branch?"])
    }

    @Test func groupsByLocalDayAndRoundNewestFirst() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let turns = [
            turn(1, started: "2026-12-01T10:00:00.000Z", reply: "one", round: 7),
            turn(2, started: "2026-12-01T11:00:00.000Z", reply: "two?", round: 7),
            turn(3, started: "2026-12-01T23:30:00.000Z", reply: "three", round: 7),  // already 2 Dec in Berlin
            turn(4, started: "2026-12-02T09:00:00.000Z", reply: "**four**", round: nil),
        ]
        let g = ThreadHistory.groups(turns.shuffled(), calendar: cal)
        #expect(g.map(\.day) == ["2026-12-02", "2026-12-02", "2026-12-01"])
        #expect(g.map(\.round) == [nil, 7, 7])
        #expect(g.map { $0.entries.map(\.id) } == [[4], [3], [2, 1]])
        #expect(g[0].entries[0].snippet == "four" && g[2].entries[0].questions == 1)
    }

    @Test func answeringAndQuoting() {
        #expect(Answering.compose(question: "Which branch?", reply: "  main \n") == "> Which branch?\n\nmain")
        #expect(Answering.compose(question: "a\nb", reply: "") == "> a\n> b")
        #expect(Quote.insert("line 1\n\nline 3", into: "draft") == "> line 1\n>\n> line 3\n\ndraft")
    }

    @Test func theThreadFixtureDecodes() throws {
        let page = try Board.decoder.decode(ThreadPage.self, from: fixture("thread-sample"))
        #expect(page.turns.map(\.id) == [3, 2, 1] && !page.more)
        let seed = try #require(page.turns.last)
        #expect(seed.isSeed && seed.round == nil && seed.stopReason == "end_turn" && seed.error == nil)
        #expect(seed.tools.first?.offset == 20 && seed.tools.first?.title == "Read it")
        let m = Conversation.message(from: seed)
        #expect(m.blocks == [.text("first\n\n    indented"), .tools(1, ["Read it"]), .text("then more")])
    }
}

// MARK: - Clean view

private func seedTurn(shown: String?) -> Turn {
    var o: [String: Any] = ["id": 1, "session": "s", "kind": "seed", "started": "2026-12-02T10:00:00.000Z", "prompt": "Ticket K-1: t\n\nbody?", "reply": "[[ask]] which one?\n[[warn]] careful\n[[error]] bad", "stop_reason": "end_turn", "tools": [["id": "x", "title": "Read", "kind": "read", "status": "completed", "offset": 0]]]
    o["shown"] = shown
    return try! Board.decoder.decode(Turn.self, from: JSONSerialization.data(withJSONObject: o))
}

@Suite struct ThreadCleanTests {
    @Test func promptUsesShownExceptForTheSeed() {
        let typed = try! Board.decoder.decode(Turn.self, from: Data(#"{"id":2,"kind":"user","started":"s","prompt":"raw","shown":"what you saw","reply":"","tools":[]}"#.utf8))
        #expect(Conversation.prompt(of: typed)?.text == "what you saw")
        let plain = try! Board.decoder.decode(Turn.self, from: Data(#"{"id":2,"kind":"user","started":"s","prompt":"raw","reply":"","tools":[]}"#.utf8))
        #expect(Conversation.prompt(of: plain)?.text == "raw")
        let seed = Conversation.prompt(of: seedTurn(shown: "fix it"))
        #expect(seed?.role == .briefing && seed?.text == "Ticket K-1: t\n\nbody?" && seed?.shown == "fix it")
    }

    @Test func aBriefingBecomesWhatYouSaw() {
        let all = Conversation.assemble(stored: [seedTurn(shown: "fix it")], live: nil)
        let clean = ThreadClean.messages(all)
        #expect(clean.first?.role == .you && clean.first?.text == "fix it" && clean.first?.questions.isEmpty == true)
    }

    @Test func aBriefingWithoutShownTextIsDropped() {
        let clean = ThreadClean.messages(Conversation.assemble(stored: [seedTurn(shown: nil)], live: nil))
        #expect(clean.map(\.role) == [.claude])
    }

    @Test func toolsAndWarningsGoErrorsStay() {
        let clean = ThreadClean.messages(Conversation.assemble(stored: [seedTurn(shown: nil)], live: nil))
        #expect(clean[0].blocks == [.ask("which one?"), .note(kind: "error", text: "bad")])
    }

    @Test func messagesLeftEmptyGo() {
        let m = ThreadMessage(id: "a", role: .claude, blocks: [.tools(2, ["a", "b"]), .note(kind: "warn", text: "w")], turn: nil, round: nil, at: nil, live: false)
        #expect(ThreadClean.messages([m]).isEmpty)
    }
}
