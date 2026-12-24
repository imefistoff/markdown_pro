import XCTest
@testable import MarkdownProCore

final class ChatStatusTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
    private func chat(_ pid: Int, _ activity: ChatActivity?, name: String? = nil, session: String? = nil) -> Chat {
        Chat(pid: pid, sessionId: session ?? "s\(pid)", name: name ?? "Chat \(pid)", activity: activity)
    }

    // MARK: Parsing

    func testParsesTheCommandOutput() throws {
        let json = """
        [{"pid":1,"cwd":"/a/repo","kind":"interactive","startedAt":1,"sessionId":"s1","name":"Fix login","status":"busy"},
         {"pid":2,"cwd":"/a/repo","sessionId":"s2","name":"B","status":"waiting","waitingFor":"permission prompt"},
         {"pid":3,"cwd":"/a/repo","sessionId":"s3","name":"C","status":"waiting","waitingFor":"input needed"},
         {"pid":4,"cwd":"/a/repo","sessionId":"s4","name":"D","status":"waiting","waitingFor":"sandbox request"},
         {"pid":5,"cwd":"/a/repo","sessionId":"s5","status":"idle"},
         {"pid":6,"cwd":"/a/repo","sessionId":"s6","name":"  ","status":"brand-new-word"},
         {"id":"bg","cwd":"/a/repo","state":"blocked"}]
        """
        let chats = try ChatList.parse(Data(json.utf8))
        XCTAssertEqual(chats.map(\.pid), [1, 2, 3, 4, 5, 6], "an entry with no process is skipped")
        XCTAssertEqual(chats.map(\.activity), [.working, .needsPermission, .needsAnswer, .needsPermission, .idle, nil])
        XCTAssertEqual(chats[0].name, "Fix login")
        XCTAssertEqual(chats[4].name, "repo")
        XCTAssertEqual(chats[5].name, "repo")
    }

    func testBadOutputThrows() {
        XCTAssertThrowsError(try ChatList.parse(Data("error: nope".utf8)))
        XCTAssertThrowsError(try ChatList.parse(Data()))
    }

    // MARK: Scenes

    func testChatsAlreadyIdleAtStartAreNotAnnounced() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .idle)], now: t0, claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: t0, claudeInFront: false), .dozing)
        XCTAssertFalse(tracker.isActive)
    }

    func testWorkingCountsOnlyWorkingChats() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .working), chat(2, .working), chat(3, .idle)], now: t0, claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: t0, claudeInFront: false), .working(count: 2))
        XCTAssertTrue(tracker.isActive)
    }

    func testFinishedShowsForSixSeconds() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .working)], now: t0, claudeInFront: false)
        tracker.update([chat(1, .idle)], now: at(2), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(2), claudeInFront: false), .finished(title: "Chat 1"))
        XCTAssertEqual(tracker.scene(now: at(7.9), claudeInFront: false), .finished(title: "Chat 1"))
        XCTAssertEqual(tracker.scene(now: at(8), claudeInFront: false), .dozing)
    }

    func testWaitingThenIdleIsFinished() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .needsAnswer)], now: t0, claudeInFront: false)
        tracker.update([chat(1, .idle)], now: at(2), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(2), claudeInFront: false), .finished(title: "Chat 1"))
    }

    func testNeedsYouShrinksAfterSixSecondsAndStays() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .needsPermission)], now: t0, claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(5.9), claudeInFront: false),
                       .needsYou(title: "Chat 1", detail: "needs your permission"))
        tracker.update([chat(1, .needsPermission)], now: at(6), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(6), claudeInFront: false), .needsYouSmall)
        XCTAssertEqual(tracker.scene(now: at(6_000), claudeInFront: false), .needsYouSmall)
        tracker.update([chat(1, .working)], now: at(6_001), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(6_001), claudeInFront: false), .working(count: 1))
    }

    func testASecondChatNeedingYouOpensTheMessageAgain() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .needsAnswer), chat(2, .working)], now: t0, claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(10), claudeInFront: false), .needsYouSmall)
        tracker.update([chat(1, .needsAnswer), chat(2, .needsAnswer)], now: at(10), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(10), claudeInFront: false),
                       .needsYou(title: "2 chats need you", detail: "Chat 1, Chat 2"))
    }

    func testNeedsYouBeatsFinishedAndOldNewsIsDropped() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .working), chat(2, .working)], now: t0, claudeInFront: false)
        tracker.update([chat(1, .idle), chat(2, .needsAnswer)], now: at(2), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(2), claudeInFront: false),
                       .needsYou(title: "Chat 2", detail: "needs your answer"))
        var soon = tracker
        soon.update([chat(1, .idle), chat(2, .working)], now: at(20), claudeInFront: false)
        XCTAssertEqual(soon.scene(now: at(20), claudeInFront: false), .finished(title: "Chat 1"))
        tracker.update([chat(1, .idle), chat(2, .working)], now: at(63), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(63), claudeInFront: false), .working(count: 1))
    }

    func testTwoFinishingShowOneAfterTheOther() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .working), chat(2, .working)], now: t0, claudeInFront: false)
        tracker.update([chat(1, .idle), chat(2, .idle)], now: at(2), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(2), claudeInFront: false), .finished(title: "Chat 1"))
        XCTAssertEqual(tracker.scene(now: at(8), claudeInFront: false), .finished(title: "Chat 2"))
        XCTAssertEqual(tracker.scene(now: at(14), claudeInFront: false), .dozing)
    }

    func testAVanishedChatGetsNoTick() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .working)], now: t0, claudeInFront: false)
        tracker.update([], now: at(2), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(2), claudeInFront: false), .dozing)
        XCTAssertFalse(tracker.isActive)
    }

    func testAChatThatStartsAgainIsNoLongerFinished() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .working)], now: t0, claudeInFront: false)
        tracker.update([chat(1, .idle)], now: at(2), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(2), claudeInFront: false), .finished(title: "Chat 1"))
        tracker.update([chat(1, .working)], now: at(4), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(4), claudeInFront: false), .working(count: 1))
    }

    func testAnUnknownStatusKeepsTheLastKnownOne() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .working), chat(2, nil)], now: t0, claudeInFront: false)
        tracker.update([chat(1, nil), chat(2, nil)], now: at(2), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(2), claudeInFront: false), .working(count: 1))
        tracker.update([chat(1, .idle)], now: at(4), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(4), claudeInFront: false), .finished(title: "Chat 1"))
    }

    // `/clear` gives a running chat a new session id under the same process.
    func testANewSessionIdOnTheSameProcessIsTheSameChat() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .working, session: "old")], now: t0, claudeInFront: false)
        tracker.update([chat(1, .working, session: "new")], now: at(2), claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(2), claudeInFront: false), .working(count: 1))
    }

    func testClaudeInFrontSkipsFinishedAndKeepsNeedsYouSmall() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .working), chat(2, .working)], now: t0, claudeInFront: true)
        tracker.update([chat(1, .idle), chat(2, .needsAnswer)], now: at(2), claudeInFront: true)
        XCTAssertEqual(tracker.scene(now: at(2), claudeInFront: true), .needsYouSmall)
        XCTAssertEqual(tracker.scene(now: at(3), claudeInFront: false), .needsYouSmall,
                       "already seen, so leaving Claude does not reopen the message")
        tracker.update([chat(1, .idle), chat(2, .idle)], now: at(4), claudeInFront: true)
        XCTAssertEqual(tracker.scene(now: at(4), claudeInFront: false), .dozing)
    }

    func testOpeningClaudeDismissesAnOpenMessage() {
        var tracker = ChatTracker()
        tracker.update([chat(1, .needsAnswer)], now: t0, claudeInFront: false)
        XCTAssertEqual(tracker.scene(now: at(1), claudeInFront: true), .needsYouSmall)
        XCTAssertEqual(tracker.scene(now: at(2), claudeInFront: false), .needsYouSmall)
    }
}
