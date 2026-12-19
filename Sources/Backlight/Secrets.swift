import Foundation

/// The words in a name that make it look like it holds a secret (a token, a password, a card number): what the agent is
/// not given from a page's storage, requests, console or JSON. One list, here: it was written out in five places, and the
/// two in the page's own scripts had grown a word the three in Swift lacked ("tok").
nonisolated enum Secrets {
    /// A regular expression's body, the same for NSRegularExpression and for a JavaScript regex written `/…/i`.
    static let words = "pass(word|wd)?|pwd|secret|token|otp|cvv|cvc|card.?num|credential|authoriz|api.?key|session|jwt|ssn|private|(^|[^a-z])tok([^a-z]|$)"
}
