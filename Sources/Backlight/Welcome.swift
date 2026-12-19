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
    /// Ridges of mountains under a sky: the light is held close in the sky and spreads over the land; a sun's in
    /// light mode, a moon's in dark.
    case mountains
    /// Wide soft ribbons, as silk is, but few and thick.
    case ribbons
    /// Bold even waves.
    case bands
    /// Mountains as layers one behind the other, filled, nearer ones darker.
    case layers
    static let key = "welcome.pattern"
    static let standard = WelcomePattern.layers
    /// A sky and a land, lit apart.
    var landscape: Bool { self == .mountains || self == .layers }
}

/// Which of a landscape's lines an image holds.
enum WelcomePart: String { case all, sky, land }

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
    private var pattern: WelcomePattern { WelcomePattern(rawValue: patternName) ?? .standard }
    /// The light's colour: warm, or for a landscape a sun's (light mode) or a moon's (dark).
    private var glow: Color {
        if pattern.landscape { return dark ? Color(red: 0.70, green: 0.83, blue: 1) : Color(red: 1, green: 0.60, blue: 0.10) }
        return dark ? Color(red: 1, green: 0.80, blue: 0.42) : Color(red: 0.86, green: 0.56, blue: 0.08)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let spot = pointer ?? CGPoint(x: size.width / 2, y: size.height * 0.4)
            let near = pointer == nil ? 0.0 : 0.55 + 0.45 * energy
            let centre = unit(spot, in: size)
            let canvas = Self.canvas(for: size)
            let pattern = pattern
            ZStack {
                // A haze about the pointer, very faint; a sun's is wider.
                RadialGradient(colors: [glow.opacity((pattern.landscape && !dark ? 0.10 : dark ? 0.07 : 0.06) * (pointer == nil ? 0.5 : 1)), .clear],
                               center: centre, startRadius: 0, endRadius: pattern.landscape && !dark ? 680 : 520)
                layer(pattern, .all, canvas, lit: false, size)
                if pattern.landscape {
                    // In the sky the light is held close to the pointer and sharp; on the land it spreads, softer.
                    layer(pattern, .sky, canvas, lit: true, size).mask {
                        ZStack {
                            Color.white.opacity(0.05 + 0.12 * energy)
                            RadialGradient(stops: [.init(color: .white.opacity(near), location: 0), .init(color: .white.opacity(near * 0.6), location: 0.35), .init(color: .clear, location: 1)],
                                           center: centre, startRadius: 0, endRadius: 170)
                        }
                    }
                    layer(pattern, .land, canvas, lit: true, size).mask {
                        ZStack {
                            Color.white.opacity(0.18 + 0.25 * energy)
                            RadialGradient(colors: [.white.opacity(near * 0.9), .white.opacity(near * 0.4), .clear],
                                           center: centre, startRadius: 0, endRadius: 480)
                        }
                    }
                } else {
                    layer(pattern, .all, canvas, lit: true, size).mask {
                        ZStack {
                            Color.white.opacity(0.08 + 0.22 * energy)
                            RadialGradient(colors: [Color.white.opacity(near), Color.white.opacity(near * 0.35), .clear],
                                           center: centre, startRadius: 0, endRadius: 300)
                        }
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


    private func layer(_ pattern: WelcomePattern, _ part: WelcomePart, _ canvas: CGSize, lit: Bool, _ size: CGSize) -> some View {
        PatternLayers(pattern: pattern, part: part, canvas: canvas, lit: lit, dark: dark)
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
    }

    private func unit(_ point: CGPoint, in size: CGSize) -> UnitPoint {
        UnitPoint(x: size.width > 0 ? point.x / size.width : 0.5, y: size.height > 0 ? point.y / size.height : 0.5)
    }

    /// The size the lines are drawn for: the window's, rounded up to 160 points, so resizing redraws them seldom.
    static func canvas(for size: CGSize) -> CGSize {
        CGSize(width: max(160, (size.width / 160).rounded(.up) * 160), height: max(160, (size.height / 160).rounded(.up) * 160))
    }

    /// The pattern is vector (shape layers the window server draws): nothing of it is held as pixels. Kept for Handover.
    @MainActor static func forget() {}

    /// The colour lines are drawn in: faint grey, or the light's own.
    static func ink(_ pattern: WelcomePattern, lit: Bool, dark: Bool) -> NSColor {
        guard lit else { return dark ? NSColor(white: 1, alpha: 1) : NSColor(white: 0, alpha: 1) }
        if pattern.landscape { return dark ? NSColor(red: 0.70, green: 0.83, blue: 1, alpha: 1) : NSColor(red: 0.95, green: 0.52, blue: 0.05, alpha: 1) }
        return dark ? NSColor(red: 1, green: 0.82, blue: 0.45, alpha: 1) : NSColor(red: 0.85, green: 0.55, blue: 0.05, alpha: 1)
    }

    /// What the pattern is made of for a canvas of this size (y up), in its ink, faded here. Shapes, not pixels: a window's
    /// worth of pixels for each of three layers was over 100 MB of an empty window.
    static func pieces(_ pattern: WelcomePattern, _ part: WelcomePart, in size: CGSize, lit: Bool, dark: Bool) -> [PatternPiece] {
        let ink = ink(pattern, lit: lit, dark: dark)
        let w = size.width, h = size.height
        var out: [PatternPiece] = []
        func stroke(_ path: NSBezierPath, width: CGFloat, alpha: CGFloat, clip: PatternPiece.Clip? = nil) {
            out.append(.stroke(path.cgPath, width: width, color: ink.withAlphaComponent(alpha).cgColor, clip: clip))
        }
        let thin: (CGFloat, CGFloat) = lit ? (1.3, 1) : (0.9, dark ? 0.075 : 0.12)
        switch pattern {
        case .waves, .silk, .ripples, .halo:
            stroke(lines(pattern, in: size), width: thin.0, alpha: thin.1)
        case .bands:
            let path = NSBezierPath()
            var y0: CGFloat = -20
            while y0 < h + 20 { let base = y0; row(path, w) { base + 9 * sin($0 / 260 * 2 * .pi) }; y0 += 34 }
            stroke(path, width: lit ? 4 : 3.5, alpha: lit ? 0.55 : 0.06)
        case .ribbons:
            let path = NSBezierPath()
            var i: CGFloat = 0
            var y0: CGFloat = -40
            while y0 < h + 40 {
                let base = y0, phase = i * 0.5
                let swell = 10 + 30 * pow(sin(max(0, min(1, base / h)) * .pi), 2)
                row(path, w) { x in let t = x / 520 * 2 * .pi; return base + swell * sin(t + phase) + swell * 0.3 * sin(t * 2.1 - phase * 1.6) }
                y0 += 26
                i += 1
            }
            stroke(path, width: 10, alpha: lit ? 0.22 : 0.03)
        case .mountains, .layers:
            let ground = { (x: CGFloat) in ridge(x, w: w, h: h, layer: 0) }
            // The land under the highest outline of any range: what the sky's lines and glow are cut by, so that a line ends exactly
            // where a mountain begins.
            let outline = { (x: CGFloat) in pattern == .layers ? (0..<5).map { ridge(x, w: w, h: h, layer: $0) }.max()! : ground(x) }
            let land = NSBezierPath()
            land.move(to: CGPoint(x: -8, y: -8))
            row(land, w, start: false, outline)
            land.line(to: CGPoint(x: w + 8, y: -8))
            land.close()
            let cut = PatternPiece.Clip.outside(land.cgPath)
            if part != .land {
                if pattern == .layers, !dark, !lit, part == .all {
                    // Behind the ranges in light mode, the sky warms toward the horizon, as at sunset in haze.
                    out.append(.glow(CGRect(x: 0, y: h * 0.30, width: w, height: h * 0.60),
                                     colors: [NSColor(red: 1, green: 0.70, blue: 0.48, alpha: 0.24).cgColor, NSColor(red: 1, green: 0.84, blue: 0.70, alpha: 0.10).cgColor,
                                              NSColor(red: 1, green: 0.90, blue: 0.80, alpha: 0).cgColor], clip: cut))
                }
                let sky = NSBezierPath()
                var y0 = h * 0.30
                while y0 < h + 20 { let base = y0; row(sky, w) { base + 3 * sin($0 / 380 * 2 * .pi + base / 50) }; y0 += 19 }
                stroke(sky, width: thin.0, alpha: thin.1 * 0.8, clip: cut)
            }
            if part != .sky {
                if pattern == .mountains {
                    // Ridge lines under the top one, each a little flatter, as contours of the slopes.
                    let lines = NSBezierPath()
                    let base = h * 0.40
                    var i = 0
                    while CGFloat(i) * 11 < base + 40 {
                        let step = CGFloat(i) * 11, flatten = pow(0.94, CGFloat(i))
                        row(lines, w) { x in base - step + (ground(x) - base) * flatten }
                        i += 1
                    }
                    stroke(lines, width: thin.0, alpha: thin.1 * 1.15)
                } else {
                    // Five ranges, the far ones higher and fainter; each fills to the bottom, so nearer is darker, and replaces what is
                    // behind it: of a range what shows is between its ridge and the nearer ranges' highest.
                    for k in 0..<5 {
                        let top = { (x: CGFloat) in ridge(x, w: w, h: h, layer: k) }
                        let nearer = { (x: CGFloat) in k == 4 ? -8 : ((k + 1)..<5).map { ridge(x, w: w, h: h, layer: $0) }.max()! }
                        let shown = band(w, top: top, bottom: { max(-8, min(top($0), nearer($0))) })
                        let near = CGFloat(k) / 4
                        let colour: NSColor
                        if lit { colour = ink.withAlphaComponent(0.16 - 0.10 * near) }
                        else if dark { colour = NSColor(white: 1, alpha: 0.075 - 0.06 * near) }
                        // A sunset in haze: far ranges warm and pale, near ones a dusky violet grey.
                        else { colour = NSColor(red: 0.92 - 0.65 * near, green: 0.66 - 0.41 * near, blue: 0.52 - 0.18 * near, alpha: 0.16 + 0.16 * near) }
                        out.append(.fill(shown, color: colour.cgColor))
                        let ridgeLine = NSBezierPath()
                        row(ridgeLine, w, top)
                        // The line shows where no nearer range stands over it (and a little above, for its width).
                        let over = band(w, top: { top($0) + 4 }, bottom: { max(-8, min(top($0) + 4, nearer($0))) })
                        stroke(ridgeLine, width: lit ? 1.6 : 1.2, alpha: lit ? 0.7 : 0.09, clip: .inside(over))
                    }
                }
            }
        }
        return out
    }

    /// The shape between two lines across the canvas.
    static func band(_ w: CGFloat, top: (CGFloat) -> CGFloat, bottom: (CGFloat) -> CGFloat) -> CGPath {
        let step: CGFloat = 4
        var xs: [CGFloat] = []
        var x = -step * 2
        while x <= w + step * 2 { xs.append(x); x += step }
        let path = CGMutablePath()
        for (i, x) in xs.enumerated() { i == 0 ? path.move(to: CGPoint(x: x, y: top(x))) : path.addLine(to: CGPoint(x: x, y: top(x))) }
        for x in xs.reversed() { path.addLine(to: CGPoint(x: x, y: bottom(x))) }
        path.closeSubpath()
        return path
    }

    /// A line across the canvas, sampled every 4 points.
    static func row(_ path: NSBezierPath, _ w: CGFloat, start: Bool = true, _ y: (CGFloat) -> CGFloat) {
        let step: CGFloat = 4
        start ? path.move(to: CGPoint(x: -step * 2, y: y(-step * 2))) : path.line(to: CGPoint(x: -step * 2, y: y(-step * 2)))
        var x: CGFloat = -step
        while x <= w + step * 2 { path.line(to: CGPoint(x: x, y: y(x))); x += step }
    }

    /// The top of a range of mountains, `layer` 0 the farthest and highest.
    static func ridge(_ x: CGFloat, w: CGFloat, h: CGFloat, layer: Int) -> CGFloat {
        let u = x / w, k = CGFloat(layer)
        let peaks: [(CGFloat, CGFloat, CGFloat)] = [(0.22, 0.22, 0.20), (0.47, 0.13, 0.14), (0.66, 0.19, 0.17), (0.90, 0.11, 0.13)]
        var top: CGFloat = 0
        for (i, peak) in peaks.enumerated() {
            let centre = peak.0 + 0.17 * k * (i % 2 == 0 ? 1 : -0.7)
            let rise = peak.1 * (1 - 0.13 * k)
            let d = abs(u - centre.truncatingRemainder(dividingBy: 1.1)) / peak.2
            top = max(top, rise * pow(max(0, 1 - d), 1.5))
        }
        let rugged = 0.012 * sin(u * 47 + k * 3) + 0.006 * sin(u * 113 + k * 7)
        return h * (0.40 - 0.07 * k + top * (1 - 0.18 * k) + rugged)
    }

    /// The thin patterns' lines, in a canvas of this size.
    static func lines(_ pattern: WelcomePattern, in size: CGSize) -> NSBezierPath {
        let path = NSBezierPath()
        let w = size.width, h = size.height
        func row(_ y: (CGFloat) -> CGFloat) { Self.row(path, w, y) }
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
            while y0 < h + 12 { let base = y0; row { base + 5 * sin($0 / 150 * 2 * .pi) }; y0 += 22 }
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
        default: break
        }
        return path
    }
}

/// One thing the empty window's ground is made of.
enum PatternPiece {
    /// Where a piece is drawn: not inside a path, or only inside one.
    enum Clip { case outside(CGPath), inside(CGPath) }
    case stroke(CGPath, width: CGFloat, color: CGColor, clip: Clip?)
    case fill(CGPath, color: CGColor)
    /// A colour that fades from the rect's bottom to its top.
    case glow(CGRect, colors: [CGColor], clip: Clip?)
}

/// The pieces as shape layers: the window server draws them, so the app holds the paths and no pixels.
struct PatternLayers: NSViewRepresentable {
    let pattern: WelcomePattern
    let part: WelcomePart
    let canvas: CGSize
    let lit: Bool
    let dark: Bool

    func makeNSView(context: Context) -> PatternHost { PatternHost() }
    func updateNSView(_ view: PatternHost, context: Context) { view.show(pattern, part, canvas: canvas, lit: lit, dark: dark) }
}

final class PatternHost: NSView {
    private let container = CALayer()
    private var shown = ""
    private var canvas = CGSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(container)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        place()
    }

    /// The canvas stands in the middle of the view, cut at its edges.
    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.frame = CGRect(x: (bounds.width - canvas.width) / 2, y: (bounds.height - canvas.height) / 2, width: canvas.width, height: canvas.height)
        CATransaction.commit()
    }

    func show(_ pattern: WelcomePattern, _ part: WelcomePart, canvas: CGSize, lit: Bool, dark: Bool) {
        let key = "\(pattern.rawValue) \(part.rawValue) \(Int(canvas.width))x\(Int(canvas.height)) \(lit) \(dark)"
        guard key != shown else { return }
        shown = key
        self.canvas = canvas
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.sublayers = nil
        place()
        let bounds = CGRect(origin: .zero, size: canvas)
        func mask(_ clip: PatternPiece.Clip?) -> CALayer? {
            guard let clip else { return nil }
            let layer = CAShapeLayer()
            layer.frame = bounds
            layer.fillColor = NSColor.white.cgColor
            switch clip {
            case .inside(let path): layer.path = path
            case .outside(let path):
                let all = CGMutablePath()
                all.addRect(bounds.insetBy(dx: -50, dy: -50))
                all.addPath(path)
                layer.path = all
                layer.fillRule = .evenOdd
            }
            return layer
        }
        for piece in BacklightGround.pieces(pattern, part, in: canvas, lit: lit, dark: dark) {
            switch piece {
            case .stroke(let path, let width, let color, let clip):
                let layer = CAShapeLayer()
                layer.frame = bounds
                layer.path = path
                layer.fillColor = nil
                layer.strokeColor = color
                layer.lineWidth = width
                layer.lineCap = .round
                layer.lineJoin = .round
                layer.mask = mask(clip)
                container.addSublayer(layer)
            case .fill(let path, let color):
                let layer = CAShapeLayer()
                layer.frame = bounds
                layer.path = path
                layer.fillColor = color
                container.addSublayer(layer)
            case .glow(let rect, let colors, let clip):
                let layer = CAGradientLayer()
                layer.frame = rect
                layer.colors = colors
                layer.startPoint = CGPoint(x: 0.5, y: 0)
                layer.endPoint = CGPoint(x: 0.5, y: 1)
                // The mask is in the canvas's coordinates: a layer of its own over the rect holds it.
                if let cut = mask(clip) {
                    let holder = CALayer()
                    holder.frame = bounds
                    holder.addSublayer(layer)
                    layer.frame = rect
                    holder.mask = cut
                    container.addSublayer(holder)
                } else { container.addSublayer(layer) }
            }
        }
        CATransaction.commit()
    }
}
