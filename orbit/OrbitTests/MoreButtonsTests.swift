import XCTest
@testable import Orbit

@MainActor
final class MoreButtonsTests: XCTestCase {
    private let extra: [RemoteCommand] = [.menu, .guide, .info] + RemoteCommand.digits

    func testTheKeypadHasEveryDigitOnce() {
        XCTAssertEqual(RemoteCommand.digits.compactMap(\.digit), [1, 2, 3, 4, 5, 6, 7, 8, 9, 0])
        XCTAssertEqual(RemoteCommand.allCases.filter { $0.digit != nil }.count, 10)
    }

    func testSamsungKeys() throws {
        XCTAssertEqual(
            try extra.map(SamsungTizenAdapter.key),
            ["KEY_MENU", "KEY_GUIDE", "KEY_INFO"] + [1, 2, 3, 4, 5, 6, 7, 8, 9, 0].map { "KEY_\($0)" }
        )
    }

    func testLGButtons() throws {
        XCTAssertEqual(
            try extra.map(LGWebOSAdapter.pointerButton),
            ["MENU", "GUIDE", "INFO", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
        )
    }

    /// Android's own numbers: 0 to 9 are 7 to 16.
    func testGoogleKeys() throws {
        XCTAssertEqual(
            try extra.map { Int(try AndroidTVAdapter.key(for: $0).rawValue) },
            [82, 172, 165, 8, 9, 10, 11, 12, 13, 14, 15, 16, 7]
        )
    }

    func testOnlyTVsWithTheKeysShowMore() {
        XCTAssertEqual(
            Set(TVPlatform.allCases.filter(\.hasMoreButtons)),
            [.samsung, .lgWebOS, .androidTV, .panasonic]
        )
        XCTAssertThrowsError(try JointSpaceV1Wire.key(.digit1))
        XCTAssertThrowsError(try VestelWire.keyCode(.menu))
        XCTAssertThrowsError(try SmartCastWire.key(.guide))
    }

    /// 123 sent late as 23 would be another channel.
    func testNumbersAreNeverSentLate() {
        var presses = HeldPresses()
        for digit in RemoteCommand.digits { XCTAssertFalse(presses.hold(digit, for: "tv", at: 10)) }
        XCTAssertEqual(presses.take(for: "tv", at: 10), [])
    }

    /// Channel 11 is two presses of the same key.
    func testTheSameNumberTwiceIsSentTwice() async {
        let queue = RemoteCommandQueue()
        var sent: [RemoteCommand] = []
        for digit in [RemoteCommand.digit1, .digit1, .digit0] {
            XCTAssertTrue(queue.enqueue(command: digit, coalescing: false) { sent.append(digit) })
        }
        await queue.waitUntilIdle()
        XCTAssertEqual(sent, [.digit1, .digit1, .digit0])
    }
}
