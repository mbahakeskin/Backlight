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

/// How the bars' controls sit on their glass (Settings › General › Controls): in groups on capsules of Apple's glass,
/// as Finder's toolbar has them (the default: chosen from four tried, asked for as next to macOS's own the bars looked
/// touched up), or plain on the bar as they were.
enum ControlGlass: String, CaseIterable {
    case capsules, plain
    static let key = "design.controls"
    static let standard = ControlGlass.capsules
    var title: String {
        switch self {
        case .capsules: "In glass capsules, as Finder"
        case .plain: "Plain on the bar"
        }
    }
}

/// A group of the bars' buttons (back and forward, the site's tools): on a capsule of glass when the controls are.
struct BarGroup: ViewModifier {
    @AppStorage(ControlGlass.key) private var style = ControlGlass.standard.rawValue

    func body(content: Content) -> some View {
        switch ControlGlass(rawValue: style) ?? .standard {
        case .capsules: content.padding(.horizontal, 3).glassEffect(.regular.interactive(), in: .capsule)
        case .plain: content
        }
    }
}

/// The address field's ground: a faint fill, or glass with the controls.
struct BarField: ViewModifier {
    var fill: Double
    @AppStorage(ControlGlass.key) private var style = ControlGlass.standard.rawValue

    func body(content: Content) -> some View {
        switch ControlGlass(rawValue: style) ?? .standard {
        case .plain: content.background(Capsule().fill(Color.primary.opacity(fill)))
        case .capsules: content.glassEffect(.regular.interactive(), in: .capsule)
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

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .hoverPlate(enabled)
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
    /// The sidebar's control icons a little softer than the tabs under them, full strength under the pointer.
    func quietIcons() -> some View { modifier(QuietIcons()) }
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

struct QuietIcons: ViewModifier {
    private var _hovering = State(initialValue: false)
    private var hovering: Bool {
        get { _hovering.wrappedValue }
        nonmutating set { _hovering.wrappedValue = newValue }
    }

    init() {}

    func body(content: Content) -> some View {
        content
            .opacity(hovering ? 1 : 0.72)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
    }
}
