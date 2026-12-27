import Foundation

var failed = 0, passed = 0
func check(_ what: String, _ ok: Bool, _ got: @autoclosure () -> String = "") {
    if ok { passed += 1 } else { failed += 1; print("FAILED: \(what)  \(got())") }
}
func same<T: Equatable>(_ what: String, _ got: T, _ wanted: T) { check(what, got == wanted, "got \(got), wanted \(wanted)") }

testLists()
testWeighty()
testAddresses()
testMedia()
testScreens()

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
