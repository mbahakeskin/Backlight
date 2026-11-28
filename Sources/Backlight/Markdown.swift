import Foundation
import WebKit

// A site that publishes a markdown copy of its page (<link rel="alternate" type="text/markdown">, as many documentation
// sites do now, for agents) has already said what the article is: the reader draws that instead of guessing it from the
// page (Search's Markdown). What it draws is the common part of CommonMark: headings, paragraphs, lists, quotes, code,
// rules, emphasis, links and pictures; the rest stays text. Everything is escaped, and only http, https and relative
// links are kept.
enum Markdown {
    /// The article from the page's markdown copy, or nil to read the page as always.
    @MainActor
    static func article(_ web: WKWebView) async -> Reader.Article? {
        guard let page = web.url,
              let found = try? await web.evaluateJavaScript("(() => { const l = document.querySelector('link[rel~=\"alternate\"][type=\"text/markdown\"]'); return l ? l.href : null })()") as? String,
              let address = URL(string: found), ["http", "https"].contains(address.scheme ?? ""), address.host() == page.host(),
              let (data, response) = try? await URLSession.shared.data(from: address),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 2 << 20,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let html = render(text, base: address)
        let words = text.split(whereSeparator: \.isWhitespace).count
        guard words > 50 else { return nil }
        let title = (try? await web.evaluateJavaScript("document.title")) as? String ?? page.host() ?? ""
        Debug.log("reader", "the page's markdown copy, \(words) words")
        return Reader.Article(title: title, byline: nil, site: page.host() ?? "", date: nil, lang: "", rtl: false, html: html,
                              words: words, paragraphs: html.components(separatedBy: "<p>").count - 1,
                              images: html.components(separatedBy: "<img").count - 1, url: page, took: 0)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func link(_ raw: String, base: URL) -> String? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespaces), relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(url.scheme ?? "") else { return nil }
        return escape(url.absoluteString)
    }

    /// Emphasis, code, links and pictures within a line (the line escaped first).
    static func inline(_ line: String, base: URL) -> String {
        var out = ""
        var codes: [String] = []
        // Code spans first, kept whole.
        var rest = Substring(line)
        while let start = rest.firstIndex(of: "`"), let end = rest[rest.index(after: start)...].firstIndex(of: "`") {
            out += String(rest[..<start])
            codes.append(escape(String(rest[rest.index(after: start)..<end])))
            out += "\u{1}\(codes.count - 1)\u{1}"
            rest = rest[rest.index(after: end)...]
        }
        out += String(rest)
        var text = escape(out)
        text = text.replacing(/!\[([^\]]*)\]\(([^)\s]+)[^)]*\)/) { match in
            guard let src = link(String(match.2), base: base) else { return String(match.1) }
            return "<img src=\"\(src)\" alt=\"\(match.1)\">"
        }
        text = text.replacing(/\[([^\]]+)\]\(([^)\s]+)[^)]*\)/) { match in
            guard let href = link(String(match.2), base: base) else { return String(match.1) }
            return "<a href=\"\(href)\">\(match.1)</a>"
        }
        text = text.replacing(/\*\*([^*]+)\*\*/) { "<strong>\($0.1)</strong>" }
        text = text.replacing(/__([^_]+)__/) { "<strong>\($0.1)</strong>" }
        // Emphasis needs a word on its inside and none touching its outside; Swift's regexes have no lookbehind, so
        // the character before is matched and given back.
        text = text.replacing(/(^|[^\w*])\*([^*\s][^*]*)\*(?![\w*])/) { "\($0.1)<em>\($0.2)</em>" }
        text = text.replacing(/(^|[^\w_])_([^_\s][^_]*)_(?![\w_])/) { "\($0.1)<em>\($0.2)</em>" }
        for (index, code) in codes.enumerated() { text = text.replacingOccurrences(of: "\u{1}\(index)\u{1}", with: "<code>\(code)</code>") }
        return text
    }

    static func render(_ source: String, base: URL) -> String {
        var html: [String] = []
        var paragraph: [String] = []
        var list: (ordered: Bool, items: [String])?
        var quote: [String] = []
        var code: [String]?
        func flushParagraph() { if !paragraph.isEmpty { html.append("<p>\(inline(paragraph.joined(separator: " "), base: base))</p>"); paragraph = [] } }
        func flushList() {
            if let open = list {
                let tag = open.ordered ? "ol" : "ul"
                html.append("<\(tag)>" + open.items.map { "<li>\(inline($0, base: base))</li>" }.joined() + "</\(tag)>")
                list = nil
            }
        }
        func flushQuote() { if !quote.isEmpty { html.append("<blockquote><p>\(inline(quote.joined(separator: " "), base: base))</p></blockquote>"); quote = [] } }
        func flushAll() { flushParagraph(); flushList(); flushQuote() }

        for raw in source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if var block = code {
                if line.hasPrefix("```") || line.hasPrefix("~~~") {
                    html.append("<pre><code>\(escape(block.joined(separator: "\n")))</code></pre>")
                    code = nil
                } else { block.append(raw); code = block }
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") { flushAll(); code = []; continue }
            if line.isEmpty { flushAll(); continue }
            if let heading = line.firstMatch(of: /^(#{1,6})\s+(.*?)\s*#*$/) {
                flushAll()
                let level = heading.1.count
                html.append("<h\(level)>\(inline(String(heading.2), base: base))</h\(level)>")
                continue
            }
            if line.wholeMatch(of: /(\*\s*){3,}|(-\s*){3,}|(_\s*){3,}/) != nil { flushAll(); html.append("<hr>"); continue }
            if line.hasPrefix(">") {
                flushParagraph(); flushList()
                quote.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            }
            if let item = line.firstMatch(of: /^[-*+]\s+(.*)$/) {
                flushParagraph(); flushQuote()
                if list?.ordered != false { flushList(); list = (false, []) }
                list?.items.append(String(item.1))
                continue
            }
            if let item = line.firstMatch(of: /^\d+[.)]\s+(.*)$/) {
                flushParagraph(); flushQuote()
                if list?.ordered != true { flushList(); list = (true, []) }
                list?.items.append(String(item.1))
                continue
            }
            if list != nil, raw.hasPrefix("  ") || raw.hasPrefix("\t") {
                if var open = list, !open.items.isEmpty {
                    open.items[open.items.count - 1] += " " + line
                    list = open
                }
                continue
            }
            flushList(); flushQuote()
            paragraph.append(line)
        }
        if let block = code { html.append("<pre><code>\(escape(block.joined(separator: "\n")))</code></pre>") }
        flushAll()
        return html.joined(separator: "\n")
    }
}
