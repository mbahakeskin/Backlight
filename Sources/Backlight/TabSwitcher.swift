import AppKit
import SwiftUI

// ⌃Tab: the tabs of the window as pictures, the one you are on first and then the ones you last left, latest first,
// as ⌘Tab shows apps. ⌃Tab again walks on, ⌃⇧Tab back; letting go of ⌃ goes to the one picked, Esc stays where you
// were. One walk's order stays as it was until ⌃ is let go, so walking it never rearranges it (Search's TabSwitcher).
// The pictures are the ones each tab keeps from when it left the screen; a tab never shown has its icon.
@MainActor
final class TabSwitcher {
    private weak var window: BrowserWindow?
    private var host: NSHostingView<SwitcherView>?
    private var monitor: Any?
    private let model = SwitcherModel()

    init(window: BrowserWindow) { self.window = window }

    var isOpen: Bool { host != nil }

    func step(_ by: Int, tabs: [Tab]) {
        guard let window else { return }
        if host == nil {
            guard tabs.count > 1 else { return }
            // From the menu, with ⌃ not held: straight to the last tab (or the oldest, going back).
            guard (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.control) else {
                return window.select(by > 0 ? tabs[1] : tabs[tabs.count - 1])
            }
            // The five last visited, in rows that fit the window (a narrow one wraps them); a row of twelve was wider than a window and was cut at both edges.
            let size = window.root.bounds.size
            let columns = max(1, Int((size.width - SwitcherView.margin * 2 - 28 + SwitcherView.gap) / SwitcherView.cell))
            let rows = max(1, Int((size.height - SwitcherView.margin * 2 - 28 + SwitcherView.gap) / SwitcherView.rowHeight))
            model.columns = columns
            model.tabs = Array(tabs.prefix(max(2, min(5, columns * rows))))
            model.chosen = by > 0 ? 1 : model.tabs.count - 1
            let view = NSHostingView(rootView: SwitcherView(model: model))
            view.frame = window.root.bounds
            view.autoresizingMask = [.width, .height]
            window.root.addSubview(view, positioned: .above, relativeTo: nil)
            host = view
            monitor = NSEvent.watchLocal(matching: [.flagsChanged, .keyDown]) { [weak self] event in
                guard let self else { return event }
                if event.type == .flagsChanged, !event.modifierFlags.contains(.control) { self.finish(go: true); return event }
                if event.type == .keyDown, event.keyCode == 53 { self.finish(go: false); return nil }
                return event
            }
        } else {
            model.chosen = (model.chosen + by + model.tabs.count) % model.tabs.count
        }
    }

    private func finish(go: Bool) {
        if let monitor { Hooks.unmonitor(monitor) }
        monitor = nil
        host?.removeFromSuperview()
        host = nil
        if go, model.tabs.indices.contains(model.chosen) { window?.select(model.tabs[model.chosen]) }
        model.tabs = []
    }
}

@MainActor
@Observable
final class SwitcherModel {
    var tabs: [Tab] = []
    var chosen = 0
    var columns = 1

    /// The tabs in rows of `columns`, the last one shorter.
    var rows: [[(index: Int, tab: Tab)]] {
        let all = Array(tabs.enumerated()).map { (index: $0.offset, tab: $0.element) }
        return stride(from: 0, to: all.count, by: max(1, columns)).map { Array(all[$0..<min($0 + max(1, columns), all.count)]) }
    }
}

struct SwitcherView: View {
    let model: SwitcherModel

    static let margin: CGFloat = 40
    static let gap: CGFloat = 12
    /// One tab: its 150-wide picture and the 8 points round it, then the gap.
    static let cell: CGFloat = 150 + 16 + gap
    /// Picture, name, padding and the gap between rows.
    static let rowHeight: CGFloat = 96 + 6 + 14 + 16 + gap

    var body: some View {
        ZStack {
            Color.black.opacity(0.12)
            VStack(spacing: Self.gap) {
                ForEach(Array(model.rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: Self.gap) {
                        ForEach(row, id: \.tab.id) { item in
                            VStack(spacing: 6) {
                                Group {
                                    if let data = item.tab.snapshot, let picture = NSImage(data: data) {
                                        Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
                                    } else {
                                        Favicon(tab: item.tab).scaleEffect(2)
                                    }
                                }
                                .frame(width: 150, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                                Text(item.tab.name).font(.system(size: 11)).lineLimit(1).truncationMode(.tail).frame(width: 150)
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.primary.opacity(item.index == model.chosen ? 0.18 : 0)))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(item.index == model.chosen ? 0.35 : 0), lineWidth: 1))
                        }
                    }
                }
            }
            .padding(14)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
            .padding(Self.margin)
        }
        .allowsHitTesting(false)
    }
}
