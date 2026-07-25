import XCTest

@testable import VitalsCore

/// Reset timing is the difference between a percentage and a decision, so every band
/// of the wording table is pinned - including the two that products usually get
/// wrong: a window with no reset time, and one that has already elapsed.
final class ResetWordingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func wording(inSeconds seconds: TimeInterval) -> String? {
        ResetWording.text(resetsAt: now.addingTimeInterval(seconds), now: now)
    }

    func testNoResetTimeProducesNoCountdown() {
        XCTAssertNil(ResetWording.text(resetsAt: nil, now: now))
        XCTAssertNil(ResetWording.accessibilityText(resetsAt: nil, now: now))
    }

    func testAlreadyElapsedNeverRendersANegativeCountdown() {
        XCTAssertEqual(wording(inSeconds: -1), "resetting now")
        XCTAssertEqual(wording(inSeconds: -86_400), "resetting now")
        XCTAssertEqual(wording(inSeconds: 0), "resetting now")
    }

    func testUnderAMinuteAvoidsASecondBySecondCountdown() {
        XCTAssertEqual(wording(inSeconds: 1), "resets in under a minute")
        XCTAssertEqual(wording(inSeconds: 59), "resets in under a minute")
    }

    func testMinutesBand() {
        XCTAssertEqual(wording(inSeconds: 60), "resets in 1m")
        XCTAssertEqual(wording(inSeconds: 42 * 60), "resets in 42m")
        XCTAssertEqual(wording(inSeconds: 59 * 60 + 59), "resets in 59m")
    }

    func testHoursAndMinutesBand() {
        XCTAssertEqual(wording(inSeconds: 3600), "resets in 1h")
        XCTAssertEqual(wording(inSeconds: 2 * 3600 + 7 * 60), "resets in 2h 7m")
        XCTAssertEqual(wording(inSeconds: 23 * 3600 + 59 * 60), "resets in 23h 59m")
    }

    func testDaysAndHoursBand() {
        XCTAssertEqual(wording(inSeconds: 24 * 3600), "resets in 1d")
        XCTAssertEqual(wording(inSeconds: 40 * 3600), "resets in 1d 16h")
        XCTAssertEqual(wording(inSeconds: 6 * 86_400 + 12 * 3600), "resets in 6d 12h")
    }

    /// Beyond a week a calendar date is easier to reason about than a countdown, so the
    /// wording switches shape rather than reporting "resets in 41d 3h".
    func testBeyondAWeekSwitchesToACalendarDate() throws {
        let text = try XCTUnwrap(wording(inSeconds: 20 * 86_400))
        XCTAssertFalse(text.contains("resets in"), "got \(text)")
        XCTAssertTrue(text.hasPrefix("resets "), "got \(text)")
    }

    func testExactlySevenDaysStaysACountdown() throws {
        let text = try XCTUnwrap(wording(inSeconds: 7 * 86_400))
        XCTAssertEqual(text, "resets in 7d")
    }

    /// VoiceOver has to speak these, and "1d 16h" does not read aloud.
    func testAccessibilityWordingIsSpoken() {
        let spoken = ResetWording.accessibilityText(resetsAt: now.addingTimeInterval(40 * 3600), now: now)
        XCTAssertEqual(spoken, "resets in 1 day 16 hours")

        XCTAssertEqual(
            ResetWording.accessibilityText(resetsAt: now.addingTimeInterval(3600 + 60), now: now),
            "resets in 1 hour 1 minute"
        )
        XCTAssertEqual(
            ResetWording.accessibilityText(resetsAt: now.addingTimeInterval(-5), now: now),
            "resetting now"
        )
    }
}
