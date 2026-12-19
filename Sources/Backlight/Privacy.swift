import Foundation
import WebKit

/// What a navigation tells the sites it goes to, set per page load (Tab's decidePolicyFor).
enum PrivacySignals {
    static let gpcKey = "privacy.gpc"

    /// Global Privacy Control (`Sec-GPC: 1` and `navigator.globalPrivacyControl`): "do not sell or share my data". On unless turned off.
    static var gpc: Bool { UserDefaults.standard.object(forKey: gpcKey) as? Bool ?? true }

    static func apply(to preferences: WKWebpagePreferences) {
        // Set either way: the object is the one the next navigation starts from too, so a "no" must be written as well.
        preferences.globalPrivacyControlEnabled = gpc
    }
}
