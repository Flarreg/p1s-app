import SwiftUI

/// The one full-screen layout every critical warning uses: a printer
/// problem that can damage it, failure detection seeing a print go wrong,
/// and starting a print past a critical problem. Plain on purpose, like a
/// system alert made big: a red rule across the top, what kind of warning
/// it is, the problem as a large title, the facts under it, and the safe
/// choice as the first button at the bottom. Text keeps to a readable
/// width in the middle of a full-screen iPad.
struct WarningScreen<Content: View, Actions: View>: View {
    /// The small red line above the title, such as "Critical problem".
    let kind: String
    let icon: String
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    static var width: CGFloat { 640 }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.statusRed)
                .frame(height: 4)
                .accessibilityHidden(true)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(kind, systemImage: icon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.statusRed)
                        Text(title)
                            .font(.largeTitle.weight(.bold))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        if let subtitle {
                            Text(subtitle)
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    content
                }
                .frame(maxWidth: Self.width, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.top, 32)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            // Shows the scroll bar for a moment when the warning opens, so
            // steps that run past the pinned buttons read as more to see.
            .scrollIndicatorsFlash(onAppear: true)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 10) { actions }
                    .controlSize(.large)
                    .frame(maxWidth: Self.width)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity)
                    // The page's own colour, not a grey bar: no slab under
                    // the buttons when nothing scrolls, and text that does
                    // scroll goes under them cleanly.
                    .background(Color(uiColor: .systemBackground))
            }
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }
}
