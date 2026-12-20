import AppKit
import SwiftUI

/// Shown when nothing is selected — most visibly right after the last shell
/// closes. A slow solar system turns in the center of the pane under a field
/// of twinkling stars and the occasional shooting star.
struct EmptyStateView: View {
    /// Vertical shift for the sky's contents (the background stays
    /// full-bleed). The onboarding handoff sets this to the welcome
    /// screen's -56 lift so the crossfade is static, then animates it to 0
    /// in the same spring that slides the sidebar in — one diagonal glide.
    var skyLift: CGFloat = 0
    /// Horizontal shift for the same contents. The sky now spans the whole
    /// window (the sidebar floats over it), so the eye centers against the
    /// window — the owner passes half the sidebar column's width so the
    /// solar system lands on the WINDOW's center, not the detail column's.
    var skyShift: CGFloat = 0

    /// Drives the entrance; reset on every appearance because the view is
    /// rebuilt each time the selection empties.
    @State private var appeared = false

    var body: some View {
        ZStack {
            NightSky()

            SolarSystem()
                .reveal(appeared, delay: 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // What to do next, quietly under the animation.
            VStack(spacing: 6) {
                Text("Houston is standing by")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.skyText)
                Text("Pick a project in the sidebar and start a mission or open a new terminal")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.skyTextSecondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 360)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 48)
            .reveal(appeared, delay: 0.4)
        }
        .offset(x: skyShift, y: skyLift)
        .background(Theme.emptyStateBackground)
        .clipped()
        .onAppear {
            // Next runloop tick so the first frame renders hidden and the
            // change actually animates.
            DispatchQueue.main.async { appeared = true }
        }
    }
}

/// The sky behind the solar system: twinkling stars pinned to fractions of
/// the pane plus the occasional comet. Fills whatever space it's given —
/// shared by the empty state and the onboarding takeover.
struct NightSky: View {
    /// The star field, positioned as fractions of the pane so it fills any
    /// window size. Mostly neutral, with one warm and one cool accent.
    private struct StarSpec: Identifiable {
        let id: Int
        let fx: CGFloat
        let fy: CGFloat
        let size: CGFloat
        let color: Color
        let duration: Double
        let delay: Double
    }

