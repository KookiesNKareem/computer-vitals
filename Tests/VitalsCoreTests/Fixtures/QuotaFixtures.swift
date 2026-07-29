import Foundation

/// Quota tool output shapes, as checked-in fixtures.
///
/// These mirror the real tool's schema exactly - field names, nesting, the two
/// different `resetsAt` formats, optional `windowSeconds` and `credits` - but every
/// value is synthetic. The captain's actual quota percentages, reset times, plan
/// names, and account state are deliberately not committed to this repository: the
/// schema is what the parser needs pinned, and the readings are private.
enum QuotaFixtures {
    /// The healthy two-provider shape. Note the deliberate asymmetry, which is real:
    /// one provider stamps `resetsAt` with a `+00:00` offset and six fractional
    /// digits, the other with `Z` and three.
    static let healthy = """
        {
          "generatedAt": "2027-01-15T10:00:00.000Z",
          "schemaVersion": 2,
          "providers": [
            {
              "provider": "claude",
              "label": "Claude",
              "source": "oauth",
              "plan": "testplan",
              "windows": [
                {
                  "id": "five_hour",
                  "label": "session",
                  "kind": "session",
                  "percentUsed": 40,
                  "resetsAt": "2027-01-15T12:07:00.123456+00:00",
                  "percentRemaining": 60
                },
                {
                  "id": "seven_day",
                  "label": "week",
                  "kind": "weekly",
                  "percentUsed": 70,
                  "resetsAt": "2027-01-17T02:00:00.654321+00:00",
                  "percentRemaining": 30
                },
                {
                  "id": "model:example",
                  "label": "Example week",
                  "kind": "model",
                  "percentUsed": 55,
                  "resetsAt": "2027-01-17T02:00:00.000000+00:00",
                  "percentRemaining": 45
                }
              ],
              "state": {
                "status": "fresh",
                "stale": false,
                "refreshedAt": "2027-01-15T10:00:00.000Z",
                "sourcesTried": ["oauth-file", "oauth"]
              }
            },
            {
              "provider": "codex",
              "label": "Codex",
              "source": "cli-rpc",
              "plan": "testplan",
              "windows": [
                {
                  "id": "weekly",
                  "label": "week",
                  "kind": "weekly",
                  "percentUsed": 35,
                  "resetsAt": "2027-01-21T13:00:00.000Z",
                  "windowSeconds": 604800,
                  "percentRemaining": 65
                },
                {
                  "id": "model:example:7d",
                  "label": "Example model week",
                  "kind": "model",
                  "percentUsed": 0,
                  "resetsAt": "2027-01-21T13:00:00.000Z",
                  "windowSeconds": 604800,
                  "percentRemaining": 100
                }
              ],
              "credits": {
                "remaining": 0,
                "unlimited": false,
                "unit": "credits"
              },
              "state": {
                "status": "fresh",
                "stale": false,
                "refreshedAt": "2027-01-15T10:00:00.000Z",
                "sourcesTried": ["oauth", "cli-rpc"]
              }
            }
          ]
        }
        """

    /// A window that carries no reset time at all, which the product must render as a
    /// percentage rather than inventing a countdown.
    static let windowWithoutResetTime = """
        {
          "schemaVersion": 2,
          "providers": [
            {
              "provider": "claude",
              "label": "Claude",
              "windows": [
                { "id": "credits_pool", "label": "credits", "percentRemaining": 82 }
              ],
              "state": { "status": "fresh", "stale": false }
            }
          ]
        }
        """

    /// A provider whose local auth source is gone. Not an error state, and never a
    /// gauge reading zero.
    static let signedOut = """
        {
          "schemaVersion": 2,
          "providers": [
            {
              "provider": "claude",
              "label": "Claude",
              "windows": [],
              "state": {
                "status": "auth_required",
                "stale": false,
                "message": "no local credential source available"
              }
            }
          ]
        }
        """

    /// The tool degrading to a cached value after being rate limited.
    static let rateLimited = """
        {
          "schemaVersion": 2,
          "providers": [
            {
              "provider": "claude",
              "label": "Claude",
              "windows": [
                {
                  "id": "seven_day",
                  "label": "week",
                  "kind": "weekly",
                  "percentRemaining": 30,
                  "resetsAt": "2027-01-17T02:00:00.000Z"
                }
              ],
              "state": {
                "status": "rate_limited",
                "stale": true,
                "message": "quota endpoint rate limited"
              }
            }
          ]
        }
        """

