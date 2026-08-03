import Foundation

/// What a failing run's own words say about why it failed.
///
/// The tool's stderr is not a contract, so this matches the shapes an authentication or a
/// rate-limit failure actually takes rather than one exact phrase. A single phrase was the
/// whole classifier once, which meant "rate-limited" and "429" both escaped it and the
/// service kept re-querying a provider that had asked it to stop.
///
/// Anything matching nothing stays `unclassified` and keeps the generic tool-failure
/// presentation. That is deliberate: guessing wrong here puts a sentence on the dashboard
/// about the user's own credentials that is not true.
enum QuotaFailureKind: Equatable {
    case rateLimited
    case signedOut
    case unclassified

    /// Rate limiting is tested first. A throttled response that also mentions credentials is
    /// still a rate limit, and backing off is the response that matters.
    init(stderr: String) {
        let text = stderr.lowercased()
        if Self.rateLimitMarkers.contains(where: { Self.contains($0, in: text) }) {
            self = .rateLimited
        } else if Self.authMarkers.contains(where: { Self.contains($0, in: text) }) {
            self = .signedOut
        } else {
            self = .unclassified
        }
    }

    private static let rateLimitMarkers = [
        "rate limit", "rate-limit", "ratelimit", "too many requests", "throttled", "429",
    ]

    private static let authMarkers = [
        "auth_required", "authrequired", "unauthorized", "unauthenticated", "401",
        "not signed in", "not logged in", "sign in", "sign-in", "log in", "login",
        "no credential", "credentials not found", "missing credential",
        "token expired", "credential expired", "session expired", "expired token",
        "invalid token", "invalid credential",
    ]

    /// Whether a marker appears as a word rather than as a fragment of one.
    ///
    /// A bare substring test matches the "sign in" inside "design integrity" and the "401"
    /// inside "4012 bytes", either of which would tell the reader their credentials are the
    /// problem when they are not. So a match must start on a word boundary.
    ///
    /// It may not end on one. "rate limit" has to match "rate limited" and "rate limiting",
    /// which is how providers actually word it - the phrases here are stems. A number is not
    /// a stem, so a marker ending in a digit is the one case that must also end cleanly.
    private static func contains(_ marker: String, in text: String) -> Bool {
        let mustEndCleanly = marker.last?.isNumber ?? false
        var searchStart = text.startIndex
        while let found = text.range(of: marker, range: searchStart..<text.endIndex) {
            let precededByWord = found.lowerBound > text.startIndex
                && isWordCharacter(text[text.index(before: found.lowerBound)])
            let followedByWord = found.upperBound < text.endIndex
                && isWordCharacter(text[found.upperBound])
            if !precededByWord, !(mustEndCleanly && followedByWord) { return true }
            guard found.lowerBound < text.endIndex else { break }
            searchStart = text.index(after: found.lowerBound)
        }
        return false
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}