    private static let stars: [StarSpec] = [
        StarSpec(id: 0, fx: 0.50, fy: 0.08, size: 2.0, color: Theme.heading, duration: 2.6, delay: 0.2),
        StarSpec(id: 1, fx: 0.62, fy: 0.11, size: 2.0, color: Theme.heading, duration: 2.2, delay: 0.0),
        StarSpec(id: 2, fx: 0.71, fy: 0.15, size: 1.8, color: Theme.heading, duration: 3.0, delay: 1.1),
        StarSpec(id: 3, fx: 0.36, fy: 0.18, size: 2.0, color: Color(hex: 0xD97757), duration: 3.2, delay: 0.7),
        StarSpec(id: 4, fx: 0.25, fy: 0.10, size: 1.6, color: Theme.heading, duration: 2.9, delay: 1.6),
        StarSpec(id: 5, fx: 0.85, fy: 0.09, size: 1.8, color: Theme.heading, duration: 2.4, delay: 0.5),
        StarSpec(id: 6, fx: 0.12, fy: 0.22, size: 1.6, color: Theme.heading, duration: 3.4, delay: 0.9),
        StarSpec(id: 7, fx: 0.08, fy: 0.78, size: 1.8, color: Theme.heading, duration: 2.0, delay: 0.4),
        StarSpec(id: 8, fx: 0.91, fy: 0.72, size: 1.6, color: Theme.heading, duration: 3.1, delay: 1.3),
        StarSpec(id: 9, fx: 0.20, fy: 0.55, size: 1.6, color: Theme.heading, duration: 2.7, delay: 0.8),
        StarSpec(id: 10, fx: 0.13, fy: 0.38, size: 2.0, color: Theme.heading, duration: 3.3, delay: 0.3),
        StarSpec(id: 11, fx: 0.86, fy: 0.45, size: 2.0, color: Color(hex: 0x3B82F6), duration: 2.5, delay: 1.0),
        StarSpec(id: 12, fx: 0.93, fy: 0.25, size: 1.5, color: Theme.heading, duration: 3.6, delay: 1.8),
        StarSpec(id: 13, fx: 0.06, fy: 0.60, size: 1.5, color: Theme.heading, duration: 2.8, delay: 1.5),
        StarSpec(id: 14, fx: 0.42, fy: 0.90, size: 1.5, color: Theme.heading, duration: 3.0, delay: 2.0),
        StarSpec(id: 15, fx: 0.79, fy: 0.88, size: 1.5, color: Theme.heading, duration: 2.3, delay: 2.3),
        StarSpec(id: 16, fx: 0.05, fy: 0.06, size: 1.6, color: Theme.heading, duration: 2.7, delay: 1.2),
        StarSpec(id: 17, fx: 0.15, fy: 0.14, size: 1.3, color: Theme.heading, duration: 3.5, delay: 0.1),
        StarSpec(id: 18, fx: 0.31, fy: 0.07, size: 1.4, color: Theme.heading, duration: 2.1, delay: 1.9),
        StarSpec(id: 19, fx: 0.44, fy: 0.14, size: 1.3, color: Theme.heading, duration: 3.2, delay: 0.6),
        StarSpec(id: 20, fx: 0.57, fy: 0.20, size: 1.5, color: Theme.heading, duration: 2.4, delay: 2.6),
        StarSpec(id: 21, fx: 0.68, fy: 0.05, size: 1.7, color: Theme.heading, duration: 2.9, delay: 0.9),
        StarSpec(id: 22, fx: 0.78, fy: 0.17, size: 1.3, color: Theme.heading, duration: 3.7, delay: 1.4),
        StarSpec(id: 23, fx: 0.95, fy: 0.12, size: 1.8, color: Theme.heading, duration: 2.2, delay: 2.1),
        StarSpec(id: 24, fx: 0.96, fy: 0.55, size: 1.4, color: Theme.heading, duration: 3.1, delay: 0.4),
        StarSpec(id: 25, fx: 0.90, fy: 0.83, size: 1.6, color: Theme.heading, duration: 2.6, delay: 1.7),
        StarSpec(id: 26, fx: 0.66, fy: 0.93, size: 1.3, color: Theme.heading, duration: 3.4, delay: 0.2),
        StarSpec(id: 27, fx: 0.52, fy: 0.82, size: 1.4, color: Color(hex: 0xD9C27E), duration: 2.8, delay: 2.4),
        StarSpec(id: 28, fx: 0.28, fy: 0.86, size: 1.6, color: Theme.heading, duration: 2.0, delay: 1.1),
        StarSpec(id: 29, fx: 0.10, fy: 0.92, size: 1.3, color: Theme.heading, duration: 3.6, delay: 0.7),
        StarSpec(id: 30, fx: 0.04, fy: 0.30, size: 1.5, color: Theme.heading, duration: 2.5, delay: 2.8),
        StarSpec(id: 31, fx: 0.18, fy: 0.70, size: 1.3, color: Theme.heading, duration: 3.0, delay: 1.6),
        StarSpec(id: 32, fx: 0.33, fy: 0.32, size: 1.2, color: Theme.heading, duration: 2.9, delay: 0.5),
        StarSpec(id: 33, fx: 0.67, fy: 0.35, size: 1.2, color: Theme.heading, duration: 3.3, delay: 2.2),
        StarSpec(id: 34, fx: 0.61, fy: 0.65, size: 1.2, color: Theme.heading, duration: 2.3, delay: 1.0),
        StarSpec(id: 35, fx: 0.38, fy: 0.68, size: 1.2, color: Theme.heading, duration: 3.8, delay: 0.3),
        StarSpec(id: 36, fx: 0.03, fy: 0.45, size: 2.2, color: Theme.heading, duration: 2.8, delay: 0.6),
        StarSpec(id: 37, fx: 0.09, fy: 0.16, size: 1.8, color: Theme.heading, duration: 3.1, delay: 1.9),
        StarSpec(id: 38, fx: 0.17, fy: 0.30, size: 1.5, color: Theme.heading, duration: 2.4, delay: 0.2),
        StarSpec(id: 39, fx: 0.22, fy: 0.44, size: 1.9, color: Color(hex: 0x8FD3D9), duration: 3.5, delay: 1.2),
        StarSpec(id: 40, fx: 0.27, fy: 0.63, size: 1.6, color: Theme.heading, duration: 2.7, delay: 2.5),
        StarSpec(id: 41, fx: 0.24, fy: 0.76, size: 2.1, color: Theme.heading, duration: 3.0, delay: 0.8),
        StarSpec(id: 42, fx: 0.34, fy: 0.80, size: 1.7, color: Theme.heading, duration: 2.2, delay: 1.5),
        StarSpec(id: 43, fx: 0.46, fy: 0.74, size: 1.5, color: Theme.heading, duration: 3.4, delay: 0.4),
        StarSpec(id: 44, fx: 0.58, fy: 0.78, size: 2.0, color: Color(hex: 0xD97757), duration: 2.6, delay: 2.0),
        StarSpec(id: 45, fx: 0.70, fy: 0.72, size: 1.6, color: Theme.heading, duration: 3.2, delay: 1.1),
        StarSpec(id: 46, fx: 0.76, fy: 0.60, size: 1.9, color: Theme.heading, duration: 2.5, delay: 0.7),
        StarSpec(id: 47, fx: 0.83, fy: 0.35, size: 1.6, color: Theme.heading, duration: 3.6, delay: 1.7),
        StarSpec(id: 48, fx: 0.89, fy: 0.18, size: 2.2, color: Theme.heading, duration: 2.3, delay: 0.1),
        StarSpec(id: 49, fx: 0.97, fy: 0.38, size: 1.7, color: Theme.heading, duration: 2.9, delay: 2.7),
        StarSpec(id: 50, fx: 0.94, fy: 0.65, size: 1.8, color: Color(hex: 0xD9C27E), duration: 3.3, delay: 0.9),
        StarSpec(id: 51, fx: 0.85, fy: 0.93, size: 1.9, color: Theme.heading, duration: 2.6, delay: 1.4),
        StarSpec(id: 52, fx: 0.73, fy: 0.95, size: 1.5, color: Theme.heading, duration: 3.1, delay: 0.3),
        StarSpec(id: 53, fx: 0.55, fy: 0.94, size: 2.0, color: Theme.heading, duration: 2.4, delay: 2.3),
        StarSpec(id: 54, fx: 0.17, fy: 0.96, size: 1.7, color: Theme.heading, duration: 3.5, delay: 1.0),
        StarSpec(id: 55, fx: 0.02, fy: 0.86, size: 2.1, color: Color(hex: 0x3B82F6), duration: 2.8, delay: 0.5),
    ]

