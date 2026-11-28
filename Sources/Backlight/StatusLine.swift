import AppKit

/// Where a link goes, at the bottom left of the page while the pointer is on it (Settings › General › Show where
/// links go). Off unless turned on: then a small label of the window's own, never a script in the page; it shows the
/// address as a person reads it, so a link whose words say one site and whose address another is seen before the
/// click (after Search's StatusLine, yab's LinkStatus).
@MainActor
final class StatusLine {
    static let key = "statusLine.on"
    static var on: Bool { UserDefaults.standard.bool(forKey: key) }

    private var label: NSTextField?

    func show(_ text: String?, in area: NSView) {
        guard let text, !text.isEmpty else { label?.isHidden = true; return }
        let label = self.label ?? make(in: area)
        label.stringValue = text
        let size = label.intrinsicContentSize
        let width = min(size.width + 16, max(120, area.bounds.width * 0.6))
        label.frame = NSRect(x: 6, y: area.isFlipped ? area.bounds.height - 6 - 22 : 6, width: width, height: 22)
        label.isHidden = false
        if label.superview !== area { area.addSubview(label, positioned: .above, relativeTo: nil) }
    }

    private func make(in area: NSView) -> NSTextField {
        let made = NSTextField(labelWithString: "")
        made.font = .systemFont(ofSize: 11.5)
        made.textColor = .secondaryLabelColor
        made.lineBreakMode = .byTruncatingMiddle
        made.drawsBackground = true
        made.backgroundColor = .windowBackgroundColor.withAlphaComponent(0.94)
        made.wantsLayer = true
        made.layer?.cornerRadius = 6
        made.layer?.masksToBounds = true
        made.alignment = .left
        made.cell?.truncatesLastVisibleLine = true
        made.autoresizingMask = area.isFlipped ? [.maxXMargin, .minYMargin] : [.maxXMargin, .maxYMargin]
        made.isHidden = true
        label = made
        return made
    }
}
