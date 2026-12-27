import SwiftUI

/// The field in the middle of the window, over the page, for a new tab (or,
/// in the sidebar-only layout, for the tab's own address).
/// Nothing is created until an address or a search is entered; Esc or a
/// click outside puts it away. Under it: what was typed, then open tabs,
/// bookmarks and history that match, walked with the arrow keys.
struct OmniboxView: View {
    let shell: Shell
    unowned let window: BrowserWindow
    // `@State` is a macro in the macOS 27 SDK whose plugin ships only with
    // Xcode, so the State it would expand to is stored by hand.
    private var _text = State(initialValue: "")
    private var text: String {
        get { _text.wrappedValue }
        nonmutating set { _text.wrappedValue = newValue }
    }
    // The row Enter takes. A class of its own, so that what watches the
    // pointer holds the thing itself and not a copy of this view's state.
    @Observable fileprivate final class Choice { var index = 0 }
    // `@State` stored by hand, as above (its macro's plugin is not in this build's tools).
    private var _choice = State(initialValue: Choice())
    private var choice: Choice { _choice.wrappedValue }
    private var chosen: Int {
        get { choice.index }
        nonmutating set { if choice.index != newValue { choice.index = newValue } }
    }
    // The site whose chip is in the field: what is typed searches it.
    private var _chip = State<Keyword?>(initialValue: nil)
    private var chip: Keyword? {
        get { _chip.wrappedValue }
        nonmutating set { _chip.wrappedValue = newValue }
    }
    // What was typed to get the chip ("claude"), so Backspace can give it back.
    private var _word = State(initialValue: "")
    private var word: String {
        get { _word.wrappedValue }
        nonmutating set { _word.wrappedValue = newValue }
    }
    // Keywords are off for what is in the field: the person went to the plain
    // search row, or took the chip off, and means a search of the engine.
    private var _plain = State(initialValue: false)
    private var plain: Bool {
        get { _plain.wrappedValue }
        nonmutating set { _plain.wrappedValue = newValue }
    }
    // The menu bar's items, read once as the field opens.
    private var _commands = State<[Command]>(initialValue: [])
    private var commands: [Command] {
        get { _commands.wrappedValue }
        nonmutating set { _commands.wrappedValue = newValue }
    }
    // Watches for Backspace in an empty field: the field handles that key
    // itself before a key handler of the view would see it.
    private final class KeyWatch { var monitor: Any? }
    private var _watch = State(initialValue: KeyWatch())
    @FocusState private var focused: Bool
    /// Where the rows are (in the window, from its top left) and the monitor of
    /// the pointer's moving: the row under a pointer that moves is the one
    /// chosen. The moves are watched here, not through the view's hover, which
    /// was not reliable for a view put over the page.
    private final class Rows { var frames: [Int: CGRect] = [:]; var monitor: Any? }
    private var _rows = State(initialValue: Rows())

    private var privately: Bool {
        shell.asking == .newTab(privately: true) || (shell.asking == .address && shell.selected?.isPrivate == true)
    }

    enum Suggestion {
        case typed(String)
        case tab(Tab)
        case page(URL, String, symbol: String)
        /// A site's keyword typed whole: its front page, or a search of it.
        case keyword(Keyword, words: String)
        /// A keyword nearly typed: Enter or Tab puts its chip in the field.
        case keywordHint(Keyword)
        case command(Command)
        /// What the field worked out (Calculator): Return copies the answer.
        case answer(question: String, result: String)
    }

    private var suggestions: [Suggestion] {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return [] }
        if let chip { return [.keyword(chip, words: typed)] }

        // ">" asks for commands alone.
        if typed.hasPrefix(">") {
            let query = String(typed.dropFirst())
            return Commands.matching(query, in: commands, limit: 9).map { .command($0) }
        }

        var list: [Suggestion] = []
        let exact = plain ? nil : Keywords.exact(typed)
        if let exact { list.append(.keyword(exact.keyword, words: exact.words)) }
        list.append(.typed(typed))
        if let worked = Calculator.answer(typed) { list.append(.answer(question: worked.question, result: worked.answer)) }