    /// A second, denser layer generated from a fixed-seed LCG — same sky
    /// every launch, no hand-placing 40 more dots.
    private static let extraStars: [StarSpec] = {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat((seed >> 33) % 10_000) / 10_000
        }
        return (36..<80).map { id in
            StarSpec(
                id: id, fx: next(), fy: next(),
                size: 1.3 + next() * 1.2, color: Theme.heading,
                duration: 0, delay: 0
            )
        }
    }()

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Three batches on one shared cycle, phased a third apart:
                // one batch is near peak while the next fades — the sky
                // twinkles in waves instead of breathing as a whole.
                ForEach(Self.stars + Self.extraStars) { star in
                    TwinkleStar(
                        size: star.size,
                        color: star.color,
                        batch: star.id % 3
                    )
                    .position(x: geo.size.width * star.fx, y: geo.size.height * star.fy)
                }

                Comet()
                    .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
            }
        }
    }
}

// MARK: - Solar system

/// Our solar system, politely compressed: the sun, eight planets on faint
/// orbit rings, each turning at its own (slow) period so the arrangement
/// never repeats. Sizes and spacing are legibility-first, not to scale —
/// a true-scale drawing is mostly empty space and four invisible dots.
///
/// Deliberately plain (2026-12-04): every body is a flat dot in its own
/// color — no bands, rings, haze or moon. The same drawing, shrunk to
/// four planets, is the chat's activity indicator (`OrbitIndicator`).
struct SolarSystem: View {

    struct Planet: Identifiable {
        var id: String { name }
        let name: String
        let color: Color
        let size: CGFloat
        let orbit: CGFloat
        /// Seconds per revolution.
        let period: Double
        /// Fixed scatter so the planets don't start in a line.
        let startAngle: Double
    }

    static let sunColor = Color(hex: 0xF5B546)

