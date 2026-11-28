import AppKit
import WebKit

// Taking things off a page and keeping them off (View › Hide Something on This Page, ⇧⌘H): point at a cookie bar,
// a newsletter overlay, a column of "related" stories, and it goes, and is gone on that site next time before the page
// has drawn a frame. Each is kept by site as a selector, with what it was in words, in hidden.json beside the session;
// a stylesheet put in at the document's start hides them (after Search's Curtain). View › Unhide Everything on This
// Site brings them back.
@MainActor
enum Curtain {
    struct Item: Codable { var selector: String; var what: String }

    private static let file = Store.folder.appendingPathComponent("hidden.json")
    private(set) static var sites: [String: [Item]] = {
        guard let data = try? Data(contentsOf: file), let list = try? JSONDecoder().decode([String: [Item]].self, from: data) else { return [:] }
        return list
    }()
    /// A site's own CSS, written by the person (View › Edit This Site's Style…), as Arc's Boosts: CSS only, never script.
    private static let styleFile = Store.folder.appendingPathComponent("site-styles.json")
    private(set) static var styles: [String: String] = {
        guard let data = try? Data(contentsOf: styleFile), let list = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return list
    }()
    private static let controllers = NSHashTable<WKUserContentController>.weakObjects()
    private static var script: WKUserScript?

    static func site(_ url: URL?) -> String? {
        guard let host = url?.host()?.lowercased(), ["http", "https"].contains(url?.scheme ?? "") else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Each page configuration's scripts: given the stylesheet, and kept up to date.
    static func attach(_ controller: WKUserContentController) {
        controllers.add(controller)
        if script == nil { script = make() }
        if let script { controller.addUserScript(script) }
    }

    private static func make() -> WKUserScript? {
        guard !sites.isEmpty || !styles.isEmpty, let rules = rulesJSON(sites.mapValues { $0.map(\.selector) }, styles) else { return nil }
        return WKUserScript(source: "(\(apply))(\(rules))", injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    }

    private static func rulesJSON(_ hidden: [String: [String]], _ css: [String: String]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: ["hidden": hidden, "css": css]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Given every site's selectors, hides this page's.
    private static let apply = """
    function (rules) {
      const host = location.hostname.toLowerCase().replace(/^www\\./, '');
      const list = rules.hidden[host] || [], css = rules.css[host] || '';
      document.querySelectorAll('style[data-backlight-curtain]').forEach(s => s.remove());
      if (!list.length && !css) return;
      const style = document.createElement('style');
      style.setAttribute('data-backlight-curtain', '');
      style.textContent = list.map(s => s + ' { display: none !important; }').join('\\n') + '\\n' + css;
      (document.head || document.documentElement).appendChild(style);
    }
    """

    private static func changed() {
        if let data = try? JSONEncoder().encode(sites) { try? data.write(to: file, options: .atomic) }
        if let data = try? JSONEncoder().encode(styles) { try? data.write(to: styleFile, options: .atomic) }
        let old = script
        script = make()
        for controller in controllers.allObjects {
            if let old { Keepsake.remove(old, from: controller) }
            if let script { controller.addUserScript(script) }
        }
    }

    /// The person points at something on the page; it is hidden there and on every visit after.
    static func pick(_ tab: Tab) {
        guard let web = tab.webView, let window = tab.host as? BrowserWindow, let site = site(tab.url) else { return }
        window.say("Click what to hide (Esc to stop)")
        web.callAsyncJavaScript(AgentPick.source, arguments: [:], in: nil, in: AgentPage.world) { result in
            Task { @MainActor in
                guard case .success(let value) = result, let found = value as? [String: Any], found["cancelled"] == nil,
                      let selector = found["selector"] as? String, !selector.isEmpty,
                      !["html", "body"].contains(selector) else { return window.say("Nothing hidden") }
                let tag = found["tag"] as? String ?? "element"
                let name = (found["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (found["text"] as? String).map { String($0.prefix(40)) } ?? ""
                sites[site, default: []].append(Item(selector: selector, what: name.isEmpty ? tag : "\(tag) “\(name)”"))
                changed()
                hideNow(site)
                window.say("Hidden on \(site). View › Unhide Everything on This Site brings it back")
            }
        }
    }

    static func unhideAll(_ tab: Tab) {
        guard let site = site(tab.url), let window = tab.host as? BrowserWindow else { return }
        let count = sites[site]?.count ?? 0
        guard count > 0 else { return window.say("Nothing is hidden on \(site)") }
        sites[site] = nil
        changed()
        hideNow(site)
        window.say("\(count) thing\(count == 1 ? "" : "s") back on \(site)")
    }

    /// View › Edit This Site's Style…: the site's CSS in a sheet, put on its pages at once and on every visit.
    static func editStyle(_ tab: Tab) {
        guard let site = site(tab.url), let window = tab.host as? BrowserWindow, let sheetWindow = window.window else { return }
        let alert = NSAlert()
        alert.messageText = "Style for \(site)"
        alert.informativeText = "CSS put on every page of \(site), after the site's own. Empty takes it off."
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: scroll.bounds)
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.string = styles[site] ?? "/* body { font-size: 18px !important; } */\n"
        text.autoresizingMask = [.width]
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = text
        alert.beginSheetModal(for: sheetWindow) { answer in
            guard answer == .alertFirstButtonReturn else { return }
            let css = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
            styles[site] = css.isEmpty ? nil : css
            changed()
            hideNow(site)
        }
    }

    /// The open pages of `site` hide what it now has hidden.
    private static func hideNow(_ site: String) {
        guard let rules = rulesJSON([site: (sites[site] ?? []).map(\.selector)], styles[site].map { [site: $0] } ?? [:]) else { return }
        for open in Windows.all.flatMap({ $0.shell.allTabs }) where Curtain.site(open.url) == site && !open.isFrozen {
            open.webView?.evaluateJavaScript("(\(apply))(\(rules))", in: nil, in: .defaultClient) { _ in }
        }
    }
}
