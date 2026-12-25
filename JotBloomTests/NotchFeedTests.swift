import XCTest
@testable import JotBloomCore

final class NotchFeedTests: XCTestCase {
    private let song = MediaIndicator(identifier: "org.music", name: "Player", pid: 1)
    func event(_ id: String, _ kind: NotchNotice.Kind = .reply) -> NotchNotice {
        NotchNotice(id: id, kind: kind, source: "AI", title: "有新回复", primary: "查看")
    }
    func testReplyCountsFromSourceDepartureAndQuickReturnCancels() {
        var f = NotchFeed()
        XCTAssertEqual(NotchFeed.delaySinceLeaving(1.25), 0.75)
        XCTAssertEqual(NotchFeed.delaySinceLeaving(100), 0)
        f.setFrontmost("work", at: 1)
        f.receive(event("a"), at: 1.25, delay: 1.75, sourceIDs: ["codex"])
        XCTAssertNil(f.signal)
        XCTAssertEqual(f.nextTick, 3)
        f.setFrontmost("codex", at: 2.6)
        f.setFrontmost("work", at: 4)
        XCTAssertTrue(f.retainedIDs.isEmpty)
        f.receive(event("a"), at: 5, sourceIDs: ["codex"])
        XCTAssertEqual(f.signal?.item?.id, "a")
        f.setFrontmost("codex", at: 5.1)
        XCTAssertNil(f.signal)
        XCTAssertEqual(f.inbox.count, 1)
        f.receive(event("front"), at: 5.7, sourceIDs: ["codex"])
        XCTAssertFalse(f.retainedIDs.contains("front"))
    }
    func testBudgetFreezesOnHoverAndLeavesGrace() {
        var f = NotchFeed()
        f.receive(event("a"), at: 4)
        f.hover(true, at: 6.7)
        XCTAssertNil(f.nextTick)
        f.advance(to: 95)
        f.hover(false, at: 95)
        XCTAssertEqual(f.nextTick ?? 0, 96.3, accuracy: 0.01)
        f.advance(to: 96.28)
        XCTAssertNotNil(f.signal)
        f.advance(to: 96.31)
        XCTAssertNil(f.signal)
        XCTAssertEqual(f.inbox.count, 1)
        f.receive(event("b"), at: 101, waiting: true)
        XCTAssertEqual(f.nextTick, 106)
    }
    func testDragThenTimerThenDecisionThenReplyThenMedia() {
        var f = NotchFeed()
        f.setPlayer(song, at: 1)
        f.receive(event("a"), at: 2)
        f.setMode(.dragging, at: 3)
        f.receive(event("b", .decision), at: 4)
        f.receive(event("c", .reminder), at: 5)
        XCTAssertNil(f.signal)
        f.setMode(.hidden, at: 6)
        XCTAssertEqual(f.signal?.item?.id, "c")
        f.advance(to: 12)
        XCTAssertEqual(f.signal?.item?.id, "b")
        f.withdraw("b", at: 14)
        XCTAssertEqual(f.signal?.item?.id, "a")
        XCTAssertEqual(f.nextTick, 16)
        f.advance(to: 16)
        XCTAssertEqual(f.signal?.playing, song)
    }
    func testOneThreadReplacesOnlyItselfAndStaleDecisionCanBeRevoked() {
        var f = NotchFeed()
        f.receive(event("a", .decision), at: 1, untilResolved: true)
        f.advance(to: 7)
        XCTAssertTrue(f.signal?.steady == true)
        f.receive(event("a"), at: 7)
        f.receive(event("b"), at: 7.2)
        XCTAssertEqual(f.signal?.count, 2)
        XCTAssertEqual(f.inbox.map(\.id), ["b","a"])
        f.withdraw("a", at: 7.3)
        XCTAssertEqual(f.signal?.item?.id, "b")
        f.advance(to: 10.3)
        XCTAssertNil(f.signal)
    }
    func testMediaNeverRestartsForMetadataOrFocus() {
        var f = NotchFeed()
        f.setPlayer(song, at: 1)
        f.setFrontmost(song.identifier, at: 2)
        XCTAssertNil(f.signal)
        f.setFrontmost("finder", at: 3)
        XCTAssertEqual(f.signal?.playing, song)
        f.hidePlayer()
        f.setPlayer(song, at: 4)
        f.setMode(.editing, at: 5)
        f.setMode(.hidden, at: 6)
        XCTAssertNil(f.signal)
        f.setPlayer(nil, at: 7)
        f.setPlayer(song, at: 8)
        XCTAssertEqual(f.signal?.playing, song)
    }
    func testNoSuddenReplayOfStaleResultsAndInboxBounded() {
        var f = NotchFeed()
        f.setMode(.editing, at: 1)
        f.receive(event("a"), at: 2)
        f.setMode(.parked, at: 4)
        XCTAssertNil(f.signal)
        f.setMode(.hidden, at: 42)
        XCTAssertNil(f.signal)
        XCTAssertEqual(f.inbox.count, 1)
        f.setMode(.suppressed, at: 45)
        for i in 1...60 { f.receive(event("a\(i)"), at: Double(50+i)) }
        f.setMode(.hidden, at: 111)
        XCTAssertEqual(f.inbox.count, 32)
        XCTAssertNil(f.signal)
    }
    func testOnlySingleExplicitWebColorAccepted() {
        XCTAssertEqual(ClipboardColor.value(" #0aF\n"), 0x00aaff)
        XCTAssertEqual(ClipboardColor.rgb(0x00aaff), "rgb(0, 170, 255)")
        XCTAssertEqual(ClipboardColor.value("#119dfa"), 0x119dfa)
        for t in ["#12", "#+10", "#ABCDEF12", "#fff #fff", "fff", "before #123", "#１２３", "#3z3"] {
            XCTAssertNil(ClipboardColor.value(t))
        }
    }
}
