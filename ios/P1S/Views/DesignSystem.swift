import SwiftUI

// The app's shared look.
//
// Liquid Glass (iOS 26) is used when the app is built with the iOS 26 SDK
// (Xcode 26, Swift 6.2) and runs on iOS/iPadOS 26. Older SDKs compile the
// fallback only, and older systems get a material with a light edge, so the
// same code builds with Xcode 16 and runs on iOS 17.

enum DS {
    // Three radii, nested: a tile sits in a card's padding, an image or
    // swatch sits inside a tile. Nothing else uses a corner radius.
    static let cardRadius: CGFloat = 20
    static let tileRadius: CGFloat = 14
    static let innerRadius: CGFloat = 10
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
    static var inner: RoundedRectangle { RoundedRectangle(cornerRadius: innerRadius, style: .continuous) }
}

extension Animation {
    /// Default motion for layout and state changes.
    static let dsSpring = Animation.spring(response: 0.45, dampingFraction: 0.84)
    /// Quick, critically damped feedback for presses. No overshoot.
    static let dsPop = Animation.spring(response: 0.25, dampingFraction: 0.9)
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

/// The surface behind cards and tiles, following Settings › Appearance › Surfaces.
private struct SurfaceModifier<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool
    var effects = EffectsPreference()

    init(shape: S, tint: Color?, interactive: Bool) {
        self.shape = shape
        self.tint = tint
        self.interactive = interactive
    }

    func body(content: Content) -> some View {
        if effects.solidSurfaces {
            content.solidSurface(in: shape, tint: tint)
        } else {
            glass(content)
        }
    }

    @ViewBuilder
    private func glass(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.glassEffect(makeGlass(tint: tint, interactive: interactive), in: shape)
        } else {
            content.materialSurface(in: shape, tint: tint)
        }
        #else
        content.materialSurface(in: shape, tint: tint)
        #endif
    }
}