    static let planets: [Planet] = [
        Planet(name: "Mercury", color: Color(hex: 0xA8A29E), size: 4, orbit: 44, period: 26, startAngle: 40),
        Planet(name: "Venus", color: Color(hex: 0xE8C98E), size: 6, orbit: 62, period: 42, startAngle: 190),
        Planet(name: "Earth", color: Color(hex: 0x3F86D9), size: 6.5, orbit: 82, period: 60, startAngle: 305),
        Planet(name: "Mars", color: Color(hex: 0xD2613A), size: 5, orbit: 102, period: 84, startAngle: 120),
        Planet(name: "Jupiter", color: Color(hex: 0xC98F4C), size: 14, orbit: 130, period: 130, startAngle: 250),
        Planet(name: "Saturn", color: Color(hex: 0xDCC48A), size: 12, orbit: 158, period: 180, startAngle: 15),
        Planet(name: "Uranus", color: Color(hex: 0x8FD3D9), size: 8.5, orbit: 184, period: 240, startAngle: 150),
        Planet(name: "Neptune", color: Color(hex: 0x4F6AE0), size: 8, orbit: 208, period: 300, startAngle: 80),
    ]

    var body: some View {
        OrbitSystem(planets: Self.planets, sunSize: 26, ringWidth: 1, named: true)
            .frame(width: 430, height: 430)
    }
}

/// The activity indicator: the empty state's solar system at icon size —
/// sun, four planets, quick orbits. Drawn with Core Animation, NOT SwiftUI
/// animation (2026-12-19): a `repeatForever` rotation is interpolated on
/// the main thread, so the indicator drove a SwiftUI graph update of the
/// whole chat window every display frame for the length of every turn.
/// CA layers spin in the render server with no per-frame main-thread work.
struct OrbitIndicator: View {
    var size: CGFloat = 30

