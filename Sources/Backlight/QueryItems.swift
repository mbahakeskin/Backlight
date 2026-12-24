import Foundation

// A query written so that a server reads what was meant. URLComponents leaves a "+" as it is (it may stand in a query),
// and servers read a "+" there as a space: a search for "c++" arrived as "c".
nonisolated extension URLComponents {
    /// The query made of these, a "+" in a value written %2B.
    mutating func ask(_ items: [URLQueryItem]) {
        queryItems = items
        percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }

    /// Takes the parameters `unwanted` says off, by name, and leaves the others letter for letter as they were (a signed
    /// address is only good as it was signed). How many that took off.
    @discardableResult
    mutating func drop(_ unwanted: (_ name: String) -> Bool) -> Int {
        guard let items = percentEncodedQueryItems else { return 0 }
        let kept = items.filter { !unwanted(($0.name.removingPercentEncoding ?? $0.name).lowercased()) }
        guard kept.count < items.count else { return 0 }
        percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return items.count - kept.count
    }
}
