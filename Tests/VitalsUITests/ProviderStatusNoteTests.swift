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
        for status: QuotaProviderStatus in [.stale, .rateLimited, .authRequired, .failed, .unattested] {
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

    /// A newer tool is read rather than refused, so the figures are on screen - but the app
    /// cannot claim it understood everything the newer version said, and the line says so
    /// without implying the numbers shown are wrong.
    func testANewerSchemaIsNamedBesideTheFiguresRatherThanBlankingThem() throws {
        let snapshot = QuotaSnapshot(providers: [], schemaVersion: 4, generatedAt: nil)
        let state = QuotaColumnState.resolve(
            module: Module(value: snapshot, sampledAt: Date(), status: .fresh),
            providers: [
                ProviderQuota(
                    provider: .claude,
                    label: "Claude",
                    source: nil,
                    plan: nil,
                    windows: [],
                    credits: nil,
                    status: .fresh,
                    refreshedAt: nil,
                    message: nil
                )
            ],
            hasEnabledProviders: true
        )
        guard case let .cards(note) = state, let note else {
            return XCTFail("expected cards carrying the newer-schema line, got \(state)")
        }
        XCTAssertTrue(note.contains("version 4"), note)
        XCTAssertFalse(
            note.contains("could not be read"),
            "the reading succeeded; only its completeness is uncertain: \(note)"
        )
    }

    /// The distinction the whole sign-in path turns on. A credential that is present but
    /// unreadable is not a signed-out credential, and the two need opposite actions: one
    /// needs a Keychain grant, the other needs a sign-in. Told to sign in, a reader whose
    /// grant is missing goes and fixes something that was never broken.
    func testAWithheldKeychainGrantNamesTheGrantRatherThanSendingTheReaderToSignInAgain() throws {
        let resolved = try XCTUnwrap(
            ProviderStatusNote.resolve(
                status: .authRequired,
                label: "Claude",
                hasReading: false,
                remedy: .keychainAccessRequired(command: "quota-axi --allow-keychain-prompt")
            )
        )

        XCTAssertTrue(resolved.text.contains("quota-axi --allow-keychain-prompt"), resolved.text)
        XCTAssertTrue(resolved.text.contains("Keychain"), resolved.text)
        XCTAssertTrue(
            resolved.text.contains("signed in"),
            "the reader has to be told they are already signed in: \(resolved.text)"
        )
        XCTAssertFalse(
            resolved.text.contains("Sign in with"),
            "sending them to sign in again is the defect this fixes: \(resolved.text)"
        )
        XCTAssertEqual(resolved.severity, .notable, "a missing grant is a state, not a fault")
    }

    func testASignedOutProviderNamesWhereToSignInAndIsNotAFault() throws {
        let resolved = try XCTUnwrap(note(.authRequired, hasReading: false))
        XCTAssertTrue(resolved.text.contains("Claude CLI"), resolved.text)
        XCTAssertEqual(resolved.severity, .notable)
        XCTAssertEqual(resolved.spoken, "not signed in")
    }

    func testASignedOutModuleNoteUsesTheSignInSymbol() throws {
        let providerNote = try XCTUnwrap(note(.authRequired, hasReading: false))
        let moduleStyle = QuotaModuleNoteStyle.resolve(.signedOut)

        XCTAssertEqual(moduleStyle.symbol, providerNote.symbol)
        XCTAssertEqual(moduleStyle.severity, .notable)
    }

    /// The module-level state, end to end. A tool that cannot authenticate returns no cards
    /// at all, so this line is the only thing in the panel and it has to carry the route out.
    func testASignedOutModuleWithNoCardsNamesTheRouteOut() {
        let state = QuotaColumnState.resolve(
            module: Module<QuotaSnapshot>(status: .signedOut),
            providers: [],
            hasEnabledProviders: true
        )
        guard case let .noReadingYet(note) = state else {
            return XCTFail("expected the signed-out line, got \(state)")
        }
        XCTAssertTrue(note.contains("signed in"), note)
        XCTAssertTrue(note.contains("CLI"), note)
        XCTAssertFalse(
            note.contains("previous reading"),
            "there is no previous reading to show: \(note)"
        )
        XCTAssertFalse(
            note.contains("did not complete"),
            "signing in is the route out, not a fault to report: \(note)"
        )
    }

    /// Signing out of a tool that has already answered once leaves the previous figures on
    /// screen, so the line has to say they are the previous ones - the same rule every other
    /// retained state follows.
    func testASignedOutModuleHoldingAReadingSaysWhatIsBehindTheLine() {
        let snapshot = QuotaSnapshot(providers: [], schemaVersion: 2, generatedAt: nil)
        let state = QuotaColumnState.resolve(
            module: Module(value: snapshot, sampledAt: Date(), status: .signedOut),
            providers: [
                ProviderQuota(
                    provider: .claude,
                    label: "Claude",
                    source: nil,
                    plan: nil,
                    windows: [],
                    credits: nil,
                    status: .fresh,
                    refreshedAt: nil,
                    message: nil
                )
            ],
            hasEnabledProviders: true
        )
        guard case let .cards(note) = state, let note else {
            return XCTFail("expected cards carrying the signed-out line, got \(state)")
        }
        XCTAssertTrue(note.contains("signed in"), note)
        XCTAssertTrue(note.contains("Showing the previous reading."), note)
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

    // MARK: - What the card is allowed to draw

    private func display(
        _ status: QuotaProviderStatus,
        hasReading: Bool = true,
        moduleIsStale: Bool = false
    ) -> ProviderCardDisplay {
        ProviderCardDisplay.resolve(
            status: status, hasReading: hasReading, moduleIsStale: moduleIsStale
        )
    }

    /// The gauge and the rows are one decision. A signed-out provider whose last-known
    /// windows are still carried must not draw a ring reading 63% directly above the line
    /// saying it is signed out.
    func testASignedOutProviderDrawsNoFigureEvenWhenWindowsAreStillCarried() {
        XCTAssertFalse(display(.authRequired).showsReading)
        XCTAssertFalse(display(.authRequired, hasReading: false).showsReading)
    }

    /// The other half: a provider that did report windows shows them, whatever its status,
    /// because a retained reading marked as retained beats no reading at all.
    func testAReportedReadingIsShownForEveryOtherStatus() {
        for status: QuotaProviderStatus in [.fresh, .stale, .rateLimited, .failed, .unattested] {
            XCTAssertTrue(display(status).showsReading, "\(status)")
            XCTAssertFalse(display(status, hasReading: false).showsReading, "\(status)")
        }
    }

    /// Anything the tool will not vouch for as current is marked, and a live reading is not.
    func testOnlyANonCurrentReadingIsMarked() {
        XCTAssertFalse(display(.fresh).marksReadingNotCurrent)
        XCTAssertTrue(display(.stale).marksReadingNotCurrent)
        XCTAssertTrue(display(.rateLimited).marksReadingNotCurrent)
        XCTAssertTrue(display(.failed).marksReadingNotCurrent)

        // A stale module marks its cards even when the provider itself is happy: the whole
        // snapshot is the retained one.
        XCTAssertTrue(display(.fresh, moduleIsStale: true).marksReadingNotCurrent)
    }

    /// The marking follows the figures, not the module. A card with nothing on it but "Not
    /// signed in." is a perfectly current sentence: marking it inside a stale module would
    /// put a "not current" badge on a reading that is not there.
    func testACardWithNoFigureIsNeverMarkedNotCurrent() {
        for status: QuotaProviderStatus in [.fresh, .stale, .rateLimited, .authRequired, .failed, .unattested] {
            XCTAssertFalse(
                display(status, hasReading: false, moduleIsStale: true).marksReadingNotCurrent,
                "\(status): there is no reading on the card to mark"
            )
        }
        XCTAssertFalse(
            display(.authRequired, hasReading: true, moduleIsStale: true).marksReadingNotCurrent,
            "a signed-out provider draws no figure, so it has nothing to mark either"
        )
    }

    // MARK: - How a marked reading says so

    /// The marking is a rule, a shape, and a word - never a texture over the figures, and
    /// never a hue on its own. The rule and the badge are drawn from these three values, so
    /// a marked card cannot end up with a colour and nothing to read.
    func testTheNotCurrentMarkingCarriesAShapeAWordAndSomethingSpoken() {
        XCTAssertFalse(NotCurrentMark.symbolName.isEmpty)
        XCTAssertFalse(NotCurrentMark.label.isEmpty)
        XCTAssertFalse(NotCurrentMark.spoken.isEmpty)
    }

    /// The badge is silent to VoiceOver, so the phrase has to reach the reader through the
    /// card's own label instead. A marked card that says nothing when it is read aloud
    /// conveys its state by sight alone.
    @MainActor
    func testAMarkedCardSpeaksThatItIsNotCurrent() {
        let marked = ProviderCard(
            provider: ProviderQuota(
                provider: .codex,
                label: "Codex",
                source: nil,
                plan: "prolite",
                windows: [
                    QuotaWindow(
                        id: "w",
                        label: "week",
                        kind: .weekly,
                        percentRemaining: 68,
                        percentUsed: 32,
                        resetsAt: nil
                    )
                ],
                credits: nil,
                status: .stale,
                refreshedAt: nil,
                message: nil
            ),
            now: Date(timeIntervalSince1970: 1_780_000_000),
            isStale: false,
            isCompact: false
        )
        let spokenHeader = marked.accessibilityHeader
        XCTAssertTrue(spokenHeader.contains(NotCurrentMark.spoken), spokenHeader)
    }

    /// The same guarantee for the other marked surface. The system panel carries the state
    /// on a container, whose label is what VoiceOver announces on entering it - a value on a
    /// `.contain` element is not reliably read at all, so the phrase belongs in the label
    /// beside the panel's title.
    @MainActor
    func testAMarkedSystemPanelSpeaksThatItIsNotCurrent() {
        XCTAssertEqual(systemColumn(isStale: false).accessibilityHeader, "System")

        let spokenHeader = systemColumn(isStale: true).accessibilityHeader
        XCTAssertTrue(spokenHeader.contains("System"), spokenHeader)
        XCTAssertTrue(spokenHeader.contains(NotCurrentMark.spoken), spokenHeader)
    }

    @MainActor
    private func systemColumn(isStale: Bool) -> SystemColumn {
        SystemColumn(
            module: Module(
                value: SystemMetrics(
                    topology: CPUTopology(
                        brand: "Apple M4 Pro",
                        performanceCores: 10,
                        efficiencyCores: 4,
                        logicalCores: 14
                    ),
                    cpu: CPULoad(
                        busyPercent: 12,
                        userPercent: 8,
                        systemPercent: 4,
                        loadAverage: (one: 1.5, five: 1.2, fifteen: 1.1)
                    ),
                    memory: nil,
                    battery: nil,
                    network: nil,
                    disk: nil,
                    processes: .empty
                ),
                sampledAt: Date(timeIntervalSince1970: 1_780_000_000),
                status: isStale ? .stale(.toolFailed) : .fresh
            ),
            isCompact: false,
            criticalDisk: nil
        )
    }
}
