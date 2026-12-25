import SwiftUI

// The app's shared look.
//
// Two layers, as Apple's "Adopting Liquid Glass" describes: content sits on
// plain opaque surfaces (the same fill as an inset-grouped list), and glass
// is kept for the few things that float above content: the banner, the
// search panel, and controls laid over the camera picture or the 3D view.
// Toolbars, sidebars and sheets get glass from the system on iOS 26.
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
    /// How far a panel's header and rows sit in from its edge: 20, as in the
    /// system's inset-grouped lists, so panels line up with Settings and
    /// every other form instead of drifting 4 points left of them.
    static let panelInset: CGFloat = 20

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
    static let dsSpring = Animation.spring(response: 0.32, dampingFraction: 0.86)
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
    /// The surface for content: an opaque grouped-background fill, the same
    /// as a row of an inset-grouped list. No blur, no tint, no border.
    func contentSurface<S: Shape>(in shape: S) -> some View {
        background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
    }

    /// A Liquid Glass surface in `shape` (a material with a light edge before
    /// iOS 26), or an opaque one when Settings asks for solid surfaces.
    /// Only for controls that float over content, never for content itself.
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
            .crispTopEdge()
    }

    /// For full-screen pages: follow the chosen theme even while the screen
    /// behind is off-screen and not updating.
    func followsAppTheme() -> some View {
        modifier(AppThemeFollower())
    }

    /// iOS 26: a firm edge under the top bar once content scrolls beneath
    /// it, so the small title never sits on top of the content.
    @ViewBuilder
    func crispTopEdge() -> some View {
        crispEdges(.top)
    }

    /// iOS 26: firm edges where content scrolls under a bar, instead of the
    /// soft fade that left rows half visible under the sidebar's header and
    /// footer.
    @ViewBuilder
    func crispEdges(_ edges: Edge.Set) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.hard, for: edges)
        } else {
            self
        }
        #else
        self
        #endif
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

    /// A form sheet only as tall as a short form needs (iPadOS 18), so a
    /// few rows don't sit at the top of a mostly empty sheet.
    @ViewBuilder
    func shortFormSheet(height: CGFloat) -> some View {
        if #available(iOS 18.0, *) {
            frame(idealWidth: 540, idealHeight: height)
                .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        } else {
            presentationDetents([.large])
        }
    }

    /// A sheet the size of a page on iPad (iPadOS 18), not the narrow form
    /// sheet, for content that needs room such as a 3D preview.
    @ViewBuilder
    func pageSheet() -> some View {
        if #available(iOS 18.0, *) {
            presentationSizing(.page)
        } else {
            presentationDetents([.large])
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

/// One line that shrinks a little to fit at everyday text sizes; at the
/// accessibility sizes it wraps to two lines at full size instead, since
/// shrinking there undoes the size the person asked for.
private struct OneLineOrWrap: ViewModifier {
    let scale: CGFloat
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        if size.isAccessibilitySize {
            content.lineLimit(2).fixedSize(horizontal: false, vertical: true)
        } else {
            content.lineLimit(1).minimumScaleFactor(scale)
        }
    }
}

extension View {
    func oneLineOrWrap(shrinkingTo scale: CGFloat = 0.85) -> some View {
        modifier(OneLineOrWrap(scale: scale))
    }
}

/// A transition that moves or scales, replaced by a plain fade when motion
/// is reduced (Reduce Motion, the app's Motion setting or Low Power).
private struct DSTransition: ViewModifier {
    let transition: AnyTransition
    var motion = MotionPreference()

    func body(content: Content) -> some View {
        content.transition(motion.reduced ? .opacity : transition)
    }
}

extension View {
    /// `.transition`, but a fade when motion is reduced.
    func dsTransition(_ transition: AnyTransition) -> some View {
        modifier(DSTransition(transition: transition))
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

/// Sinks a little and dims while pressed, and highlights under the iPad
/// pointer, so a tap shows at once. For tiles that act as buttons. Still
/// under Reduce Motion: it only dims.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressableBody(configuration: configuration)
    }

