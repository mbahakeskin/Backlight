import Foundation

/// Stand-ins for what the tested sources lean on in the app.
nonisolated enum Retired { static let now = false }

nonisolated final class CancelFlag: @unchecked Sendable { var isSet: Bool { false } }
