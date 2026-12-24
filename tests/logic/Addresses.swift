import Foundation

/// A "+" in what is looked for or written to stays a "+": servers read a bare one in a query as a space.
func testAddresses() {
    let wanted = ["c++ dersi": "q=c%2B%2B%20dersi", "a&b=c": "q=a%26b%3Dc", "1+1": "q=1%2B1", "şu 100%": "q=%C5%9Fu%20100%25"]
    for engine in Engine.allCases {
        for (words, query) in wanted { check("\(engine.rawValue): \(words)", (engine.search(words)?.absoluteString ?? "").contains("?" + query), engine.search(words)?.absoluteString ?? "") }
    }
    func clean(_ text: String) -> String { LinkCleaner.clean(URL(string: text)!).url.absoluteString }
    same("what is kept is kept as it was", clean("https://a.com/?q=C%2B%2B&utm_source=x"), "https://a.com/?q=C%2B%2B")
    same("a space written as + too", clean("https://a.com/?q=a+b&sig=x%2Fy%3D&fbclid=1"), "https://a.com/?q=a+b&sig=x%2Fy%3D")
    same("nothing left, no question mark", clean("https://a.com/p?utm_source=x#h"), "https://a.com/p#h")
    same("a name that is itself encoded", clean("https://facebook.com/p?__cft__%5B0%5D=1&id=2"), "https://facebook.com/p?id=2")
    same("nothing to take off, untouched", clean("https://a.com/?q=%7Eb"), "https://a.com/?q=%7Eb")
    UserDefaults.standard.set("gmail", forKey: Webmail.key)
    let mail = Webmail.compose(URL(string: "mailto:a+b@ornek.com?subject=C%2B%2B")!)?.absoluteString ?? ""
    check("Gmail: the address", mail.contains("to=a%2Bb@ornek.com"), mail)
    check("Gmail: the subject", mail.contains("su=C%2B%2B"), mail)
    UserDefaults.standard.removeObject(forKey: Webmail.key)
}