extension View {
    /// A Liquid Glass surface in `shape` (a material with a light edge before
    /// iOS 26), or an opaque one when Settings asks for solid surfaces.
    func glassSurface<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(SurfaceModifier(shape: shape, tint: tint, interactive: interactive))
    }

    /// Opaque grouped-background fill with a hairline: easier to read, no blur.
    func solidSurface<S: Shape>(in shape: S, tint: Color? = nil) -> some View {
        background {
            ZStack {
                shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
                if let tint { shape.fill(tint.opacity(0.08)) }
            }
        }
        .overlay { shape.stroke(Color.primary.opacity(0.08), lineWidth: 1).allowsHitTesting(false) }
    }

    /// The pre-iOS 26 surface: regular material, a faint tint and a hairline
    /// separator. No shadow: depth comes from the material, as in system apps.
    func materialSurface<S: Shape>(in shape: S, tint: Color? = nil) -> some View {
        background {
            ZStack {
                shape.fill(.regularMaterial)
                if let tint { shape.fill(tint.opacity(0.10)) }
            }
        }
        .overlay {
            shape.stroke(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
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

    /// The backdrop behind a screen (Settings › Appearance › Background):
    /// the system grouped background, or the same with a faint wash of one
    /// colour at the top. `nil` uses the chosen accent colour.
    func screenBackground(tint: Color? = nil) -> some View {
        scrollContentBackground(.hidden)
            .background { AmbientBackground(tint: tint) }
    }

    /// Haptic feedback that honours Settings › Appearance › Haptics.
    func dsHaptic<T: Equatable>(_ feedback: SensoryFeedback, trigger: T,
                                when condition: @escaping (T, T) -> Bool = { _, _ in true }) -> some View {
        modifier(HapticModifier(trigger: trigger) { old, new in condition(old, new) ? feedback : nil })
    }

    /// Haptic feedback chosen per change, honouring the Haptics setting.
    func dsHaptic<T: Equatable>(trigger: T, _ feedback: @escaping (T, T) -> SensoryFeedback?) -> some View {
        modifier(HapticModifier(trigger: trigger, feedback: feedback))
    }

    /// Rotates an SF Symbol while `active` (iOS 18+), for things that really
    /// turn, like a running fan; still when motion is reduced.
    func spinningSymbol(_ active: Bool) -> some View {
        modifier(SpinningSymbol(active: active))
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

/// True when the system's Reduce Motion is on or Settings › Appearance ›
/// Motion is Reduced. Every looping animation checks this.
struct MotionPreference: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var system
    @AppStorage(PrefKey.motion) private var level = MotionLevel.full
    @AppStorage(PrefKey.lowPowerEffects) private var lowPowerEffects = true
    var reduced: Bool {
        system || level == .reduced || (lowPowerEffects && PowerState.shared.lowPower)
    }
}

/// Whether cards and bars draw as opaque fills instead of glass. Glass blurs
/// what is behind it every frame, the most GPU-heavy thing on screen, so it
/// gives way to solid fills when the person picks Solid, when the system's
/// Reduce Transparency is on, or in Low Power Mode if Settings › Performance
/// allows it.
struct EffectsPreference: DynamicProperty {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage(PrefKey.surface) private var style = SurfaceStyle.glass
    @AppStorage(PrefKey.lowPowerEffects) private var lowPowerEffects = true
    var solidSurfaces: Bool {
        style == .solid || reduceTransparency || (lowPowerEffects && PowerState.shared.lowPower)
    }
}

/// Settings › Appearance › Density, for views constructed from other files
/// (a private @AppStorage there would make their memberwise init private).
struct DensityPreference: DynamicProperty {
    @AppStorage(PrefKey.density) private var stored = Density.comfortable
    var value: Density { stored }
}

private struct SpinningSymbol: ViewModifier {
    let active: Bool
    var motion = MotionPreference()

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.symbolEffect(.rotate, isActive: active && !motion.reduced)
        } else {
            content
        }
    }
}

private struct HapticModifier<T: Equatable>: ViewModifier {
    let trigger: T
    let feedback: (T, T) -> SensoryFeedback?
    @AppStorage(PrefKey.haptics) private var enabled = true

    init(trigger: T, feedback: @escaping (T, T) -> SensoryFeedback?) {
        self.trigger = trigger
        self.feedback = feedback
    }

    func body(content: Content) -> some View {
        content.sensoryFeedback(trigger: trigger) { old, new in
            enabled ? feedback(old, new) : nil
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

/// Scales down a little while pressed, and highlights under the iPad
/// pointer. For tiles and cards that act as buttons.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.hoverEffect, DS.tile)
            .hoverEffect(.highlight)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.02 : 0)
            .animation(.dsPop, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableStyle {
    static var pressable: PressableStyle { PressableStyle() }
}

/// The screen backdrop: the system grouped background, optionally with a
/// still wash of one colour fading out from the top (Settings › Appearance ›
/// Background). One hue only, no motion.
struct AmbientBackground: View {
    /// `nil`: the accent colour from Settings.
    var tint: Color?
    @Environment(\.colorScheme) private var scheme
    @AppStorage(PrefKey.background) private var style = BackgroundStyle.plain
    @AppStorage(PrefKey.accent) private var accentChoice = AccentChoice.blue

    init(tint: Color? = nil) {
        self.tint = tint
    }

    private var color: Color { tint ?? accentChoice.color }

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
            if style == .tinted {
                LinearGradient(colors: [color.opacity(scheme == .dark ? 0.16 : 0.10), .clear],
                               startPoint: .top, endPoint: .center)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.4), value: color)
    }
}

/// A small state dot. It sends out a ring only while `active`.
struct PulsingDot: View {
    let color: Color
    /// Send out a ring. Only for something live right now (the camera feed);
    /// state dots elsewhere stay still and sit next to a text label.
    var active = false
    var size: CGFloat = 8
    var motion = MotionPreference()
    private var reduceMotion: Bool { motion.reduced }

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
            if live { PulsingDot(color: tint, active: true, size: 6) }
            Text(text).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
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
            Text(message).font(.callout)
            Spacer(minLength: 0)
            if let retry {
                Button("Try again", action: retry).secondaryActionStyle().controlSize(.small)
            }
        }
        .padding(12)
        .glassSurface(in: DS.tile, tint: .orange.opacity(0.3))
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// A grey placeholder card for loading grids.
struct SkeletonCard: View {
    var imageHeight: CGFloat = 160

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DS.inner.fill(Color.primary.opacity(0.07))
                .frame(height: imageHeight)
            Capsule().fill(Color.primary.opacity(0.08)).frame(height: 12)
            Capsule().fill(Color.primary.opacity(0.06)).frame(width: 110, height: 10)
            Capsule().fill(Color.primary.opacity(0.07)).frame(height: 34)
        }
        .padding(12)
        .glassSurface(in: DS.card)
        .accessibilityHidden(true)
    }
}

/// Download → slice → check → save, with the current step moving.
struct StageTrack: View {
    let stage: PrepareStage

    private var index: Int {
        switch stage {
        case .downloading, .unpacking, .converting: 0
        case .slicing: 1
        case .checking: 2
        case .saving: 3
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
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
                        .frame(height: 4)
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
        case .converting: "arrow.triangle.2.circlepath"
        case .slicing: "square.stack.3d.up"
        case .checking: "checkmark.shield"
        case .saving: "tray.and.arrow.down"
        }
    }
}
