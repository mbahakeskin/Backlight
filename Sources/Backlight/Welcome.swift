import SwiftUI

/// The empty window's pattern (`welcome.pattern`): lines that wave, all drawn once for the window's size.
enum WelcomePattern: String, CaseIterable {
    /// Even rows of gentle waves.
    case waves
    /// Rows that swell toward the middle and drift against each other, like silk.
    case silk
    /// Rings about a point above the middle, as the light round the icon's eclipse.
    case ripples
    /// Rings that waver, as lines of light on water.
    case halo
    static let key = "welcome.pattern"
    static let standard = WelcomePattern.silk
    static var current: WelcomePattern { UserDefaults.standard.string(forKey: key).flatMap(WelcomePattern.init) ?? standard }
}

/// The empty window's ground: a fine pattern of lines, faint, and a warm light in it. The light is brightest by the
/// pointer, and the whole pattern glows up a little as the pointer moves and settles back when it rests: a backlight.
/// The lines are two images drawn once for the window's size (a dim one and a lit one); only a mask moves, so a move
/// costs one composite.
struct BacklightGround: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(WelcomePattern.key) private var patternName = WelcomePattern.standard.rawValue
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
                let pattern = WelcomePattern(rawValue: patternName) ?? .standard
                let canvas = Self.canvas(for: size)
                Image(nsImage: Self.image(pattern, canvas: canvas, lit: false, dark: dark))
                    .frame(width: canvas.width, height: canvas.height)
                    .frame(width: size.width, height: size.height, alignment: .center)
                    .clipped()
                Image(nsImage: Self.image(pattern, canvas: canvas, lit: true, dark: dark))
                    .frame(width: canvas.width, height: canvas.height)
                    .frame(width: size.width, height: size.height, alignment: .center)
                    .clipped()
                    .mask {
                        ZStack {
                            Color.white.opacity(0.08 + 0.22 * energy)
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
                    withAnimation(.easeOut(duration: 0.2)) { energy = min(1, energy + moved / 900) }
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

    /// The size the lines are drawn for: the window's, rounded up to 160 points, so resizing redraws them seldom.
    static func canvas(for size: CGSize) -> CGSize {
        CGSize(width: max(160, (size.width / 160).rounded(.up) * 160), height: max(160, (size.height / 160).rounded(.up) * 160))
    }

    @MainActor private static var images: [String: NSImage] = [:]
    @MainActor static func image(_ pattern: WelcomePattern, canvas: CGSize, lit: Bool, dark: Bool) -> NSImage {
        let key = "\(pattern.rawValue) \(Int(canvas.width))x\(Int(canvas.height)) \(lit) \(dark)"
        if let made = images[key] { return made }
        if images.count > 16 { images.removeAll() }
        let scale: CGFloat = 2
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width * scale), pixelsHigh: Int(canvas.height * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = canvas
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let colour: NSColor = lit
            ? (dark ? NSColor(red: 1, green: 0.82, blue: 0.45, alpha: 0.8) : NSColor(red: 0.85, green: 0.55, blue: 0.05, alpha: 0.7))
            : (dark ? NSColor(white: 1, alpha: 0.075) : NSColor(white: 0, alpha: 0.08))
        colour.setStroke()
        let path = lines(pattern, in: canvas)
        path.lineWidth = lit ? 1.1 : 0.9
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: canvas)
        image.addRepresentation(rep)
        images[key] = image
        return image
    }

    /// The pattern's lines, in a canvas of this size (y up, as AppKit draws; every pattern reads the same either way).
    static func lines(_ pattern: WelcomePattern, in size: CGSize) -> NSBezierPath {
        let path = NSBezierPath()
        let w = size.width, h = size.height
        let step: CGFloat = 4
        func row(_ y: (CGFloat) -> CGFloat) {
            path.move(to: CGPoint(x: -step, y: y(-step)))
            var x: CGFloat = 0
            while x <= w + step { path.line(to: CGPoint(x: x, y: y(x))); x += step }
        }
        func ring(_ centre: CGPoint, _ r: (CGFloat) -> CGFloat) {
            let count = max(48, Int(r(0) * 2 * .pi / 4))
            for i in 0...count {
                let a = CGFloat(i) / CGFloat(count) * 2 * .pi
                let p = CGPoint(x: centre.x + r(a) * cos(a), y: centre.y + r(a) * sin(a))
                i == 0 ? path.move(to: p) : path.line(to: p)
            }
        }
        switch pattern {
        case .waves:
            var y0: CGFloat = -12
            while y0 < h + 12 {
                let base = y0
                row { base + 5 * sin($0 / 150 * 2 * .pi) }
                y0 += 22
            }
        case .silk:
            var i: CGFloat = 0
            var y0: CGFloat = -40
            while y0 < h + 40 {
                let base = y0, phase = i * 0.21
                let swell = 6 + 22 * pow(sin(max(0, min(1, base / h)) * .pi), 2)
                row { x in
                    let t = x / 460 * 2 * .pi
                    return base + swell * sin(t + phase) + swell * 0.35 * sin(t * 2.3 - phase * 1.7)
                }
                y0 += 13
                i += 1
            }
        case .ripples:
            let centre = CGPoint(x: w / 2, y: h * 0.58)
            var r: CGFloat = 50
            while r < hypot(w, h) { let radius = r; ring(centre) { _ in radius }; r += 24 }
        case .halo:
            let centre = CGPoint(x: w / 2, y: h * 0.58)
            var r: CGFloat = 70
            while r < hypot(w, h) {
                let radius = r
                ring(centre) { a in radius + (2 + radius * 0.025) * sin(5 * a + radius / 37) + 1.5 * sin(11 * a - radius / 23) }
                r += 22
            }
        }
        return path
    }
}
