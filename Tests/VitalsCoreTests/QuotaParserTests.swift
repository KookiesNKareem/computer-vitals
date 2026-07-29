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
        // v3 adds pace on windows, quotaSemantics and attempts on providers, and a
        // top-level help array. None of these must alter any value Computer Vitals
        // already computes, and no new field must be silently promoted to the display.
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
            _ = try parser.parse(QuotaFixtures.data(QuotaFixtures.futureSchema), requested: v1)
            XCTFail("a schema version this build does not understand must not parse")
        } catch let error as QuotaParseError {
            XCTAssertEqual(error, .unsupportedSchema(observed: 4))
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