        // The tabs already open come before keywords and commands: asked for
        // by name, the one wanted is a tab to switch to.
        var seen: Set<URL> = []
        // Not the tab whose own address this is.
        let editing = shell.asking == .address ? shell.selected : nil
        let open = Windows.all.flatMap { $0.shell.tabs }.filter { $0 !== editing && $0.isPrivate == privately }
        var tabs = 0
        // Only tabs where every word typed is found whole (in the title or the address): found letter by letter,
        // "ne" brought up tabs that only had an n and an e somewhere.
        let wholeWords = typed.split(separator: " ").count * Fuzzy.whole
        for tab in Fuzzy.ranked(open, typed, title: \.title, url: \.url) {
            guard let url = tab.url, (Fuzzy.score(typed, title: tab.title, url: url) ?? 0) >= wholeWords,
                  seen.insert(url).inserted else { continue }
            list.append(.tab(tab))
            tabs += 1
            if tabs >= 3 { break }
        }
        if exact == nil, !plain, !typed.contains(" ") {
            for keyword in Keywords.similar(typed) { list.append(.keywordHint(keyword)) }
        }
        // Then where you have been (bookmarks first), then the menu's commands: in that order, and the commands only
        // once the places for what is typed are in, so that rows never move down under the pointer or the arrow keys
        // as the places arrive a moment after the rest. A private tab's field doesn't search what ordinary browsing kept.
        if !privately {
            for mark in Bookmarks.shared.search(typed).prefix(3) where seen.insert(mark.url).inserted {
                list.append(.page(mark.url, mark.title, symbol: "star"))
            }
            for visit in History.shared.suggestions(for: typed) where seen.insert(visit.url).inserted {
                list.append(.page(visit.url, visit.title, symbol: "clock"))
                if list.count >= 10 { break }
            }
        }
        if typed.count >= 2, privately || History.shared.answered(typed) {
            // Only a command a word of whose name begins with what is typed: letters spread over a menu's name are chance.
            let start = typed.lowercased()
            let fitting = Commands.matching(typed, in: commands, limit: 12).filter { command in
                (command.title + " " + command.path).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                    .contains { $0.hasPrefix(start.split(separator: " ").first.map(String.init) ?? start) }
            }
            for command in fitting.prefix(3) { list.append(.command(command)) }
        }
        return list
    }

    /// The tint of what Enter would do now: a site's colour, faintly.
    private var tint: Color? {
        if let chip { return chip.tint }
        let list = suggestions
        guard list.indices.contains(chosen) else { return nil }
        switch list[chosen] {
        case .keyword(let keyword, _), .keywordHint(let keyword): return keyword.tint
        default: return nil
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .contentShape(Rectangle())
                .onTapGesture { window.dismissOmnibox() }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: privately ? "eyeglasses" : "magnifyingglass")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.secondary)
                    if let chip {
                        Text(chip.name)
                            .font(.system(size: 14, weight: .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill((chip.tint ?? .secondary).opacity(0.22)))
                            .transition(.opacity)
                    }
                    TextField(prompt, text: _text.projectedValue)
                        .textFieldStyle(.plain)
                        .font(.system(size: 20))
                        .focused($focused)
                        .onSubmit { pick(chosen) }
                        .onKeyPress(.downArrow) {
                            chosen = min(chosen + 1, max(0, suggestions.count - 1))
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            chosen = max(chosen - 1, 0)
                            return .handled
                        }
                        .onKeyPress(.tab) { tabPressed() }
                        .onChange(of: text) { old, now in
                            // Going off the keyword's row and then typing on:
                            // "claude xyz" is a search of the engine.
                            if chip == nil, chosen != 0, Keywords.exact(old) != nil { plain = true }
                            chosen = 0
                            if now.isEmpty { plain = false }
                            // "yt " is the keyword, then a space: its chip.
                            guard chip == nil, !plain, now.count > 1, now.hasSuffix(" "), !now.dropLast().contains(" "),
                                  let hit = Keywords.exact(now), hit.words.isEmpty else { return }
                            put(hit.keyword, typed: String(now.dropLast()))
                            text = ""
                        }
                }
                .padding(.horizontal, 18)
                .frame(height: 56)

                let list = suggestions
                if !list.isEmpty {
                    Divider().padding(.horizontal, 12)
                    VStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.offset) { index, suggestion in
                            row(suggestion, chosen: index == chosen)
                                .contentShape(Rectangle())
                                // The row under the pointer is the one Enter takes.
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                    _rows.wrappedValue.frames[index] = frame
                                }
                                .onDisappear { _rows.wrappedValue.frames[index] = nil }
                                .onTapGesture { pick(index) }
                        }
                    }
                    .padding(6)
                }
            }
            .frame(maxWidth: 640)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            // The site's colour, barely there.
            .overlay(RoundedRectangle(cornerRadius: 18).fill((tint ?? .clear).opacity(0.07)).allowsHitTesting(false))
            .animation(.easeOut(duration: 0.2), value: tint)
            // Where the card is, for a click beside it that SwiftUI does not take (BrowserWindow.ask).
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { window.omniboxCard = $0 }
            // A narrow window gives the card its width less a margin each side, not a card cut at both edges.
            .padding(.horizontal, 20)
            // On the empty page the card sits higher, so that the sites have the sky under it to themselves.
            .padding(.top, shell.selected == nil ? 96 : 150)
        }
        .onAppear {
            // The tab's own address, to change.
            if shell.asking == .address, let url = shell.selected?.url { text = url.absoluteString }
            if let carried = shell.carriedText {
                shell.carriedText = nil
                text = carried
                chip = shell.askChip.flatMap { key in Keywords.all.first { $0.key == key } }
            }
            commands = Commands.all(for: window.window) + Commands.extras(for: window)
            focused = true
            let choice = choice, rows = _rows.wrappedValue, owner = window
            if let old = rows.monitor { Hooks.unmonitor(old) }
            rows.monitor = NSEvent.watchLocal(matching: .mouseMoved) { event in
                guard let content = owner.window?.contentView, event.window === owner.window else { return event }
                let point = content.convert(event.locationInWindow, from: nil)
                let y = content.isFlipped ? point.y : content.bounds.height - point.y
                let hit = rows.frames.first { $0.value.contains(CGPoint(x: point.x, y: y)) }?.key
                if let hit, hit != choice.index { choice.index = hit }
                return event
            }
            // Backspace in an empty field takes the chip off, leaving its
            // keyword to edit.
            if let old = _watch.wrappedValue.monitor { Hooks.unmonitor(old) }
            _watch.wrappedValue.monitor = NSEvent.watchLocal(matching: .keyDown) { event in
                guard event.keyCode == 51, event.modifierFlags.isDisjoint(with: [.command, .option, .control]),
                      let chip = self.chip, self.text.isEmpty else { return event }
                self.chip = nil
                self.plain = true
                self.text = self.word.isEmpty ? chip.key : self.word
                return nil
            }
        }
        .onChange(of: chip?.key) { _, key in shell.askChip = key }
        .onDisappear {
            shell.askChip = nil
            if let monitor = _watch.wrappedValue.monitor { Hooks.unmonitor(monitor) }
            _watch.wrappedValue.monitor = nil
            if let monitor = _rows.wrappedValue.monitor { Hooks.unmonitor(monitor) }
            _rows.wrappedValue.monitor = nil
        }
    }

    private var prompt: String {
        if let chip { return "Search \(chip.name)" }
        return privately ? "Private tab: search, enter address or run a command" : "Search, enter address or run a command"
    }

    /// Tab: the keyword typed (or nearly) becomes its chip; with one already
    /// there, Tab stays in the field.
    private func tabPressed() -> KeyPress.Result {
        guard chip == nil else { return .handled }
        guard !plain else { return .ignored }
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hit = Keywords.exact(typed) {
            put(hit.keyword, typed: String(typed.split(separator: " ").first ?? ""))
            text = hit.words
            return .handled
        }
        if !typed.contains(" "), let keyword = Keywords.similar(typed, limit: 1).first {
            put(keyword, typed: typed)
            text = ""
            return .handled
        }
        return .ignored
    }

    private func put(_ keyword: Keyword, typed: String) {
        word = typed
        plain = false
        chip = keyword
    }

    private func row(_ suggestion: Suggestion, chosen: Bool) -> some View {
        let tint: Color? = switch suggestion {
        case .keyword(let keyword, _), .keywordHint(let keyword): keyword.tint
        default: nil
        }
        let (symbol, title, detail): (String, String, String?) = switch suggestion {
        case .typed(let typed):
            if let url = Address.url(from: typed) { ("arrow.up.right", "Go to \(Address.pretty(url))", nil) }
            else { ("magnifyingglass", "Search \(Engine.current.title) for “\(typed)”", nil) }
        case .tab(let tab): ("square.on.square", tab.name, "Switch to Tab")
        case .page(let url, let title, let symbol): (symbol, title.isEmpty ? Address.pretty(url) : title, Address.pretty(url))
        case .keyword(let keyword, let words):
            if words.isEmpty { ("arrow.up.right", "Open \(keyword.name)", keyword.homeURL.map { Address.pretty($0) }) }
            else { ("magnifyingglass", "Search \(keyword.name) for “\(words)”", nil) }
        case .keywordHint(let keyword):
            ("arrow.right.to.line", keyword.name, "Tab to search")
        case .command(let command): ("command", command.title, command.shortcut.isEmpty ? command.path : command.shortcut)
        case .answer(_, let result): ("equal", result, "Copy")
        }
        return HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(tint ?? .secondary)
            Text(title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            if let detail { Text(detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            if chosen { Text("↩").foregroundStyle(.secondary) }
        }
        .font(.system(size: 14))
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 8).fill((tint ?? .primary).opacity(chosen ? (tint == nil ? 0.12 : 0.18) : 0)))
    }

    private func pick(_ index: Int) {
        let list = suggestions
        guard list.indices.contains(index) else { return window.commit(text, keywords: !plain) }
        switch list[index] {
        case .typed(let typed): window.commit(typed, keywords: !plain)
        case .tab(let tab): window.switchTo(tab)
        case .page(let url, _, _): window.commit(url.absoluteString)
        case .keyword(let keyword, let words):
            guard let url = keyword.url(for: words) else { return }
            window.commit(url.absoluteString)
        case .keywordHint(let keyword):
            put(keyword, typed: text.trimmingCharacters(in: .whitespacesAndNewlines))
            text = ""
        case .answer(_, let result):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(result, forType: .string)
            window.dismissOmnibox()
            window.say("Copied \(result)")
        case .command(let command):
            window.dismissOmnibox()
            // After the field is gone, so the page has the keyboard again.
            DispatchQueue.main.async { command.run() }
        }
    }
}

