import SwiftUI

/// The empty window's ground: a fine pattern of dots, faint, and a warm light in it. The light is brightest by the
/// pointer, and the whole pattern glows up a little as the pointer moves and settles back when it rests: a backlight.
/// The dots are two tiles drawn once (a dim one and a lit one); only a mask moves, so a move costs one composite.
struct BacklightGround: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // `@State` is a macro in the macOS 27 SDK whose plugin ships only with Xcode, so the State is stored by hand.
    private var _pointer = State<CGPoint?>(initialValue: nil)
    private var pointer: CGPoint? {
        get { _pointer.wrappedValue }
        nonmutating set { _pointer.wrappedValue = newValue }
    }
    private var _energy = State(initialValue: 0.0)
    /// How much the pointer has been moving lately, 0 to 1: the whole pattern's glow.
    private var energy: Double {
        get { _energy.wrappedValue }
        nonmutating set { _energy.wrappedValue = newValue }
    }
    private var _rest = State<Task<Void, Never>?>(initialValue: nil)
    private var rest: Task<Void, Never>? {
        get { _rest.wrappedValue }
        nonmutating set { _rest.wrappedValue = newValue }
    }

    init() {}

    private var dark: Bool { scheme == .dark }
    private var warm: Color { dark ? Color(red: 1, green: 0.80, blue: 0.42) : Color(red: 0.86, green: 0.56, blue: 0.08) }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let spot = pointer ?? CGPoint(x: size.width / 2, y: size.height * 0.4)
            let near = pointer == nil ? 0.0 : 0.55 + 0.45 * energy
            ZStack {
                // A warm haze about the pointer, very faint.
                RadialGradient(colors: [warm.opacity((dark ? 0.07 : 0.06) * (pointer == nil ? 0.5 : 1)), .clear],
                               center: unit(spot, in: size), startRadius: 0, endRadius: 520)
                Image(nsImage: Self.tile(lit: false, dark: dark))
                    .resizable(resizingMode: .tile)
                Image(nsImage: Self.tile(lit: true, dark: dark))
                    .resizable(resizingMode: .tile)
                    .mask {
                        ZStack {
                            Color.white.opacity(0.10 + 0.45 * energy)
                            RadialGradient(colors: [Color.white.opacity(near), Color.white.opacity(near * 0.35), .clear],
                                           center: unit(spot, in: size), startRadius: 0, endRadius: 300)
                        }
                    }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    let moved = pointer.map { hypot($0.x - location.x, $0.y - location.y) } ?? 0
                    pointer = location
                    guard !reduceMotion else { return }
                    withAnimation(.easeOut(duration: 0.2)) { energy = min(1, energy + moved / 700) }
                    // Back to rest once the pointer stops: no timer while it is still.
                    rest?.cancel()
                    rest = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(180))
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 1.6)) { energy = 0 }
                    }
                case .ended:
                    rest?.cancel()
                    withAnimation(.easeOut(duration: 0.8)) { pointer = nil; energy = 0 }
                }
            }
        }
        .allowsHitTesting(true)
    }

    private func unit(_ point: CGPoint, in size: CGSize) -> UnitPoint {
        UnitPoint(x: size.width > 0 ? point.x / size.width : 0.5, y: size.height > 0 ? point.y / size.height : 0.5)
    }

    /// One tile of the pattern: dots on a staggered grid, 16 points apart.
    @MainActor private static var tiles: [String: NSImage] = [:]
    @MainActor static func tile(lit: Bool, dark: Bool) -> NSImage {
        let key = "\(lit)\(dark)"
        if let made = tiles[key] { return made }
        let size = NSSize(width: 16, height: 28)
        let scale: CGFloat = 2
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let colour: NSColor = lit
            ? (dark ? NSColor(red: 1, green: 0.82, blue: 0.45, alpha: 0.85) : NSColor(red: 0.85, green: 0.55, blue: 0.05, alpha: 0.75))
            : (dark ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 0, alpha: 0.10))
        colour.setFill()
        let radius: CGFloat = lit ? 1.15 : 1.0
        for centre in [CGPoint(x: 4, y: 4), CGPoint(x: 12, y: 18)] {
            NSBezierPath(ovalIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        tiles[key] = image
        return image
    }
}
