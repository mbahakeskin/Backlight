import CoreGraphics
import Foundation

/// A page in full screen on the first screen, another app coming in front (PageFullScreen.staysBeside).
func testScreens() {
    let one = CGRect(x: 0, y: 0, width: 1600, height: 1000), two = CGRect(x: 1600, y: 0, width: 1600, height: 1000)
    func window(_ app: Int, _ frame: CGRect, layer: Int = 0) -> [String: Any] {
        [kCGWindowOwnerPID as String: NSNumber(value: app), kCGWindowLayer as String: NSNumber(value: layer),
         kCGWindowBounds as String: frame.dictionaryRepresentation as NSDictionary]
    }
    func elsewhere(_ windows: [[String: Any]], pointer: CGPoint = CGPoint(x: 1700, y: 500)) -> Bool {
        OtherScreen.isElsewhere(app: 7, windows: windows, screen: one, pointer: pointer)
    }
    let right = two.insetBy(dx: 200, dy: 100), left = one.insetBy(dx: 200, dy: 100)
    same("its window is on the other screen", elsewhere([window(1, one, layer: 26), window(7, right)]), true)
    same("on the page's screen", elsewhere([window(1, one, layer: 26), window(7, left)]), false)
    same("on both: the front one counts", elsewhere([window(7, right), window(7, left)]), true)
    same("on both, the page's in front", elsewhere([window(7, left), window(7, right)]), false)
    same("mostly on the page's screen", elsewhere([window(7, CGRect(x: 1000, y: 0, width: 800, height: 600))]), false)
    same("mostly on the other", elsewhere([window(7, CGRect(x: 1500, y: 0, width: 800, height: 600))]), true)
    same("menus and specks are no window", elsewhere([window(7, left, layer: 25), window(7, CGRect(x: 5, y: 5, width: 20, height: 20)), window(7, right)]), true)
    same("a see-through one is none", elsewhere([window(7, right).merging([kCGWindowAlpha as String: NSNumber(value: 0)]) { $1 }, window(7, left)]), false)
    same("none, the pointer on the other screen", elsewhere([window(3, left)]), true)
    same("none, the pointer on the page's", elsewhere([], pointer: CGPoint(x: 100, y: 100)), false)
}
