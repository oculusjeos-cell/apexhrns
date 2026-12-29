import Foundation
import Testing
@testable import ApexHRNS

@Suite("Messages")
struct CodecTests {
    private func decode(_ text: String) throws -> Decoded { Decoded(try JSONValue(parsing: text)) }
    private func at(_ milliseconds: Int64) -> Date { Date(milliseconds: milliseconds) }

    /// Every message the PC sends, with nothing left over.
    static let known = [
        #"{"v":1,"t":"ready","app":"apex","version":"4.2.0","device":"Studio"}"#,
        #"{"v":1,"t":"capabilities","models":[{"id":"m1","label":"Model One","provider":"claude","contextWindow":200000}],"efforts":{"claude":[{"id":"low","name":"Low","short":"L"}],"xai":[]},"defaultModel":"m1","protocolVersion":2,"minPhoneBuild":0,"desktopVersion":"4.2.0","bootId":"b1","shortcuts":[{"kind":"notes","label":"Notes","detail":"One tap"}]}"#,
        #"{"v":1,"t":"sessions.list.result","id":"q","sessions":[]}"#,
        #"{"v":1,"t":"session.updated","sessionId":"c1","title":"New","replaySequence":0}"#,
        #"{"v":1,"t":"heartbeat","sessionId":"c1","streaming":true,"workersActive":0,"turnId":"t1","ts":1}"#,
        #"{"v":1,"t":"session.history","sessionId":"c1","messages":[],"found":true,"complete":true,"historyRevision":0,"replayFence":0,"streaming":false}"#,
        #"{"v":1,"t":"history.chunk","sessionId":"c1","histId":"h","idx":0,"total":1,"messages":[]}"#,
        #"{"v":1,"t":"history.chunk","sessionId":"c1","histId":"h","index":0,"total":1,"messages":[]}"#,
        #"{"v":1,"t":"delta","sessionId":"c1","kind":"chunk","text":"","msgId":"a1","replaySequence":1}"#,
        #"{"v":1,"t":"delta","sessionId":"c1","kind":"thinking","text":"hm","msgId":"a1","thinkingStartedAt":5}"#,
        #"{"v":1,"t":"delta","sessionId":"c1","kind":"tool","callId":"s1","name":"Read","summary":"a.txt","msgId":"a1"}"#,
        #"{"v":1,"t":"delta","sessionId":"c1","kind":"tool_result","callId":"s1","ok":false,"msgId":"a1"}"#,
        #"{"v":1,"t":"delta","sessionId":"c1","kind":"steer","injected":true,"text":"also","assistantMessageId":"a2","msgId":"a1"}"#,
        #"{"v":1,"t":"delta","sessionId":"c1","kind":"usage","in":0,"out":3,"context":10,"contextWindow":100}"#,
        #"{"v":1,"t":"delta","sessionId":"c1","kind":"todos","todos":[{"content":"One","status":"in_progress"}]}"#,
        #"{"v":1,"t":"delta","sessionId":"c1","kind":"workflow","event":{"type":"agent","agentId":"w1","phase":"start","label":"Look"}}"#,
        #"{"v":1,"t":"delta","sessionId":"c1","kind":"reset","msgId":"a1"}"#,
        #"{"v":1,"t":"delta","sessionId":"c1","kind":"done","msgId":"a1","stopReason":"end_turn"}"#,
        #"{"v":1,"t":"delta","sessionId":"c1","kind":"error","message":"No"}"#,
        #"{"v":1,"t":"message.user","sessionId":"c1","id":"u1","text":"hi","ts":1,"replaySequence":2}"#,
        #"{"v":1,"t":"resumed.turn","sessionId":"c1","phase":"chunk","msgId":"a1","text":"x"}"#,
        #"{"v":1,"t":"send.ack","id":"m","sessionId":"c1","mode":"steer","ok":true,"accepted":true}"#,
        #"{"v":1,"t":"delivery.ack","id":"m","sessionId":"c1","ok":false,"error":"Busy","retryable":true}"#,
        #"{"v":1,"t":"toast","id":"m","tone":"error","title":"No","body":"Why"}"#,
        #"{"v":1,"type":"app.error","level":"warn","code":"quota","message":"Later","quota":{"resetAt":9}}"#,
        #"{"v":1,"t":"protocol.error","id":"m","frameType":"x","code":"unsupported","error":"unknown"}"#,
        #"{"v":1,"t":"phone.unlink.result","id":"m","ok":false,"code":"failed","error":"No"}"#,
        #"{"v":1,"t":"session.created","id":"m","createId":"n","sessionId":"c2","ok":true}"#,
        #"{"v":1,"t":"tool.detail.result","id":"m","callId":"s1","input":"","result":"","masked":false,"truncated":false}"#,
        #"{"v":1,"t":"session.access.result","id":"m","sessionId":"c1","supported":true,"skills":{"items":[{"id":"k","name":"Skill","enabled":false}]}}"#,
        #"{"v":1,"t":"session.permission.result","id":"m","sessionId":"c1","ok":true,"mode":"ask","epoch":0,"modes":[{"id":"ask","label":"Ask","description":""}]}"#,
        #"{"v":1,"t":"session.permission.waiting","sessionId":"c1","mode":"auto","expiresAt":5}"#,
        #"{"v":1,"t":"session.permission.changed","sessionId":"c1","mode":"auto","epoch":2}"#,
        #"{"v":1,"t":"approvals.state","items":[],"more":0,"closed":[]}"#,
        #"{"v":1,"t":"ask.request","sessionId":"c1","ask":{"id":"q1","kind":"confirm","title":"Sure?"}}"#,
        #"{"v":1,"t":"ask.cancel","id":"q1"}"#,
        #"{"v":1,"t":"ask.open","ids":[]}"#,
        #"{"v":1,"t":"update.state","supported":true,"state":"live","current":"4.2.0","hasUpdate":false}"#,
        #"{"v":1,"t":"usage.windows","windows":[{"key":"5h","label":"5 hours","usedPct":0}]}"#,
        #"{"v":1,"t":"usage.accounts","accounts":[{"id":"a","provider":"claude","windows":[{"key":"5h","usedPct":null}],"freshness":"fresh"}]}"#,
        #"{"v":1,"t":"providers.state","providers":[{"id":"claude","label":"Claude","signedIn":true,"accounts":[]}]}"#,
        #"{"v":1,"t":"files.list.result","id":"m","ok":true,"path":null,"parent":null,"entries":[{"kind":"drive","name":"D:","path":"D:\\"}]}"#,
        #"{"v":1,"t":"session.field.result","id":"m","sessionId":"c1","ok":true,"kind":"model","model":"m2"}"#,
        #"{"v":1,"t":"session.rename.result","id":"m","sessionId":"c1","ok":true,"title":"T"}"#,
        #"{"v":1,"t":"session.archive.result","id":"m","sessionId":"c1","ok":true}"#,
        #"{"v":1,"t":"session.delete.result","id":"m","sessionId":"c1","ok":true}"#,
        #"{"v":1,"t":"session.compact.result","id":"m","sessionId":"c1","ok":true}"#,
        #"{"v":1,"t":"session.clear.result","id":"m","sessionId":"c1","ok":true}"#,
        #"{"v":1,"t":"session.stop.result","id":"m","sessionId":"c1","ok":true}"#,
        #"{"v":1,"t":"session.capability.result","id":"k","kind":"skills","sessionId":"c1","ok":true}"#,
        #"{"v":1,"t":"worker.action.result","id":"m","sessionId":"c1","workerId":"w1","action":"stop","ok":true}"#,
        #"{"v":1,"t":"approval.answer.result","id":"m","approvalId":"p1","ok":true,"outcome":"allowed","by":"phone"}"#,
        #"{"v":1,"t":"ask.answer.result","id":"m","askId":"q1","ok":true}"#,
        #"{"v":1,"t":"provider.signin.result","id":"m","provider":"claude","ok":true}"#,
    ]

