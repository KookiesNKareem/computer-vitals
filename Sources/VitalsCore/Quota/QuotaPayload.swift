import Foundation

/// Wire shape of `quota-axi --json`, schema versions 2 and 3.
///
/// Everything optional is optional here too. The tool's window list is treated as
/// an open list: unknown ids and kinds decode successfully and render using the
/// tool's own label, so a new window type needs no code change and cannot blank the
/// column. Schema v3 adds `pace` on windows, `quotaSemantics` and `attempts` on
/// providers, and `reason`/`remedyCommand`/`untrustedWindowIds` on state; all are
/// additive and safely ignored by the existing Decodable structs below, as is its
/// top-level `help` field.
struct QuotaPayload: Decodable {
    let schemaVersion: Int
    let generatedAt: String?
    let providers: [ProviderPayload]

    struct ProviderPayload: Decodable {
        let provider: String
        let label: String?
        let source: String?
        let plan: String?
        let windows: [WindowPayload]?
        let credits: CreditsPayload?
        let state: StatePayload?
        /// Present on some failure shapes instead of `state.message`.
        let message: String?
    }

    struct WindowPayload: Decodable {
        let id: String
        let label: String?
        let kind: String?
        let percentRemaining: Int?
        let percentUsed: Int?
        /// Absent for windows that carry no reset time at all.
        let resetsAt: String?
        let windowSeconds: Int?
    }

    struct CreditsPayload: Decodable {
        let remaining: Double?
        let unlimited: Bool?
        let unit: String?
    }

    struct StatePayload: Decodable {
        let status: String?
        let stale: Bool?
        let refreshedAt: String?
        let message: String?
        let sourcesTried: [String]?
    }
}