    private struct PressableBody: View {
        let configuration: Configuration
        var motion = MotionPreference()

        var body: some View {
            configuration.label
                .contentShape(.hoverEffect, DS.tile)
                .hoverEffect(.highlight)
                .scaleEffect(configuration.isPressed && !motion.reduced ? 0.97 : 1)
                .opacity(configuration.isPressed ? 0.75 : 1)
                .animation(.spring(response: 0.2, dampingFraction: 0.9), value: configuration.isPressed)
        }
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
    @AppStorage(SettingKey.trueBlack) private var trueBlack = false
    @AppStorage(SettingKey.tintStrength) private var tintStrength = 1.0

    init(tint: Color? = nil) {
        self.tint = tint
    }

    private var color: Color { tint ?? accentChoice.color }

    var body: some View {
        ZStack {
            if trueBlack && scheme == .dark {
                Color.black
            } else {
                Color(uiColor: .systemGroupedBackground)
            }
            if style == .tinted {
                LinearGradient(colors: [color.opacity((scheme == .dark ? 0.16 : 0.10) * min(max(tintStrength, 0.25), 2)), .clear],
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
    /// Send out a ring. Only while a connection is being made, which lasts
    /// seconds; state dots elsewhere stay still and sit next to a text label.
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

/// A state label: the state's colour on its text only. No capsule and no
/// dot, so colour appears in one place and means one thing.
struct StatusBadge: View {
    let text: String
    var tint: Color

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(tint)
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
                // The same grey heading as a grouped form's sections, so
                // every screen labels its blocks one way.
                Text(title).font(.headline).foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, DS.panelInset)
        .padding(.top, 8)
    }
}

extension SectionHeading where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// An error with an optional retry, on a plain surface; the orange icon is
/// the only colour.
struct InlineError: View {
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            // Red, as error banners are; orange stays for "sort out before
            // printing".
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundStyle(.statusRed)
                .accessibilityHidden(true)
            Text(message).font(.callout)
            Spacer(minLength: 0)
            if let retry {
                Button("Try again", action: retry).secondaryActionStyle().controlSize(.small)
            }
        }
        .padding(12)
        .contentSurface(in: DS.tile)
        .transition(.opacity)
    }
}

/// A grey placeholder for loading grids, shaped like a grid item.
struct SkeletonCard: View {
    var imageHeight: CGFloat = 160

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DS.tile.fill(Color.primary.opacity(0.07))
                .frame(height: imageHeight)
            Capsule().fill(Color.primary.opacity(0.08)).frame(height: 11)
            Capsule().fill(Color.primary.opacity(0.06)).frame(width: 110, height: 9)
        }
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

// MARK: - Panels

/// A titled group of rows, drawn like a section of an inset-grouped list:
/// a small header above, rows on one opaque surface. Rows pad themselves,
/// so a picture can run edge to edge. This replaces floating cards: content
/// is grouped by meaning, not boxed one item at a time.
struct Panel<Content: View, Trailing: View>: View {
    var title: String?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.headline).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    trailing.font(.subheadline)
                }
                .padding(.horizontal, DS.panelInset)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentSurface(in: DS.card)
                .clipShape(DS.card)
        }
    }
}

extension Panel where Trailing == EmptyView {
    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, trailing: { EmptyView() }, content: content)
    }
}

/// The hairline between two rows of a panel, inset to the text like a list's.
/// Rows with a 22-point icon and 10 points of spacing start their text at
/// `DS.panelInset + 32`; use `RowDivider.iconRow` for those.
struct RowDivider: View {
    static let iconRow = DS.panelInset + 32
    var inset: CGFloat = DS.panelInset
    var body: some View { Divider().padding(.leading, inset) }
}

/// Padding for one row of a panel, following Settings › Appearance › Density.
struct PanelRowPadding: ViewModifier {
    var density = DensityPreference()
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, DS.panelInset)
            .padding(.vertical, density.value.rowPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func panelRow() -> some View { modifier(PanelRowPadding()) }
}

