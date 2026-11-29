import SwiftUI

enum Metrics {
    /// The gap between a floating panel and the window's edge.
    static let inset: CGFloat = 6
    static let bar: CGFloat = 40
    static let sidebar: CGFloat = 250
    static let radius: CGFloat = 14
    /// How close to an edge the pointer has to be to bring its panel out.
    static let edge: CGFloat = 6
    /// How far past a panel the pointer can stray before it goes away.
    static let slack: CGFloat = 24
}

enum Motion {
    static let reveal: TimeInterval = 0.18
    /// How long the pointer rests at an edge before the panel comes out, so
    /// crossing the edge on the way into the window doesn't open it.
    static let dwell: TimeInterval = 0.12
    static let linger: TimeInterval = 0.12
    /// How long the top bar stays once the pointer leaves it, after the menu
    /// bar was down over it.
    static let afterMenuBar: TimeInterval = 0.5
}

/// How the bars' controls sit on their glass (Settings › General › Controls): as they were, plain on the bar; in
/// groups on capsules of Apple's glass, as Finder's toolbar has them (asked for: next to macOS's own, the bars looked
/// touched up); the same on its clear glass; or each button on glass of its own.
enum ControlGlass: String, CaseIterable {
    case plain, capsules, clear, each
    static let key = "design.controls"
    var title: String {
        switch self {
        case .plain: "Plain on the bar"
        case .capsules: "In glass capsules, as Finder"
        case .clear: "In clear glass capsules"
        case .each: "Each button on glass"
        }
    }
}

/// A group of the bars' buttons (back and forward, the site's tools): on a capsule of glass when the controls are.
struct BarGroup: ViewModifier {
    @AppStorage(ControlGlass.key) private var style = ControlGlass.plain.rawValue

    func body(content: Content) -> some View {
        switch ControlGlass(rawValue: style) ?? .plain {
        case .capsules: content.padding(.horizontal, 3).glassEffect(.regular.interactive(), in: .capsule)
        case .clear: content.padding(.horizontal, 3).glassEffect(.clear.interactive(), in: .capsule)
        case .plain, .each: content
        }
    }
}

/// The address field's ground: a faint fill, or glass with the controls.
struct BarField: ViewModifier {
    var fill: Double
    @AppStorage(ControlGlass.key) private var style = ControlGlass.plain.rawValue

    func body(content: Content) -> some View {
        switch ControlGlass(rawValue: style) ?? .plain {
        case .plain: content.background(Capsule().fill(Color.primary.opacity(fill)))
        case .capsules, .each: content.glassEffect(.regular.interactive(), in: .capsule)
        case .clear: content.glassEffect(.clear.interactive(), in: .capsule)
        }
    }
}

extension View {
    func barGroup() -> some View { modifier(BarGroup()) }
    func barField(_ fill: Double) -> some View { modifier(BarField(fill: fill)) }
}

/// A small icon button for the bars.
struct IconButton: View {
    let symbol: String
    var enabled = true
    let action: () -> Void
    @AppStorage(ControlGlass.key) private var style = ControlGlass.plain.rawValue

    var body: some View {
        let button = Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        if style == ControlGlass.each.rawValue {
            button.glassEffect(.regular.interactive(), in: .circle)
        } else {
            button.hoverPlate(enabled)
        }
    }
}

/// A faint round plate under a bar's icon button while the pointer is on it, as macOS's toolbars have: without, the
/// icons in the sidebar gave no sign of being buttons (reported).
struct HoverPlate: ViewModifier {
    var enabled = true
    // State spelled out: the @State macro's plugin is not found by this build (as elsewhere here).
    private var _hovering = State(initialValue: false)
    private var hovering: Bool {
        get { _hovering.wrappedValue }
        nonmutating set { _hovering.wrappedValue = newValue }
    }

    init(enabled: Bool = true) { self.enabled = enabled }

    func body(content: Content) -> some View {
        content
            // A capsule: round under a square button, a pill under a wider one (a profile's name).
            .background(Capsule().fill(Color.primary.opacity(hovering && enabled ? 0.1 : 0)))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    func hoverPlate(_ enabled: Bool = true) -> some View { modifier(HoverPlate(enabled: enabled)) }
}

/// A tab's icon, or its first letter until there is one.
struct Favicon: View {
    let tab: Tab

    var body: some View {
        Group {
            if let icon = tab.icon {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Text(String(tab.name.prefix(1)).uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.primary.opacity(0.12)))
            }
        }
        .frame(width: 16, height: 16)
    }
}
