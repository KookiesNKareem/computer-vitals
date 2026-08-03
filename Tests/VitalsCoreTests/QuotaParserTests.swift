import XCTest

@testable import VitalsCore

final class QuotaParserTests: XCTestCase {
    private let parser = QuotaParser()
    private let v1 = Set(QuotaProvider.v1Providers)

    func testParsesBothProvidersWithEveryWindow() throws {
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.healthy), requested: v1)

        XCTAssertEqual(snapshot.schemaVersion, 2)
        XCTAssertEqual(snapshot.providers.count, 2)

        let claude = try XCTUnwrap(snapshot.provider(.claude))
        XCTAssertEqual(claude.label, "Claude")
        XCTAssertEqual(claude.plan, "testplan")
        XCTAssertEqual(claude.source, "oauth")
        XCTAssertEqual(claude.status, .fresh)
        XCTAssertEqual(claude.windows.map(\.id), ["five_hour", "seven_day", "model:example"])
        XCTAssertEqual(claude.windows.map(\.percentRemaining), [60, 30, 45])
        XCTAssertEqual(claude.windows.map(\.kind), [.session, .weekly, .model])
        XCTAssertNil(claude.credits, "this provider reports no credit balance, so the row must not exist")

        let codex = try XCTUnwrap(snapshot.provider(.codex))
        XCTAssertEqual(codex.source, "cli-rpc")
        let credits = try XCTUnwrap(codex.credits)
        XCTAssertEqual(credits.remaining, 0)
        XCTAssertFalse(credits.isUnlimited)
        XCTAssertEqual(credits.unit, "credits")
    }

    /// The two providers really do stamp the same field differently: one uses a
    /// "+00:00" offset with six fractional digits, the other a "Z" suffix with three.
    /// Both must parse, and the same instant written either way must land on the same
    /// `Date`.
    func testBothRealTimestampFormatsParseToTheSameInstant() throws {
        let offsetForm = try XCTUnwrap(QuotaTimestamp.parse("2027-01-17T02:00:00.000000+00:00"))
        let zuluForm = try XCTUnwrap(QuotaTimestamp.parse("2027-01-17T02:00:00.000Z"))
        XCTAssertEqual(offsetForm, zuluForm)

        // And both shapes survive the full parse path, not just the timestamp helper.
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.healthy), requested: v1)
        let claudeWeek = try XCTUnwrap(snapshot.provider(.claude)?.windows.first { $0.id == "seven_day" })
        let codexWeek = try XCTUnwrap(snapshot.provider(.codex)?.windows.first { $0.id == "weekly" })
        XCTAssertNotNil(claudeWeek.resetsAt, "the +00:00 microsecond form must parse")
        XCTAssertNotNil(codexWeek.resetsAt, "the Z millisecond form must parse")

        // Sanity: they are different instants in the fixture, so neither is a stuck value.
        XCTAssertNotEqual(claudeWeek.resetsAt, codexWeek.resetsAt)
    }

    func testMicrosecondTimestampIsNotSilentlyDropped() {
        // ISO8601DateFormatter rejects more than three fractional digits outright, so
        // without the truncation path this returns nil and the countdown disappears.
        let parsed = QuotaTimestamp.parse("2027-01-15T12:07:00.123456+00:00")
        XCTAssertNotNil(parsed)

        let equivalent = QuotaTimestamp.parse("2027-01-15T12:07:00.123+00:00")
        XCTAssertEqual(parsed?.timeIntervalSince1970 ?? 0, equivalent?.timeIntervalSince1970 ?? 1, accuracy: 0.001)
    }

    func testAbsentTimestampIsAbsentRatherThanZero() {
        XCTAssertNil(QuotaTimestamp.parse(nil))
        XCTAssertNil(QuotaTimestamp.parse(""))
        XCTAssertNil(QuotaTimestamp.parse("tomorrow-ish"))
    }

    func testWindowWithoutResetTimeStillRenders() throws {
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.windowWithoutResetTime), requested: v1)
        let window = try XCTUnwrap(snapshot.provider(.claude)?.windows.first)
        XCTAssertEqual(window.percentRemaining, 82)
        XCTAssertNil(window.resetsAt)
        XCTAssertNil(
            ResetWording.text(resetsAt: window.resetsAt, now: Date()),
            "no reset time must produce no countdown, not a fabricated one"
        )
    }

    func testSignedOutProviderIsNotAnErrorAndNotZero() throws {
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.signedOut), requested: v1)
        let claude = try XCTUnwrap(snapshot.provider(.claude))
        XCTAssertEqual(claude.status, .authRequired)
        XCTAssertTrue(
            claude.windows.isEmpty,
            "a signed-out provider must render no gauge at all rather than a gauge reading zero"
        )
    }

    /// The upstream tool has already moved 2 → 3 within its short life and publishes often.
    /// Refusing a newer version outright meant one `npm publish` could blank the column
    /// until someone shipped a new signed build of this app, which is a worse failure than
    /// showing what could be read and saying so.
    func testANewerSchemaIsReadBestEffortRatherThanRefused() throws {
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.newerSchema), requested: v1)
        let claude = try XCTUnwrap(snapshot.provider(.claude))

        XCTAssertEqual(snapshot.schemaVersion, 4, "the observed version is carried, not clamped")
        XCTAssertEqual(claude.status, .fresh)
        XCTAssertEqual(claude.windows.first?.percentRemaining, 87)
        XCTAssertEqual(claude.plan, "max")
    }

    /// The tool naming a window it does not stand behind is a correctness signal, not
    /// decoration. Drawing that figure identically to a good one is the same
    /// misrepresentation the not-current marking exists to prevent.
    func testAWindowTheToolDistrustsIsCarriedAsUntrusted() throws {
        let snapshot = try parser.parse(
            QuotaFixtures.data(QuotaFixtures.mixedTrustWindows), requested: v1
        )
        let windows = try XCTUnwrap(snapshot.provider(.claude)).windows

        XCTAssertEqual(try XCTUnwrap(windows.first { $0.id == "good" }).isTrusted, true)
        XCTAssertEqual(try XCTUnwrap(windows.first { $0.id == "distrusted" }).isTrusted, false)
    }

    /// `percentUsed` has always been documented as a cross-check. This is the check: when a
    /// window's two figures cannot both be true, neither is something to decide on.
    func testAWindowWhoseOwnFiguresContradictEachOtherIsUntrusted() throws {
        let snapshot = try parser.parse(
            QuotaFixtures.data(QuotaFixtures.mixedTrustWindows), requested: v1
        )
        let windows = try XCTUnwrap(snapshot.provider(.claude)).windows
        let contradictory = try XCTUnwrap(windows.first { $0.id == "contradictory" })

        XCTAssertFalse(contradictory.isTrusted, "90% remaining and 60% used cannot both hold")
        XCTAssertEqual(
            contradictory.percentRemaining, 90,
            "the displayed figure still comes from percentRemaining; the check marks, it does not swap"
        )
    }

    /// Rounding is not disagreement. Both figures are integers the tool rounded separately,
    /// so a one-point gap must not put a warning on a healthy window.
    func testIndependentRoundingDoesNotCountAsDisagreement() {
        XCTAssertTrue(QuotaParser.figuresAgree(remaining: 87, used: 13))
        XCTAssertTrue(QuotaParser.figuresAgree(remaining: 87, used: 14), "one point is rounding")
        XCTAssertFalse(QuotaParser.figuresAgree(remaining: 90, used: 60))
        XCTAssertTrue(QuotaParser.figuresAgree(remaining: 87, used: nil), "nothing to check against")
    }

    /// A window the card cannot draw is otherwise indistinguishable from one that was never
    /// reported, which understates what is actually capped.
    func testWindowsWithNoUsablePercentageAreCountedRatherThanVanishing() throws {
        let snapshot = try parser.parse(
            QuotaFixtures.data(QuotaFixtures.mixedTrustWindows), requested: v1
        )
        let claude = try XCTUnwrap(snapshot.provider(.claude))

        XCTAssertEqual(claude.windows.count, 3, "the unreadable one is not rendered")
        XCTAssertEqual(claude.unreadableWindowCount, 1, "but it is not silently forgotten either")
    }

    /// Saying nothing is not the same as saying something unfamiliar. With figures present,
    /// "could not be read" denies a reading that plainly happened.
    func testAProviderThatSentFiguresButNoStatusIsUnattestedRatherThanFailed() throws {
        let snapshot = try parser.parse(
            QuotaFixtures.data(QuotaFixtures.windowsWithoutState), requested: v1
        )
        let claude = try XCTUnwrap(snapshot.provider(.claude))

        XCTAssertEqual(claude.status, .unattested)
        XCTAssertEqual(claude.windows.first?.percentRemaining, 87, "the figures are kept")
        XCTAssertNil(claude.status == .fresh ? claude : nil, "and are never called fresh")
    }

    /// The same silence with nothing behind it really is a failure: nothing was read.
    func testAProviderThatSentNeitherStatusNorFiguresIsAFailure() throws {
        let snapshot = try parser.parse(
            QuotaFixtures.data(QuotaFixtures.nothingWithoutState), requested: v1
        )
        XCTAssertEqual(try XCTUnwrap(snapshot.provider(.claude)).status, .failed)
    }

    /// An unrecognised status is the tool saying something we do not understand, which is
    /// different from it saying nothing, and keeps its existing failure presentation.
    func testAnUnrecognisedStatusIsStillAFailure() {
        XCTAssertEqual(QuotaProviderStatus(toolValue: "something_new", stale: false), .failed)
    }

    /// Absence is not zero. Rendering a withheld balance as "0 credits" tells the reader
    /// they are out when the tool never said so.
    func testCreditsWithNoBalanceAreAbsentRatherThanZero() throws {
        let snapshot = try parser.parse(
            QuotaFixtures.data(QuotaFixtures.creditsWithoutBalance), requested: v1
        )
        XCTAssertNil(try XCTUnwrap(snapshot.provider(.codex)).credits)
    }

    /// An unlimited balance is a real statement and needs no figure to be worth showing.
    func testUnlimitedCreditsSurviveWithoutABalance() throws {
        let payload = """
            {"schemaVersion":3,"providers":[{"provider":"codex","label":"Codex","windows":[],
            "credits":{"unlimited":true,"unit":"credits"},
            "state":{"status":"fresh","stale":false}}]}
            """
        let snapshot = try parser.parse(Data(payload.utf8), requested: v1)
        let credits = try XCTUnwrap(try XCTUnwrap(snapshot.provider(.codex)).credits)
        XCTAssertTrue(credits.isUnlimited)
    }

    /// A withheld Keychain grant and a missing credential arrive with the same status, so
    /// the reason is the only thing that tells them apart. Dropping it is what put "sign in
    /// with the Claude CLI" in front of a reader who was already signed in.
    func testWithheldKeychainAccessIsCarriedAsARemedyRatherThanLostToTheStatus() throws {
        let snapshot = try parser.parse(
            QuotaFixtures.data(QuotaFixtures.keychainAccessRequired), requested: v1
        )
        let claude = try XCTUnwrap(snapshot.provider(.claude))

        XCTAssertEqual(claude.status, .authRequired, "the tool's own status is unchanged")
        XCTAssertEqual(
            claude.remedy, .keychainAccessRequired(command: "quota-axi --allow-keychain-prompt")
        )
    }

    /// The remedy set is closed. A reason this build has not designed a sentence for must
    /// not reach the window, and a reason with no command is not something to act on.
    func testAnUnrecognisedOrUncommandedReasonEarnsNoRemedy() {
        XCTAssertNil(QuotaRemedy(reason: "some_future_reason", command: "do-something"))
        XCTAssertNil(QuotaRemedy(reason: "keychain_access_required", command: nil))
        XCTAssertNil(QuotaRemedy(reason: "keychain_access_required", command: ""))
        XCTAssertNil(QuotaRemedy(reason: nil, command: "quota-axi --allow-keychain-prompt"))
    }

    /// Being genuinely signed out carries no remedy, so the card keeps the sign-in wording.
    func testASignedOutProviderCarriesNoRemedy() throws {
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.signedOut), requested: v1)
        XCTAssertNil(try XCTUnwrap(snapshot.provider(.claude)).remedy)
    }

    func testRateLimitedProviderKeepsItsCachedWindow() throws {
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.rateLimited), requested: v1)
        let claude = try XCTUnwrap(snapshot.provider(.claude))
        XCTAssertEqual(claude.status, .rateLimited)
        XCTAssertEqual(claude.windows.first?.percentRemaining, 30)
        XCTAssertEqual(claude.message, "quota endpoint rate limited")
    }

    func testSchemaV3DecodesTheSameCoreFieldsAsV2() throws {
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.healthyV3), requested: v1)

        XCTAssertEqual(snapshot.schemaVersion, 3)
        XCTAssertEqual(snapshot.providers.count, 2)

        let claude = try XCTUnwrap(snapshot.provider(.claude))
        XCTAssertEqual(claude.label, "Claude")
        XCTAssertEqual(claude.source, "oauth")
        XCTAssertEqual(claude.status, .fresh)
        XCTAssertEqual(claude.windows.map(\.id), ["five_hour", "seven_day"])
        XCTAssertEqual(claude.windows.map(\.percentRemaining), [60, 30])

        let codex = try XCTUnwrap(snapshot.provider(.codex))
        XCTAssertEqual(codex.source, "oauth")
        XCTAssertEqual(codex.status, .fresh)
        XCTAssertEqual(codex.windows.first?.percentRemaining, 66)
        let credits = try XCTUnwrap(codex.credits)
        XCTAssertEqual(credits.remaining, 0)
        XCTAssertFalse(credits.isUnlimited)
    }

    func testSchemaV3AdditiveFieldsAreIgnoredWithoutChangingSemantics() throws {
        // The fixture carries v3's pace, quotaSemantics, and top-level help fields.
        // None may alter a value Computer Vitals already computes or be silently
        // promoted to the display.
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.healthyV3), requested: v1)
        let codex = try XCTUnwrap(snapshot.provider(.codex))

        // The headline window is the weekly one, same as in v2.
        XCTAssertEqual(codex.headlineWindow?.id, "weekly")
        XCTAssertEqual(codex.headlineWindow?.percentRemaining, 66)

        // No extra windows appeared from the new quotaSemantics or help fields.
        XCTAssertEqual(codex.windows.count, 1)
    }

    func testSchemaV2RemainsSupported() throws {
        // Ensure that accepting v3 did not break v2 acceptance.
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.healthy), requested: v1)
        XCTAssertEqual(snapshot.schemaVersion, 2)
        XCTAssertEqual(snapshot.providers.count, 2)
    }

    func testUnsupportedSchemaIsNamedRatherThanGuessedAt() {
        do {
            _ = try parser.parse(QuotaFixtures.data(QuotaFixtures.olderSchema), requested: v1)
            XCTFail("a schema version this build cannot decode must not parse")
        } catch let error as QuotaParseError {
            XCTAssertEqual(error, .unsupportedSchema(observed: 1))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testMalformedOutputIsRejected() {
        for fixture in [QuotaFixtures.malformed, QuotaFixtures.wrongShape] {
            XCTAssertThrowsError(try parser.parse(QuotaFixtures.data(fixture), requested: v1)) { error in
                guard case .malformed = error as? QuotaParseError else {
                    return XCTFail("expected a malformed-output error, got \(error)")
                }
            }
        }
    }

    func testPercentUsedStandsInWhenPercentRemainingIsMissing() throws {
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.percentUsedOnly), requested: v1)
        XCTAssertEqual(snapshot.provider(.codex)?.windows.first?.percentRemaining, 75)
    }

    /// Provider identity comes from the tool's own field and is filtered against what
    /// was actually requested, so a disabled provider cannot reach the screen even if
    /// the tool volunteers it.
    func testDisabledProviderIsDroppedEvenWhenReturned() throws {
        let snapshot = try parser.parse(
            QuotaFixtures.data(QuotaFixtures.unrequestedProvider), requested: [.claude]
        )
        XCTAssertEqual(snapshot.providers.map(\.provider), [.claude])
        XCTAssertNil(snapshot.provider(.grok))
    }

    /// The window list is an open list: an id and kind this build has never seen must
    /// render using the tool's own label rather than blanking the column.
    func testUnknownWindowKindStillRendersWithToolLabel() throws {
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.unknownWindowKind), requested: v1)
        let window = try XCTUnwrap(snapshot.provider(.claude)?.windows.first)
        XCTAssertEqual(window.kind, .other)
        XCTAssertEqual(window.label, "quarterly burst")
        XCTAssertEqual(window.percentRemaining, 12)
    }

    func testPercentagesAreClampedToARenderableRange() throws {
        let json = """
            {
              "schemaVersion": 2,
              "providers": [{
                "provider": "claude",
                "windows": [
                  { "id": "a", "percentRemaining": 140 },
                  { "id": "b", "percentRemaining": -20 }
                ],
                "state": { "status": "fresh", "stale": false }
              }]
            }
            """
        let snapshot = try parser.parse(QuotaFixtures.data(json), requested: v1)
        XCTAssertEqual(snapshot.provider(.claude)?.windows.map(\.percentRemaining), [100, 0])
    }

    func testHeadlineWindowPrefersTheWeeklyCap() throws {
        let snapshot = try parser.parse(QuotaFixtures.data(QuotaFixtures.healthy), requested: v1)
        XCTAssertEqual(snapshot.provider(.claude)?.headlineWindow?.id, "seven_day")
    }

    /// Grok and Kimi may appear in Settings as future choices, but v1 must never
    /// consider them shippable.
    func testFutureProvidersAreNotShippedInV1() {
        XCTAssertEqual(QuotaProvider.v1Providers, [.claude, .codex])
        XCTAssertEqual(QuotaProvider.futureProviders, [.grok, .kimi])
        for provider in QuotaProvider.futureProviders {
            XCTAssertFalse(provider.isAvailableInV1)
        }
    }
}
