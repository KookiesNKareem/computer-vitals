import VitalsCore
import XCTest

@testable import VitalsUI

/// What one provider's own reported status says on its card.
///
/// The load-bearing rule: a run can exit zero while a single provider reports stale,
/// rate-limited, or failed. The module stays fresh - correctly, because the other
/// provider's reading is live - so the card itself has to say that its numbers are not
/// current. Without that, a reading the tool refuses to vouch for is rendered in exactly
/// the same treatment as a live one.
final class ProviderStatusNoteTests: XCTestCase {

    private func note(
        _ status: QuotaProviderStatus,
        hasReading: Bool = true
    ) -> ProviderStatusNote? {
        ProviderStatusNote.resolve(status: status, label: "Claude", hasReading: hasReading)
    }

    /// A live reading earns no line at all. There are no "OK" chips in this product.
    func testAFreshProviderSaysNothing() {
        XCTAssertNil(note(.fresh))
        XCTAssertNil(note(.fresh, hasReading: false))
    }

    func testEveryNonFreshStatusIsNamedRatherThanRenderedSilently() throws {
        for status: QuotaProviderStatus in [.stale, .rateLimited, .authRequired, .failed] {
            let resolved = try XCTUnwrap(note(status), "\(status) must not render without a word")
            XCTAssertFalse(resolved.text.isEmpty)
            XCTAssertFalse(resolved.spoken.isEmpty, "\(status): the status must be spoken too")
        }
    }

    /// The closing sentence follows what is actually on screen - the same rule the column's
    /// module-level note obeys.
    func testTheClosingSentenceFollowsWhetherThereIsAReadingBehindIt() throws {
        let retained = try XCTUnwrap(note(.rateLimited))
        XCTAssertTrue(retained.text.contains("Claude is rate limiting."), retained.text)
        XCTAssertTrue(retained.text.contains("Showing its previous reading."), retained.text)

        let empty = try XCTUnwrap(note(.rateLimited, hasReading: false))
        XCTAssertFalse(
            empty.text.contains("previous reading"),
            "there is no previous reading to show: \(empty.text)"
        )
    }

    func testASignedOutProviderNamesWhereToSignInAndIsNotAFault() throws {
        let resolved = try XCTUnwrap(note(.authRequired, hasReading: false))
        XCTAssertTrue(resolved.text.contains("Claude CLI"), resolved.text)
        XCTAssertEqual(resolved.severity, .notable)
        XCTAssertEqual(resolved.spoken, "not signed in")
    }

    /// A stale or rate-limited provider is amber, because a reading presented as live when
    /// it is not is the one failure this product cannot have.
    func testANonCurrentReadingIsAWarningRatherThanQuiet() throws {
        XCTAssertEqual(try XCTUnwrap(note(.stale)).severity, .warning)
        XCTAssertEqual(try XCTUnwrap(note(.rateLimited)).severity, .warning)
        XCTAssertEqual(try XCTUnwrap(note(.failed)).severity, .warning)
    }

    func testTheProvidersOwnLabelIsUsedRatherThanAGenericName() throws {
        let resolved = try XCTUnwrap(
            ProviderStatusNote.resolve(status: .failed, label: "Codex", hasReading: false)
        )
        XCTAssertTrue(resolved.text.contains("Codex"), resolved.text)
    }
}