    @Test(arguments: known)
    func readsEveryMessage(_ text: String) throws {
        let decoded = try decode(text)
        #expect(decoded.message != nil)
        #expect(decoded.unknown == [])
        #expect(decoded.malformed == [])
    }

    /// Nothing crashes and nothing goes missing without a count, whatever field is broken.
    @Test(arguments: known)
    func survivesEveryBrokenField(_ text: String) throws {
        let message = try #require(try JSONValue(parsing: text).object)
        let junks: [JSONValue] = [.null, [], [:], "", -1, .double(1.5), true, ["x": ["y"]], [.null, 3]]
        for key in message.keys {
            for junk in junks {
                var broken = message
                broken[key] = junk
                let decoded = Decoded(.object(broken))
                #expect(decoded.message != nil || !decoded.unknown.isEmpty || !decoded.malformed.isEmpty)
            }
            var short = message
            short[key] = nil
            let decoded = Decoded(.object(short))
            #expect(decoded.message != nil || !decoded.unknown.isEmpty || !decoded.malformed.isEmpty)
        }
    }

    @Test func countsWhatItDoesNotKnow() throws {
        #expect(try decode(#"{"v":1,"t":"brand.new","id":"x"}"#) == Decoded(message: nil, unknown: ["brand.new"]))
        #expect(try decode(#"{"t":"delta","sessionId":"c","kind":"sparkle"}"#) == Decoded(message: nil, unknown: ["delta.sparkle"]))
        #expect(try decode(#"{"t":"resumed.turn","sessionId":"c","phase":"later","msgId":"m"}"#).unknown == ["resumed.turn.later"])
        #expect(try decode("[1]") == Decoded(message: nil, malformed: ["message"]))
        #expect(try decode(#"{"id":"no type"}"#) == Decoded(message: nil, malformed: ["message"]))
    }