/// One reading: a label on the left, the value and a note on the right.
/// Digits are tabular so a changing number doesn't shift the row.
struct ReadingRow: View {
    let title: String
    var icon: String?
    let value: String
    var detail: String?
    /// The number behind `value`, so digits roll when it changes.
    var numeric: Double?
    /// Shows the up-and-down chevron of a pop-up menu: the row opens one.
    var tappable = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let icon {
                Image(systemName: icon)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
            }
            Text(title)
            Spacer(minLength: 12)
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .contentTransition(.interpolate)
            }
            Text(value)
                .font(.body.weight(.medium).monospacedDigit())
                .foregroundStyle(.primary)
                .contentTransition(numeric.map { ContentTransition.numericText(value: $0) } ?? .interpolate)
                .animation(.dsSpring, value: value)
            if tappable {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.primary)
        .frame(minHeight: tappable ? 28 : nil)
        .panelRow()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A label and its value, as LabeledContent shows them in a list.
struct InfoRow: View {
    let title: String
    var icon: String?
    let value: String?
    /// Colors the value when it needs attention (a missing SD card).
    var tint: Color? = nil
    /// A trailing chevron: the row opens another page.
    var chevron = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let icon {
                Image(systemName: icon)
                    .foregroundStyle(tint ?? .secondary)
                    .frame(width: 22)
            }
            Text(title)
            Spacer(minLength: 12)
            Text(value ?? "–")
                .foregroundStyle(tint ?? .secondary)
                .fontWeight(tint == nil ? nil : .medium)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .panelRow()
        .accessibilityElement(children: .combine)
    }
}

/// One figure in a summary strip: a small label, the number, a note.
struct Metric: View {
    let title: String
    let value: String
    var detail: String?
    var numeric: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .contentTransition(numeric.map { ContentTransition.numericText(value: $0) } ?? .interpolate)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelRow()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Empty states

/// Shows `empty` in place of the screen's content when there's nothing to
/// list, inside its own scroll view, so pulling down moves the message with
/// the title like any other page instead of leaving it pinned in place.
struct EmptyStateModifier<Empty: View>: ViewModifier {
    let isEmpty: Bool
    let empty: Empty

    func body(content: Content) -> some View {
        if isEmpty {
            ScrollView {
                empty
                    .frame(maxWidth: .infinity)
                    .containerRelativeFrame(.vertical)
            }
            .scrollBounceBehavior(.always)
            .screenBackground()
        } else {
            content
        }
    }
}

extension View {
    func emptyState<Empty: View>(_ isEmpty: Bool, @ViewBuilder _ empty: () -> Empty) -> some View {
        modifier(EmptyStateModifier(isEmpty: isEmpty, empty: empty()))
    }

    /// A centred block (a picker or a waiting message) that still scrolls
    /// and bounces with the page when pulled.
    func scrollsAsPage() -> some View {
        ScrollView {
            self.frame(maxWidth: .infinity).containerRelativeFrame(.vertical)
        }
        .scrollBounceBehavior(.always)
    }
}

/// A tapped icon gives one small bounce, the system's own symbol effect as
/// Apple's apps use it, so a tap visibly lands. Nothing moves under Reduce
/// Motion or the app's reduced motion setting.
struct TapBounce<Trigger: Equatable>: ViewModifier {
    let trigger: Trigger
    var motion = MotionPreference()

    func body(content: Content) -> some View {
        if motion.reduced {
            content
        } else {
            content.symbolEffect(.bounce, options: .nonRepeating, value: trigger)
        }
    }
}

extension View {
    /// One small bounce of this view's symbol each time `trigger` changes.
    func tapBounce<T: Equatable>(_ trigger: T) -> some View {
        modifier(TapBounce(trigger: trigger))
    }
}


/// Applies Settings › Appearance › Theme to a full-screen page. The page
/// covers the root view, which doesn't update while hidden, so the page
/// reads the setting itself.
private struct AppThemeFollower: ViewModifier {
    @AppStorage(PrefKey.theme) private var theme = AppTheme.dark

    func body(content: Content) -> some View {
        content.preferredColorScheme(theme.colorScheme)
    }
}