    var body: some View {
        OrbitIndicatorLayers(size: size)
            .frame(width: size, height: size)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct OrbitIndicatorLayers: NSViewRepresentable {
    let size: CGFloat

    func makeNSView(context: Context) -> OrbitIndicatorView {
        OrbitIndicatorView(size: size)
    }

    func updateNSView(_ view: OrbitIndicatorView, context: Context) {
        view.setSize(size)
    }
}

/// The indicator's layers: rings, sun, and per planet a full-size arm
/// layer spinning about the center with its dot at the orbit radius
/// (the same offset-then-rotate as the SwiftUI drawing).
final class OrbitIndicatorView: NSView {
    private struct Body {
        let hex: UInt32
        let dot: CGFloat
        let orbit: CGFloat
        let period: Double
        let startAngle: Double
    }

    private static let bodies: [Body] = [
        Body(hex: 0xA8A29E, dot: 0.07, orbit: 0.34, period: 1.6, startAngle: 40),
        Body(hex: 0x3F86D9, dot: 0.09, orbit: 0.54, period: 2.7, startAngle: 190),
        Body(hex: 0xD2613A, dot: 0.08, orbit: 0.74, period: 4.1, startAngle: 305),
        Body(hex: 0xC98F4C, dot: 0.12, orbit: 0.93, period: 6.2, startAngle: 120),
    ]

    private var size: CGFloat
    private var rings: [CAShapeLayer] = []

    init(size: CGFloat) {
        self.size = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

    func setSize(_ new: CGFloat) {
        guard new != size else { return }
        size = new
        invalidateIntrinsicContentSize()
        build()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyRingColor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Animations are dropped when a layer tree leaves a window on
        // some paths; rebuilding on re-entry keeps the planets moving.
        if window != nil { build() }
    }

    private func applyRingColor() {
        var color: CGColor = NSColor.clear.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = NSColor(Theme.orbitRing).cgColor
        }
        for ring in rings { ring.strokeColor = color }
    }

    private func build() {
        guard let root = layer else { return }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        rings = []
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        let center = CGPoint(x: size / 2, y: size / 2)
        let r = size / 2
        // Dot sizes hold a readable floor at the smallest sizes.
        func dot(_ fraction: CGFloat) -> CGFloat { max(2, size * fraction) }
        for body in Self.bodies {
            let radius = r * body.orbit
            let ring = CAShapeLayer()
            ring.frame = bounds
            ring.path = CGPath(
                ellipseIn: CGRect(
                    x: center.x - radius, y: center.y - radius,
                    width: radius * 2, height: radius * 2
                ),
                transform: nil
            )
            ring.fillColor = nil
            ring.lineWidth = 0.75
            root.addSublayer(ring)
            rings.append(ring)
        }
        applyRingColor()
        let sunSize = max(4, size * 0.17)
        let sun = CALayer()
        sun.frame = CGRect(
            x: center.x - sunSize / 2, y: center.y - sunSize / 2,
            width: sunSize, height: sunSize
        )
        sun.cornerRadius = sunSize / 2
        sun.backgroundColor = NSColor(hex: 0xF5B546).cgColor
        root.addSublayer(sun)
        for body in Self.bodies {
            let arm = CALayer()
            arm.frame = bounds
            let d = dot(body.dot)
            let planet = CALayer()
            planet.frame = CGRect(
                x: center.x + r * body.orbit - d / 2, y: center.y - d / 2,
                width: d, height: d
            )
            planet.cornerRadius = d / 2
            planet.backgroundColor = NSColor(hex: body.hex).cgColor
            arm.addSublayer(planet)
            // SwiftUI's rotationEffect turns clockwise on screen; layer
            // space here is y-up, where clockwise is a negative angle.
            let start = -body.startAngle * .pi / 180
            arm.transform = CATransform3DMakeRotation(start, 0, 0, 1)
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = start
            spin.toValue = start - 2 * .pi
            spin.duration = body.period
            spin.repeatCount = .infinity
            spin.timingFunction = CAMediaTimingFunction(name: .linear)
            spin.isRemovedOnCompletion = false
            arm.add(spin, forKey: "orbit")
            root.addSublayer(arm)
        }
    }
}

/// Orbit rings, a sun, and one dot per planet — shared by the full
/// system and the indicator.
private struct OrbitSystem: View {
    let planets: [SolarSystem.Planet]
    let sunSize: CGFloat
    let ringWidth: CGFloat
    /// Hover tooltips with the planets' names (the full system only).
    let named: Bool

    var body: some View {
        ZStack {
            ForEach(planets) { planet in
                Circle()
                    .stroke(Theme.orbitRing, lineWidth: ringWidth)
                    .frame(width: planet.orbit * 2, height: planet.orbit * 2)
            }
            Circle()
                .fill(SolarSystem.sunColor)
                .frame(width: sunSize, height: sunSize)
                .allowsHitTesting(false)
            ForEach(planets) { planet in
                OrbitingPlanet(planet: planet, named: named)
            }
        }
    }
}

/// One planet riding its orbit: the offset-then-rotate trick swings the
/// dot around the system's center; linear and forever, at its period.
private struct OrbitingPlanet: View {
    let planet: SolarSystem.Planet
    let named: Bool
    @State private var angle: Double = 0

    var body: some View {
        Circle()
            .fill(planet.color)
            .frame(width: planet.size, height: planet.size)
            .help(named ? planet.name : "")
            .offset(x: planet.orbit)
            .rotationEffect(.degrees(planet.startAngle + angle))
            .onAppear {
                DispatchQueue.main.async {
                    withAnimation(.linear(duration: planet.period).repeatForever(autoreverses: false)) {
                        angle = 360
                    }
                }
            }
    }
}

/// A small lit planet: base color, optional cloud bands, ring, and haze,
/// shaded so the lit face points at `lightFrom`. Used by the onboarding's
/// parallax sky only — the solar system's planets are flat dots.
struct PlanetSphere: View {
    let color: Color
    let size: CGFloat
    /// Cloud bands, top to bottom, in equal stripes.
    var bands: [Color] = []
    var ring: Color? = nil
    /// A soft haze around the limb.
    var atmosphere: Color? = nil
    /// Where the light arrives FROM in this view's frame (screen angles:
    /// 180° is from the left, 90° from below).
    var lightFrom: Angle = .degrees(180)
    /// Turns the surface features (bands, ring) apart from the shading, so
    /// an orbiting planet can hold them still while its frame turns.
    var surfaceTurn: Angle = .zero

    private static let tilt = Angle.degrees(-18)

    var body: some View {
        ZStack {
            if let atmosphere {
                Circle()
                    .fill(atmosphere.opacity(0.4))
                    .frame(width: size * 1.8, height: size * 1.8)
                    .blur(radius: size * 0.32)
            }
            if let ring { ringHalf(ring, front: false) }
            sphere
            if let ring { ringHalf(ring, front: true) }
        }
        .frame(width: size, height: size)
    }

    private var sphere: some View {
        Circle()
            .fill(color)
            .overlay {
                if !bands.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(bands.indices, id: \.self) { index in
                            Rectangle().fill(bands[index])
                        }
                    }
                    .rotationEffect(Self.tilt + surfaceTurn)
                    .clipShape(Circle())
                }
            }
            // Highlight toward the light, limb darkening away from it.
            .overlay {
                Circle().fill(RadialGradient(
                    stops: [
                        .init(color: .white.opacity(0.45), location: 0),
                        .init(color: .white.opacity(0), location: 0.28),
                        .init(color: .black.opacity(0.1), location: 0.55),
                        .init(color: .black.opacity(0.62), location: 1),
                    ],
                    center: litCenter,
                    startRadius: 0,
                    endRadius: size * 0.95
                ))
            }
            .frame(width: size, height: size)
    }