/// What a window with no tabs shows: the browser's own ground, its mark with
/// the light behind it, and the places visited most, one click away.
struct EmptyPage: View {
    let shell: Shell
    unowned let window: BrowserWindow

    /// Up to six sites: the ones kept on purpose, then the ones visited, each once.
    private var sites: [(host: String, url: URL)] {
        var seen = Set<String>()
        var found: [(host: String, url: URL)] = []
        let pool = Bookmarks.shared.marks.map(\.url) + History.shared.visits.prefix(400).map(\.url)
        for url in pool {
            guard let host = url.host()?.replacingOccurrences(of: "www.", with: "").appending(url.port.map { ":\($0)" } ?? ""), seen.insert(host).inserted,
                  let root = URL(string: "\(url.scheme ?? "https")://\(url.host() ?? host)\(url.port.map { ":\($0)" } ?? "")/")
            else { continue }
            found.append((host, root))
            if found.count == 6 { break }
        }
        return found
    }

    var body: some View {
        let sites = sites
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            // As many sites as the width holds (92 wide, 10 apart, a margin each side): a narrow window shows fewer, not a row cut off.
            let fit = max(1, Int((w - 40 + 10) / 102))
            ZStack {
                BacklightGround()
                // The places visited most are in the sky between the search field and the peaks (the ranges rise to about a
                // third of the way down, so the row ends there); the button is in the middle, on the land.
                if !sites.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(Array(sites.prefix(fit)), id: \.host) { site in
                            Button { window.open(site.url, select: true) } label: {
                                VStack(spacing: 8) {
                                    Text(site.host.first?.isLetter == true ? String(site.host.prefix(1)).uppercased() : "·")
                                        .font(.system(size: 16, weight: .semibold))
                                        .frame(width: 34, height: 34)
                                        .background(Circle().fill(Color.primary.opacity(0.08)))
                                    Text(site.host)
                                        .font(.system(size: 11))
                                        .lineLimit(1)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 6)
                                .frame(width: 92, height: 84)
                                .glassEffect(.regular, in: .rect(cornerRadius: Metrics.radius))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(site.url.absoluteString)
                        }
                    }
                    .position(x: w / 2, y: max(96 + 54 + 24, h * 0.36 - 84) + 42)
                }
                Button { window.ask(.newTab(privately: false)) } label: {
                    Label("New Tab", systemImage: "plus").padding(.horizontal, 8)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                // In the middle, but never on the favourites above it in a short window.
                .position(x: w / 2, y: fit > 0 && !sites.isEmpty ? max(h * 0.5, max(96 + 54 + 24, h * 0.36 - 84) + 84 + 34) : h * 0.5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A word near the top of the window, and what can be done about it there
/// while it shows (most have nothing).
struct Toast: Equatable {
    struct Action {
        let title: String
        let symbol: String
        /// The tooltip, and what VoiceOver says the button does.
        let help: String
        let label: String
        let run: () -> Void
    }

    /// Each word said is a new toast, even the same word again.
    let id = UUID()
    let text: String
    var actions: [Action] = []
    /// Backlight's own news, no answer to anything done here: Tab stays the page's (a form being filled in).
    var inPassing = false

    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

/// A word of confirmation near the top, gone after a moment; with actions,
/// a pill that stays while the pointer or the keyboard is on it.
struct ToastView: View {
    let shell: Shell
    unowned let window: BrowserWindow

    var body: some View {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ZStack {
            if let toast = shell.toast {
                if toast.actions.isEmpty {
                    Text(toast.text)
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .allowsHitTesting(false)
                        .transition(still ? .identity : .opacity.combined(with: .scale(scale: 0.95)))
                } else {
                    pill(toast)
                        .transition(still ? .identity : .opacity.combined(with: .scale(scale: 0.95)))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(still ? nil : .easeOut(duration: 0.18), value: shell.toast)
        // The pill is measured in this space, the host's own (its top left is the host's), so that ToastHost can tell
        // where a click is; `.global` is the window's, which is not where the host is.
        .coordinateSpace(.named("toast"))
    }

    private func pill(_ toast: Toast) -> some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                Text(toast.text)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.leading, 10)
                    .padding(.trailing, 4)
                    .accessibilityAddTraits(.isStaticText)
                ForEach(toast.actions.indices, id: \.self) { index in
                    ToastButton(action: toast.actions[index], focused: shell.toastFocus == index) {
                        window.runToastAction(index)
                    }
                }
            }
            .padding(5)
            .glassEffect(.regular, in: .capsule)
        }
        .fixedSize()
        .onHover { window.toastHovered($0) }
        // Where the pill is, so that only it takes clicks (ToastHost) and the
        // QR card can point at it.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("toast")) } action: { shell.toastPill = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(toast.text)
    }
}

/// One of a toast's actions: a small glass button, its symbol and a word.
private struct ToastButton: View {
    let action: Toast.Action
    /// Tab brought the keyboard here (the window handles the keys: see
    /// ToastHost).
    let focused: Bool
    let run: () -> Void

    var body: some View {
        Button(action: run) {
            Label(action.title, systemImage: action.symbol)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 2)
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .overlay {
            Capsule().strokeBorder(Color.accentColor, lineWidth: 2).padding(-2).opacity(focused ? 1 : 0)
        }
        .help(action.help)
        .accessibilityLabel(action.label)
    }
}
