import Foundation

/// One item that can't be read doesn't empty the list.
func testLists() {
    nonisolated struct Item: Codable, Equatable { var id: String; var source: String }
    func read(_ json: String) -> (items: [Item], whole: Bool) { Store.items(of: Data(json.utf8), as: Item.self) }
    let good = read(#"[{"id":"a","source":"store"},{"id":"b","source":"folder"}]"#)
    check("a sound list reads whole", good.items.count == 2 && good.whole)
    let one = read(#"[{"id":"a"},{"id":"b","source":"folder"},{"id":"c","source":"store","new":1}]"#)
    check("one item short of a field: the others stay", one.items.map(\.id) == ["b", "c"] && !one.whole, "\(one)")
    check("not a list", read(#"{"id":"a"}"#).items.isEmpty && !read(#"{"id":"a"}"#).whole)
    check("cut short", read(#"[{"id":"a","source":"st"#).items.isEmpty && !read(#"[{"id":"a","#).whole)
    check("empty", read("[]").items.isEmpty && read("[]").whole)
}
