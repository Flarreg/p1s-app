import SwiftUI

// The app's shared look.
//
// Liquid Glass (iOS 26) is used when the app is built with the iOS 26 SDK
// (Xcode 26, Swift 6.2) and runs on iOS/iPadOS 26. Older SDKs compile the
// fallback only, and older systems get a material with a light edge, so the
// same code builds with Xcode 16 and runs on iOS 17.

enum DS {
    static let cardRadius: CGFloat = 22
    static let tileRadius: CGFloat = 18
    static let spacing: CGFloat = 16

    /// True when this build has the iOS 26 SDK and is running on iOS 26.
    static var hasLiquidGlass: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    static var card: RoundedRectangle { RoundedRectangle(cornerRadius: cardRadius, style: .continuous) }
    static var tile: RoundedRectangle { RoundedRectangle(cornerRadius: tileRadius, style: .continuous) }
}

extension Animation {
    /// Default motion for layout and state changes.
    static let dsSpring = Animation.spring(response: 0.45, dampingFraction: 0.84)
    /// Quick, slightly bouncy feedback for taps and badges.
    static let dsPop = Animation.spring(response: 0.3, dampingFraction: 0.62)
}

#if compiler(>=6.2)
@available(iOS 26.0, *)
private func makeGlass(tint: Color?, interactive: Bool) -> Glass {
    var glass = Glass.regular
    if let tint { glass = glass.tint(tint) }
    if interactive { glass = glass.interactive() }
    return glass
}
#endif

extension View {
    /// A Liquid Glass surface in `shape`, or a material with a light edge before iOS 26.
    @ViewBuilder
    func glassSurface<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            glassEffect(makeGlass(tint: tint, interactive: interactive), in: shape)
        } else {
            materialSurface(in: shape, tint: tint)
        }
        #else
        materialSurface(in: shape, tint: tint)
        #endif
    }

    /// The pre-iOS 26 surface: regular material, a faint tint, a hairline highlight and a soft shadow.
    func materialSurface<S: Shape>(in shape: S, tint: Color? = nil) -> some View {
        background {
            ZStack {
                shape.fill(.regularMaterial)
                if let tint { shape.fill(tint.opacity(0.12)) }
            }
        }
        .overlay {
            shape.stroke(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.04)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing),
                         lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
    }

    /// The main action on a screen: prominent glass, or bordered prominent before iOS 26.
    @ViewBuilder
    func primaryActionStyle() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
        #else
        buttonStyle(.borderedProminent)
        #endif
    }

    /// Secondary actions: clear glass, or bordered before iOS 26.
    @ViewBuilder
    func secondaryActionStyle() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
        #else
        buttonStyle(.bordered)
        #endif
    }

    /// The moving tinted backdrop behind a screen. Glass needs something
    /// behind it to bend; a flat background makes it look grey.
    func screenBackground(tint: Color = .accentColor) -> some View {
        scrollContentBackground(.hidden)
            .background { AmbientBackground(tint: tint) }
    }

    /// Cards ease in and settle as they scroll into view.
    func scrollReveal() -> some View {
        scrollTransition(.interactive, axis: .vertical) { content, phase in
            content
                .scaleEffect(phase.isIdentity ? 1 : 0.94)
                .opacity(phase.isIdentity ? 1 : 0.5)
                .blur(radius: phase.isIdentity ? 0 : 2)
        }
    }

    /// A light sweep across placeholders while content loads.
    func shimmer(_ active: Bool = true) -> some View {
        modifier(Shimmer(active: active))
    }

    /// Rotates an SF Symbol while `active` (iOS 18+); no motion before that.
    @ViewBuilder
    func spinningSymbol(_ active: Bool) -> some View {
        if #available(iOS 18.0, *) {
            symbolEffect(.rotate, isActive: active)
        } else {
            self
        }
    }

    /// A slow "breathing" symbol while `active`: breathe on iOS 18, pulse on 17.
    @ViewBuilder
    func breathingSymbol(_ active: Bool) -> some View {
        if #available(iOS 18.0, *) {
            symbolEffect(.breathe, isActive: active)
        } else {
            symbolEffect(.pulse, isActive: active)
        }
    }

    /// Zoom from a tapped tile into the sheet it opens (iOS 18+).
    @ViewBuilder
    func zoomSource<ID: Hashable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func zoomDestination<ID: Hashable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}