    private var litCenter: UnitPoint {
        let radians = lightFrom.radians
        return UnitPoint(x: 0.5 + 0.3 * cos(radians), y: 0.5 + 0.3 * sin(radians))
    }

    /// The ring in two halves around the body: the far half behind it, the
    /// near half (the lower arc) across its face.
    private func ringHalf(_ color: Color, front: Bool) -> some View {
        ParticleRing(color: color, size: size, front: front)
            .rotationEffect(Self.tilt + surfaceTurn)
    }
}

/// A planetary ring as a disc of dust: a soft blurred haze with a scatter
/// of motes over it and a gap splitting the inner and outer rings. Motes
/// drift around the planet, inner ones faster. Draws one half: `front` is
/// the near (lower) arc that crosses the planet's face.
private struct ParticleRing: View {
    let color: Color
    let size: CGFloat
    let front: Bool

    /// Semi-major radii of the ring's inner and outer edges, and how much
    /// the disc is squashed by the viewing angle.
    private var inner: CGFloat { size * 0.8 }
    private var outer: CGFloat { size * 1.45 }
    private static let flatten: CGFloat = 0.28
    /// The gap, as fractions across the band.
    private static let gap: ClosedRange<CGFloat> = 0.56...0.66

    private struct Mote {
        let angle: Double
        /// 0 at the inner edge, 1 at the outer.
        let band: CGFloat
        let dot: CGFloat
        let alpha: Double
    }

    /// Fixed-seed scatter: the same ring every launch.
    private static let motes: [Mote] = {
        var seed: UInt64 = 0x5A7C_2E91_D3B4_F607
        func next() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((seed >> 33) % 10_000) / 10_000
        }
        var out: [Mote] = []
        while out.count < 260 {
            let band = CGFloat(next())
            let angle = next() * 2 * .pi
            let dot = 0.35 + CGFloat(next()) * 0.75
            let alpha = 0.3 + next() * 0.7
            if gap.contains(band) { continue }
            out.append(Mote(angle: angle, band: band, dot: dot, alpha: alpha))
        }
        return out
    }()

    var body: some View {
        let width = outer * 2 + 4
        let height = outer * 2 * Self.flatten + 4
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, canvas in
                let center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
                // Keep to this half: below the center line is the near side.
                context.clip(to: Path(CGRect(
                    x: 0, y: front ? center.y : 0,
                    width: canvas.width, height: canvas.height / 2
                )))

                // The haze: inner and outer rings as blurred annuli.
                var haze = context
                haze.addFilter(.blur(radius: max(0.6, size * 0.08)))
                for (lo, hi, strength) in [(CGFloat(0), Self.gap.lowerBound, 0.32),
                                           (Self.gap.upperBound, CGFloat(1), 0.22)] {
                    var annulus = Path()
                    annulus.addPath(ellipse(center, radius(lo)))
                    annulus.addPath(ellipse(center, radius(hi)))
                    haze.fill(annulus, with: .color(color.opacity(front ? strength : strength * 0.7)),
                              style: FillStyle(eoFill: true))
                }

                // The motes.
                for mote in Self.motes {
                    let r = radius(mote.band)
                    // Kepler-ish: angular speed falls off with distance.
                    let omega = 0.22 * pow(Double(inner / r), 1.5)
                    let angle = mote.angle + t * omega
                    let point = CGPoint(
                        x: center.x + r * CGFloat(cos(angle)),
                        y: center.y + r * Self.flatten * CGFloat(sin(angle))
                    )
                    let d = mote.dot
                    context.fill(
                        Path(ellipseIn: CGRect(x: point.x - d / 2, y: point.y - d / 2, width: d, height: d)),
                        with: .color(color.opacity(mote.alpha * (front ? 0.95 : 0.6)))
                    )
                }
            }
        }
        .frame(width: width, height: height)
        .allowsHitTesting(false)
    }

    private func radius(_ band: CGFloat) -> CGFloat {
        inner + (outer - inner) * band
    }

    private func ellipse(_ center: CGPoint, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(
            x: center.x - r, y: center.y - r * Self.flatten,
            width: r * 2, height: r * 2 * Self.flatten
        ))
    }
}