    @Test func countsWhatIsMalformed() throws {
        #expect(try decode(#"{"t":"heartbeat","sessionId":"c"}"#) == Decoded(message: nil, malformed: ["heartbeat.streaming"]))
        #expect(try decode(#"{"t":"delta","sessionId":"c","kind":"chunk","text":5}"#).malformed == ["delta.text"])
        #expect(try decode(#"{"t":"history.chunk","sessionId":"c","histId":"h","idx":3,"total":3,"messages":[]}"#).malformed == ["history.chunk.index"])
    }

    @Test func oneBadRowDoesNotHideTheOthers() throws {
        let decoded = try decode(#"{"t":"sessions.list.result","sessions":[{"id":"a","title":"A"},{"title":"no id"},7,{"id":"b","title":"","updatedAt":"soon"}]}"#)
        guard case .chats(let rows)? = decoded.message else {
            Issue.record("not a list")
            return
        }
        #expect(rows.map(\.id) == ["a", "b"])
        #expect(rows[1].title == "")
        #expect(decoded.malformed == ["sessions.list.result.sessions[].id", "sessions.list.result.sessions[]", "sessions.list.result.sessions[].updatedAt"])
    }

    @Test func emptyValuesAreValues() throws {
        let text = #"{"t":"session.updated","sessionId":"c","title":"","streaming":false,"workersActive":0,"workers":[],"contextUsed":0,"fast":false,"model":null,"replaySequence":0}"#
        guard case .chatChanged(let row, let sequence)? = try decode(text).message else {
            Issue.record("not a row")
            return
        }
        #expect(sequence == 0)
        var chat = Chat(id: "c", title: "Old", model: "m1", effort: "high", fast: true)
        chat.isStreaming = true
        chat.runningHelpers = 2
        chat.helpers = [Helper(id: "w", title: "W", phase: .running)]
        chat.memory.used = 50
        row.apply(to: &chat)
        #expect(chat.title == "")
        #expect(!chat.isStreaming)
        #expect(chat.runningHelpers == 0)
        #expect(chat.helpers == [])
        #expect(chat.memory.used == 0)
        #expect(chat.fast == false)
        #expect(chat.model == nil)
        // Not sent, so not changed.
        #expect(chat.effort == "high")
    }

    @Test func readsAStoredMessage() throws {
        let decoded = try decode("""
        {"t":"session.history","sessionId":"c","found":true,"complete":true,"messages":[
        {"id":"a","role":"assistant","ts":1000,"content":"Hi there","thinking":"hm","thinkingMs":0,
         "toolCalls":[{"callId":"s1","name":"Bash","summary":"ls","seq":0,"done":true,"ok":true},{"callId":"s2","name":"Read","seq":2,"done":false},{"callId":"s3","name":"Read","ok":false}],
         "usage":{"in":0,"out":5,"context":7},"stopped":true},
        {"id":"b","role":"assistant","ts":2000,"content":"","error":"Broke"},{"id":"c","role":"assistant","ts":2000,"content":"","error":true},
        {"id":"d","role":"wizard","ts":3000,"content":"x"}]}
        """)
        guard case .history(let history)? = decoded.message else {
            Issue.record("not a history")
            return
        }
        #expect(decoded.malformed == ["session.history.messages[].role"])
        #expect(history.entries.map(\.id) == ["a", "b", "c"])
        let entry = history.entries[0]
        #expect(entry.date == at(1_000))
        #expect(entry.thinking?.duration == 0)
        #expect(entry.steps.map(\.status) == [.done, .running, .failed])
        #expect(entry.steps.map(\.anchor) == [0, 2, nil])
        #expect(entry.usage?.input == 0)
        #expect(entry.ending == .stopped)
        #expect(history.entries[1].ending == .failed("Broke"))
        #expect(history.entries[2].ending == .failed(""))
    }

    // MARK: Requests for a yes

    static let approval = #"{"id":"p1","sessionId":"c1","toolName":"Bash","title":"Run a command","effect":"Runs it","risk":"low","fields":[{"name":"command","value":"ls \"a/b\""}],"complete":true,"desktopOnly":false,"digest":"d1","ttlMs":60000}"#

    private func board(_ items: String, _ rest: String = "") throws -> (ApprovalBoard?, [String]) {
        let decoded = try decode(#"{"t":"approvals.state","items":[\#(items)]\#(rest)}"#)
        guard case .approvals(let board)? = decoded.message else { return (nil, decoded.malformed) }
        return (board, decoded.malformed)
    }

    @Test func readsAnApproval() throws {
        let item = try #require(try board(Self.approval).0?.items.first)
        #expect(item.timeLeft == 60)
        #expect(item.approval.risk == .low)
        #expect(item.approval.fields == [.init(name: "command", value: #"ls "a/b""#)])
        #expect(item.approval.canAllow)
        #expect(item.approval.scopes == [.once])
    }

    @Test func whatIsUnclearIsNeverAllowed() throws {
        let risky = try board(Self.approval.replacingOccurrences(of: #""risk":"low""#, with: #""risk":"tiny""#)).0
        #expect(risky?.items.first?.approval.risk == .high)
        let cut = try board(Self.approval.replacingOccurrences(of: #""complete":true"#, with: #""complete":false"#)).0
        #expect(cut?.items.first?.approval.canAllow == false)
        let unsigned = try board(Self.approval.replacingOccurrences(of: #""digest":"d1""#, with: #""digest":"""#)).0
        #expect(unsigned?.items.first?.approval.canAllow == false)
        // No limit is `null`. Nothing at all is a mistake.
        let unlimited = try #require(try board(Self.approval.replacingOccurrences(of: "60000", with: "null")).0?.items.first)
        #expect(unlimited.timeLeft == nil)
        #expect(try board(Self.approval.replacingOccurrences(of: "60000", with: "0")).0?.items.first?.timeLeft == 0)
    }

    @Test func aYesLastsUnlessThePCSaysNo() throws {
        for (value, lasts) in [("false", false), ("true", true), ("null", true), ("0", true), (#""false""#, true)] {
            let item = String(Self.approval.dropLast()) + #","lasting":\#(value)}"#
            guard case .approvals(let board)? = try decode(#"{"t":"approvals.state","items":[\#(item)],"more":0,"closed":[]}"#).message else {
                Issue.record("not a board")
                continue
            }
            #expect(board.items.first?.approval.isLasting == lasts, "\(value)")
        }
    }

    @Test func aWarningThatNamesAFolderArrivesWhole() throws {
        let path = #"D:\Entwürfe 2027\Neue Ablage (Kopie)\Quartal 3"#
        let item = String(Self.approval.dropLast()) + #","warning":"Opens D:\\Entw\u00fcrfe 2027\\Neue Ablage (Kopie)\\Quartal 3 until Apex restarts."}"#
        guard case .approvals(let board)? = try decode(#"{"t":"approvals.state","items":[\#(item)],"more":0,"closed":[]}"#).message else {
            Issue.record("not a board")
            return
        }
        let approval = try #require(board.items.first?.approval)
        #expect(approval.warning == "Opens \(path) until Apex restarts.")
        #expect(approval.hasWarning)
    }

    @Test func aWarningIsReadFromItsOwnPlaceOnly() throws {
        for (more, warning, counts) in [
            (#","warning":"Outside the folder""#, "Outside the folder", true), (#","warning":"""#, nil, false), ("", nil, true),
            (#","warning":null"#, nil, true), (#","warning":0"#, nil, true),
        ] as [(String, String?, Bool)] {
            let item = String(Self.approval.dropLast()) + more + "}"
            guard case .approvals(let board)? = try decode(#"{"t":"approvals.state","items":[\#(item)],"more":0,"closed":[]}"#).message else {
                Issue.record("not a board")
                continue
            }
            let approval = try #require(board.items.first?.approval)
            #expect(approval.warning == warning)
            #expect(approval.hasWarning == counts, "\(more)")
        }
        // A field may have the same name. It is part of the input, not a warning.
        let named = #"{"id":"p1","toolName":"T","title":"T","effect":"E","risk":"low","fields":[{"name":"warning","value":"x"}],"complete":true,"desktopOnly":false,"warning":"","digest":"d","ttlMs":null}"#
        guard case .approvals(let board)? = try decode(#"{"t":"approvals.state","items":[\#(named)],"more":0,"closed":[]}"#).message else {
            Issue.record("not a board")
            return
        }
        #expect(board.items.first?.approval.hasWarning == false)
        #expect(board.items.first?.approval.fields.map(\.name) == ["warning"])
    }

    @Test(arguments: ["id", "toolName", "title", "effect", "fields", "complete", "desktopOnly", "digest", "ttlMs"])
    func anUnreadableApprovalStillCounts(_ key: String) throws {
        guard case .object(var item) = try JSONValue(parsing: Self.approval) else { return }
        item[key] = nil
        let (board, malformed) = try board("\(Self.approval),\(JSONValue.object(item).text)", #","more":2"#)
        #expect(board?.items.count == 1)
        #expect(board?.more == 3)
        #expect(malformed == ["approvals.state.items[].\(key)"])
    }

    /// Provisional: the desktop has not named these yet. Its names go in `ScopeNames`.
    @Test func widerScopesOnlyWhenOffered() throws {
        let text = Self.approval.replacingOccurrences(of: #""ttlMs""#, with: #""scopes":["never","always","forever"],"ttlMs""#)
        #expect(try board(text).0?.items.first?.approval.scopes == [.once, .always, .never])
    }

    // MARK: Questions

    private func question(_ text: String) throws -> Question? {
        guard case .question(let question)? = try decode(#"{"t":"ask.request","sessionId":"c1","ask":\#(text)}"#).message else { return nil }
        return question
    }

    private func marks(_ json: String) throws -> [Question.Effect?]? {
        try question(#"{"id":"q","kind":"choice","options":["Stay","Edit","Trust"]\#(json)}"#)?.marks
    }

    @Test func readsWhatAnOptionLeadsTo() throws {
        let worst = Question.Effect(rank: nil, loosens: true)
        #expect(try marks(#","optionMarks":[null,{"mode":"edit","rank":0,"loosens":true},{"loosens":true}]"#) == [nil, Question.Effect(rank: 0, loosens: true), worst])
        #expect(try marks(#","optionMarks":[{"mode":"plan","rank":2},{"loosens":false},{}]"#) == [Question.Effect(rank: 2), Question.Effect(loosens: false), Question.Effect()])
        // What cannot be read is the worst.
        #expect(try marks(#","optionMarks":["x",{"loosens":"yes"},{"rank":"1","loosens":false}]"#) == [worst, worst, worst])
        for broken in ["[null]", "[]", "[null,null,null,null]", "{}", "false", "0"] {
            #expect(try marks(#","optionMarks":\#(broken)"#) == [worst, worst, worst], "\(broken)")
        }
        #expect(try marks("") == [])
        #expect(try marks(#","optionMarks":null"#) == [])
        // A mark where there are no options is one on the whole question.
        #expect(try question(#"{"id":"q","kind":"ask","optionMarks":[null]}"#)?.marks == [worst])
        // An option is a text and nothing else.
        #expect(try question(#"{"id":"q","kind":"choice","options":["a",{"label":"b"}]}"#) == nil)
    }

    @Test func aQuestionHasItsDigestBesideIt() throws {
        let json = #"{"t":"ask.request","sessionId":"c1","digest":"d1","ask":{"id":"q","kind":"confirm","digest":"inside","ttlMs":0}}"#
        guard case .question(let asked)? = try decode(json).message else {
            Issue.record("not a question")
            return
        }
        #expect(asked.digest == "d1")
        #expect(asked.lifetime == 0)
    }

    @Test func readsEveryQuestion() throws {
        #expect(try question(#"{"id":"q","kind":"confirm","confirmLabel":"Go","cancelLabel":"No"}"#)?.shape == .confirm(yes: "Go", no: "No"))
        #expect(try question(#"{"id":"q","kind":"choice","options":["a","b"],"recommended":"b","multi":true,"allowOther":false}"#)?.shape
            == .choice(options: ["a", "b"], recommended: "b", several: true, allowsOther: false))
        #expect(try question(#"{"id":"q","kind":"ask","placeholder":"Name"}"#)?.shape == .text(placeholder: "Name"))
        #expect(try question(#"{"id":"q","kind":"form","questions":[{"id":"f1","label":"Name","type":"text","required":true},{"id":"f2","label":"Ok","type":"confirm"},{"id":"f3","label":"Pick","type":"choice","options":["x"]}]}"#)?.shape == .form([
            FormField(id: "f1", label: "Name", kind: .text(placeholder: nil), isRequired: true),
            FormField(id: "f2", label: "Ok", kind: .confirm, isRequired: false),
            FormField(id: "f3", label: "Pick", kind: .choice(["x"]), isRequired: false),
        ]))
        // Half a form cannot be answered.
        #expect(try question(#"{"id":"q","kind":"form","questions":[{"id":"f1","type":"text"},{"id":"f2","type":"dance"}]}"#) == nil)
        let diff = try #require(try question(#"{"id":"q","kind":"diff","path":"a.txt","before":"1","after":"2"}"#))
        #expect(diff.shape == .change(TextChange(path: "a.txt", old: "1", new: "2")))
        #expect(!diff.canAnswerHere)
        #expect(try question(#"{"id":"q","kind":"puzzle"}"#)?.canAnswerHere == false)
    }

    @Test func readsAnEditOutOfAToolsInput() {
        #expect(TextChange.changes(in: #"{"file_path":"a","old_string":"1","new_string":""}"#) == [TextChange(path: "a", old: "1", new: "")])
        #expect(TextChange.changes(in: #"{"path":"a","edits":[{"old_text":"1","new_text":"2"},{"new_text":"3"}]}"#).count == 2)
        #expect(TextChange.changes(in: #"{"file_path":"a","content":"all"}"#) == [TextChange(path: "a", old: "", new: "all")])
        #expect(TextChange.changes(in: #"{"command":"ls"}"#) == [])
        #expect(TextChange.changes(in: "plain words") == [])
    }

    /// The PC names every account in its list. An older one does not, and that is no error.
    @Test func accountsCarryTheirName() throws {
        let text = #"{"t":"providers.state","providers":[{"id":"claude","label":"Claude","signedIn":true,"accounts":[{"id":"a","label":"Work","active":true},{"id":"b"}]}]}"#
        guard case .providers(_, let providers, _)? = try decode(text).message else {
            Issue.record("not the providers")
            return
        }
        #expect(providers.first?.accounts.map(\.label) == ["Work", nil])
        #expect(providers.first?.accounts.map(\.isActive) == [true, false])
    }

    @Test func foldersKeepTheirPaths() throws {
        let text = #"{"t":"files.list.result","id":"m","ok":true,"path":"D:\\work","parent":"D:\\","entries":[{"kind":"dir","name":"app"},{"kind":"file","name":"a.txt"}]}"#
        guard case .folder(_, let listing?, nil)? = try decode(text).message else {
            Issue.record("not a folder")
            return
        }
        #expect(listing.folders.map(\.path) == [#"D:\work\app"#])
        #expect(listing.parent == #"D:\"#)
    }
}
