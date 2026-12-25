import XCTest
@testable import JotBloomCore

final class MediaPresenceTests: XCTestCase {
    let song = MediaIndicator(identifier:"com.netease.163music",name:"音乐",pid:1)
    let film = MediaIndicator(identifier:"com.google.Chrome",name:"浏览器",pid:2)
    let work = MediaIndicator(identifier:"local.other",name:"其他播放器",pid:3)

    func testOnlySelectsKnownAppsAndTheirUnambiguousHelpers() {
        let apps = [song,film,work]
        XCTAssertEqual(MediaPresence.match(outputs:[.init(1,nil),.init(3,nil)],apps:apps),[song])
        XCTAssertEqual(MediaPresence.match(outputs:[.init(5,"com.google.chrome.helper"),.init(2,nil)],apps:apps),[film])
        XCTAssertEqual(MediaPresence.match(outputs:[.init(3,"local.other")],apps:apps,additional:["local.other"]),[work])
        XCTAssertTrue(MediaPresence.match(outputs:[.init(9,"com.google.chromedev")],apps:apps).isEmpty)
        XCTAssertTrue(MediaPresence.match(outputs:[.init(9,"com.google.Chrome.helper")],apps:apps+[film]).isEmpty)
    }

    func testShortSoundsAndSwitchingAppsNeverRouteToTheWrongPlayer() {
        var state = MediaPresence()
        XCTAssertNil(state.sample([film], at: 0))
        XCTAssertNil(state.sample([], at: 0.45))
        XCTAssertNil(state.sample([film], at: 1))
        XCTAssertEqual(state.sample([film], at: 2), film)
        XCTAssertEqual(state.sample([], at: 2.3), film)
        XCTAssertEqual(state.sample([film], at: 3), film)
        XCTAssertNil(state.sample([song], at: 3.2))
        XCTAssertEqual(state.sample([song], at: 4.2), song)
        XCTAssertNil(state.sample([song,film], at: 4.3))
        XCTAssertNil(state.sample([song], at: 4.4))
        XCTAssertEqual(state.sample([song], at: 5.6), song)
        XCTAssertEqual(state.sample([], at: 6), song)
        XCTAssertNil(state.sample([], at: 7.8))
    }
}