/// Groups glass shapes so they blend and morph into each other (iOS 26).
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Scales down a little while pressed. For tiles and cards that act as buttons.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.02 : 0)
            .animation(.dsPop, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableStyle {
    static var pressable: PressableStyle { PressableStyle() }
}

/// A slowly drifting mesh of the accent colour behind each screen.
struct AmbientBackground: View {
    var tint: Color = .accentColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
            if #available(iOS 18.0, *) {
                TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { context in
                    let t = Float(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000))
                    MeshGradient(width: 3, height: 3, points: Self.points(at: reduceMotion ? 0 : t), colors: colors)
                }
            } else {
                RadialGradient(colors: [tint.opacity(strength), .clear], center: .topLeading,
                               startRadius: 0, endRadius: 650)
                RadialGradient(colors: [Color.indigo.opacity(strength * 0.6), .clear], center: .bottomTrailing,
                               startRadius: 0, endRadius: 750)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: tint)
    }

    private var strength: Double { scheme == .dark ? 0.32 : 0.2 }

    private var colors: [Color] {
        let a = strength
        return [tint.opacity(a), .clear, Color.cyan.opacity(a * 0.5),
                .clear, tint.opacity(a * 0.45), .clear,
                Color.indigo.opacity(a * 0.6), .clear, tint.opacity(a * 0.75)]
    }

    private static func points(at t: Float) -> [SIMD2<Float>] {
        func wave(_ k: Float) -> Float { 0.5 + 0.12 * sin(t * 0.22 + k) }
        return [
            [0, 0], [wave(0), 0], [1, 0],
            [0, wave(1.7)], [wave(2.9), wave(4.1)], [1, wave(5.3)],
            [0, 1], [wave(6.5), 1], [1, 1],
        ]
    }
}

private struct Shimmer: ViewModifier {
    var active: Bool
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay {
            if active && !reduceMotion {
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(0.35), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.5)
                        .offset(x: phase * geo.size.width * 1.5)
                }
                .mask(content)
                .allowsHitTesting(false)
                .onAppear {
                    phase = -1
                    withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1 }
                }
            }
        }
    }
}

/// A small dot that sends out a ring while `active` (connection, live camera, printing).
struct PulsingDot: View {
    let color: Color
    var active = true
    var size: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .background {
                if active && !reduceMotion {
                    Circle()
                        .fill(color)
                        .phaseAnimator([false, true]) { ring, expanded in
                            ring.scaleEffect(expanded ? 2.8 : 1).opacity(expanded ? 0 : 0.55)
                        } animation: { expanded in
                            expanded ? .easeOut(duration: 1.3) : .linear(duration: 0.01)
                        }
                }
            }
            .accessibilityHidden(true)
    }
}

/// A state label: coloured text on a faint capsule, with an optional live dot.
struct StatusBadge: View {
    let text: String
    var tint: Color
    var live = false

    var body: some View {
        HStack(spacing: 6) {
            if live { PulsingDot(color: tint, size: 6) }
            Text(text).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .foregroundStyle(tint)
        .background(tint.opacity(0.16), in: Capsule())
        .contentTransition(.interpolate)
        .animation(.dsSpring, value: text)
    }
}

/// A screen section heading with an optional trailing control.
struct SectionHeading<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.bold))
                if let subtitle {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            trailing
        }
        .padding(.top, 4)
    }
}

extension SectionHeading where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// An error with an optional retry, in a tinted card.
struct InlineError: View {
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .symbolEffect(.bounce, value: message)
            Text(message).font(.callout)
            Spacer(minLength: 0)
            if let retry {
                Button("Try again", action: retry).secondaryActionStyle().controlSize(.small)
            }
        }
        .padding(14)
        .glassSurface(in: DS.tile, tint: .orange.opacity(0.3))
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// A grey placeholder card for loading grids.
struct SkeletonCard: View {
    var imageHeight: CGFloat = 160

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.07))
                .frame(height: imageHeight)
            Capsule().fill(Color.primary.opacity(0.08)).frame(height: 12)
            Capsule().fill(Color.primary.opacity(0.06)).frame(width: 110, height: 10)
            Capsule().fill(Color.primary.opacity(0.07)).frame(height: 34)
        }
        .padding(12)
        .shimmer()
        .glassSurface(in: DS.card)
        .accessibilityHidden(true)
    }
}

/// Download → slice → check → save, with the current step moving.
struct StageTrack: View {
    let stage: PrepareStage

    private var index: Int {
        switch stage {
        case .downloading, .unpacking: 0
        case .slicing: 1
        case .checking: 2
        case .saving: 3
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .symbolEffect(.pulse, isActive: true)
                    .contentTransition(.symbolEffect(.replace))
                Text(stage.label)
                    .contentTransition(.interpolate)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tint)
            HStack(spacing: 4) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule()
                        .fill(i <= index ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.12)))
                        .frame(height: 5)
                        .shimmer(i == index)
                }
            }
        }
        .animation(.dsSpring, value: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stage.label)
    }

    private var icon: String {
        switch stage {
        case .downloading: "arrow.down.circle"
        case .unpacking: "shippingbox"
        case .slicing: "square.stack.3d.up"
        case .checking: "checkmark.shield"
        case .saving: "tray.and.arrow.down"
        }
    }
}