    /// Schema v3 two-provider shape, as emitted by quota-axi 0.1.16.
    ///
    /// Mirrors the v2 healthy fixture with the same core fields plus the v3 additive
    /// fields that Computer Vitals does not consume: `pace` on each window,
    /// `quotaSemantics` on each provider, and the new `state.reason` / `help` keys.
    /// Synthetic values only; no real quota figures, account data, or credentials.
    static let healthyV3 = """
        {
          "generatedAt": "2027-01-15T10:00:00.000Z",
          "schemaVersion": 3,
          "help": ["run quota-axi --help for usage"],
          "providers": [
            {
              "provider": "claude",
              "label": "Claude",
              "source": "oauth",
              "plan": "testplan",
              "windows": [
                {
                  "id": "five_hour",
                  "label": "session",
                  "kind": "session",
                  "percentUsed": 40,
                  "resetsAt": "2027-01-15T12:07:00.123456+00:00",
                  "percentRemaining": 60,
                  "pace": { "status": "on_pace", "timeRemainingPercent": 80.0, "elapsedPercent": 20.0 }
                },
                {
                  "id": "seven_day",
                  "label": "week",
                  "kind": "weekly",
                  "percentUsed": 70,
                  "resetsAt": "2027-01-17T02:00:00.654321+00:00",
                  "percentRemaining": 30,
                  "pace": { "status": "behind", "timeRemainingPercent": 65.0, "elapsedPercent": 35.0 }
                }
              ],
              "state": {
                "status": "fresh",
                "stale": false,
                "refreshedAt": "2027-01-15T10:00:00.000Z",
                "sourcesTried": ["oauth-file", "oauth"]
              },
              "quotaSemantics": {
                "status": "known",
                "description": "Synthetic semantics for test purposes.",
                "effectiveAvailability": [
                  { "scope": "all_models", "status": "known", "effectivePercentRemaining": 30, "boundedBy": ["seven_day"] }
                ]
              }
            },
            {
              "provider": "codex",
              "label": "Codex",
              "source": "oauth",
              "plan": "prolite",
              "windows": [
                {
                  "id": "weekly",
                  "label": "week",
                  "kind": "weekly",
                  "percentUsed": 34,
                  "resetsAt": "2027-01-21T13:00:00.000Z",
                  "windowSeconds": 604800,
                  "percentRemaining": 66,
                  "pace": {
                    "status": "ahead",
                    "timeRemainingPercent": 96.0,
                    "elapsedPercent": 4.0,
                    "burnMultiple": 8.5,
                    "projectedExhaustedAt": "2027-01-16T08:00:00.000Z",
                    "projectionConfidence": "early",
                    "projectionBasis": "cycle_average"
                  }
                }
              ],
              "credits": {
                "remaining": 0,
                "unlimited": false,
                "unit": "credits"
              },
              "state": {
                "status": "fresh",
                "stale": false,
                "refreshedAt": "2027-01-15T10:00:00.000Z",
                "sourcesTried": ["oauth"]
              }
            }
          ]
        }
        """

    /// A future schema version. The quota column names the observed number; system
    /// health must keep working.
    static let futureSchema = """
        { "schemaVersion": 4, "providers": [] }
        """

    /// A window carrying only `percentUsed`, to prove the cross-check field can stand
    /// in when the display field is missing.
    static let percentUsedOnly = """
        {
          "schemaVersion": 2,
          "providers": [
            {
              "provider": "codex",
              "label": "Codex",
              "windows": [
                { "id": "weekly", "label": "week", "kind": "weekly", "percentUsed": 25 }
              ],
              "state": { "status": "fresh", "stale": false }
            }
          ]
        }
        """

    /// A provider the app did not ask for, arriving anyway. It must not reach the
    /// screen.
    static let unrequestedProvider = """
        {
          "schemaVersion": 2,
          "providers": [
            {
              "provider": "grok",
              "label": "Grok",
              "windows": [
                { "id": "weekly", "label": "week", "kind": "weekly", "percentRemaining": 90 }
              ],
              "state": { "status": "fresh", "stale": false }
            },
            {
              "provider": "claude",
              "label": "Claude",
              "windows": [
                { "id": "weekly", "label": "week", "kind": "weekly", "percentRemaining": 50 }
              ],
              "state": { "status": "fresh", "stale": false }
            }
          ]
        }
        """

    /// An unrecognised window kind and id. The tool's own label must still render.
    static let unknownWindowKind = """
        {
          "schemaVersion": 2,
          "providers": [
            {
              "provider": "claude",
              "label": "Claude",
              "windows": [
                {
                  "id": "quarterly_burst",
                  "label": "quarterly burst",
                  "kind": "some_new_kind",
                  "percentRemaining": 12,
                  "resetsAt": "2027-04-01T00:00:00Z"
                }
              ],
              "state": { "status": "fresh", "stale": false }
            }
          ]
        }
        """

    static let malformed = "this is not json at all"

    /// Valid JSON of an entirely unexpected shape.
    static let wrongShape = """
        { "schemaVersion": 2, "providers": "not an array" }
        """

    static func data(_ json: String) -> Data { Data(json.utf8) }
}
