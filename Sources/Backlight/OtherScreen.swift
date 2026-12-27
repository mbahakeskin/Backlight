import CoreGraphics
import Foundation

/// Whether another app that came in front leaves a page's full screen alone, with two screens or more: it does when what
/// came in front is on another screen (a video on one, work on the other). On the video's own screen it would be behind it.
nonisolated enum OtherScreen {
    /// `windows`: what is on the screens, front to back, as CGWindowListCopyWindowInfo gives it. `screen` and `pointer` in
    /// the same coordinates (the first screen's top left is 0, 0).
    static func isElsewhere(app: pid_t, windows: [[String: Any]], screen: CGRect, pointer: CGPoint) -> Bool {
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  // Its helpers' specks, and windows it keeps see-through, are none of its.
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0, bounds.width > 60, bounds.height > 60 else { continue }
            let shared = bounds.intersection(screen)
            return shared.isNull || shared.width * shared.height < bounds.width * bounds.height / 2
        }
        // No window of its (the desktop was clicked, or it is still opening): where the pointer is.
        return !screen.contains(pointer)
    }
}
