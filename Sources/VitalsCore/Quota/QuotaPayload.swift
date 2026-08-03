import Foundation

/// Wire shape of `quota-axi --json`, schema versions 2 and 3.
///
/// Everything optional is optional here too. The tool's window list is treated as
/// an open list: unknown ids and kinds decode successfully and render using the
/// tool's own label, so a new window type needs no code change and cannot blank the
/// column.
///
/// Schema v3's `reason` and `remedyCommand` are decoded rather than ignored. They are
/// the only place the tool says what would actually fix a provider it could not read,
/// and discarding them is what left a signed-in user being told to sign in again: a
/// withheld Keychain grant arrives as `status: auth_required`, which is
/// indistinguishable from a missing credential without the reason beside it.
/// Its `pace`, `quotaSemantics`, `attempts`, and top-level `help` remain ignored.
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
        /// Why the provider could not be read, as a stable token rather than prose.
        let reason: String?
        /// The command that resolves `reason`. Shown only for reasons this build
        /// recognises - see `QuotaRemedy`.
        let remedyCommand: String?
        /// Windows the tool reported but does not stand behind. Decoded rather than
        /// ignored: it is the tool volunteering that a specific figure is unreliable, and
        /// drawing it identically to a good one is exactly the misrepresentation the
        /// not-current marking exists to prevent.
        let untrustedWindowIds: [String]?
    }
}