// MARK: - Stars

/// A dot that softly brightens and dims on its own rhythm.
private struct TwinkleStar: View {
    let size: CGFloat
    let color: Color
    /// 0–2; batches share an exact phase so each wave moves together.
    let batch: Int

    /// Half-cycle of the shared twinkle (bright→dim); full cycle 3.8s,
    /// batches offset by a third of it.
    private static let halfCycle = 1.9

    @State private var bright = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .opacity(bright ? 0.95 : 0.18)
            .scaleEffect(bright ? 1 : 0.75)
            .onAppear {
                DispatchQueue.main.async {
                    withAnimation(
                        .easeInOut(duration: Self.halfCycle)
                            .repeatForever(autoreverses: true)
                            .delay(Double(batch) * Self.halfCycle * 2 / 3)
                    ) {
                        bright = true
                    }
                }
            }
    }
}

/// A comet that passes through the system every so often: long quiet gaps,
/// then a ~3-second crossing — icy head, glowing coma, fading tail — on a
/// different trajectory (side, height, slope) each time.
private struct Comet: View {
    @State private var progress: CGFloat = 0
    @State private var visible = false
    @State private var startX: CGFloat = -420
    @State private var baseY: CGFloat = -60
    @State private var drop: CGFloat = 90

    private var endX: CGFloat { -startX }

    /// Ice reads bright on the night sky, deeper teal on the daylight one —
    /// the near-white nucleus would vanish on light gray.
    private static let ice = Color(light: 0x4E9AAB, dark: 0x8FD3D9)
    private static let nucleus = Color(light: 0x2E7A8C, dark: 0xD9EEF5)

    var body: some View {
        ZStack {
            // Tail fades away behind the head (which rides at +x).
            Capsule()
                .fill(LinearGradient(
                    colors: [.clear, Self.ice.opacity(0.7)],
                    startPoint: .leading,
                    endPoint: .trailing
                ))
                .frame(width: 72, height: 2)
            // Coma glow, then the icy nucleus.
            Circle()
                .fill(Self.ice.opacity(0.55))
                .frame(width: 8, height: 8)
                .blur(radius: 4)
                .offset(x: 36)
            Circle()
                .fill(Self.nucleus)
                .frame(width: 3.5, height: 3.5)
                .offset(x: 36)
        }
        // Rotation aims local +x along the travel direction, so the head
        // leads and the tail trails whichever way the comet flies.
        .rotationEffect(.radians(Double(atan2(drop, endX - startX))))
        .opacity(visible ? 1 : 0)
        .offset(
            x: startX + (endX - startX) * progress,
            y: baseY + drop * progress
        )
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double.random(in: 12...24)))
                guard !Task.isCancelled else { return }
                startX = Bool.random() ? -420 : 420
                baseY = CGFloat.random(in: -160...80)
                drop = CGFloat.random(in: -50...150)
                withAnimation(.easeIn(duration: 0.25)) { visible = true }
                withAnimation(.linear(duration: 3.0)) { progress = 1 }
                try? await Task.sleep(for: .seconds(2.6))
                withAnimation(.easeOut(duration: 0.35)) { visible = false }
                try? await Task.sleep(for: .seconds(0.4))
                progress = 0
            }
        }
    }
}

// MARK: - Entrance

/// Entrance treatment: fade in while sliding up, on a soft spring, `delay`
/// seconds into the stagger.
private struct Reveal: ViewModifier {
    let on: Bool
    let delay: Double

    func body(content: Content) -> some View {
        content
            .opacity(on ? 1 : 0)
            .offset(y: on ? 0 : 16)
            .animation(.spring(duration: 0.55, bounce: 0.25).delay(delay), value: on)
    }
}

extension View {
    fileprivate func reveal(_ on: Bool, delay: Double) -> some View {
        modifier(Reveal(on: on, delay: delay))
    }
}
