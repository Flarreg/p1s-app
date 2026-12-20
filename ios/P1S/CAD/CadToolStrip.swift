import SwiftUI

// The CAD tools, each with a name under its symbol and a one-line
// description, in a strip along the top of the viewport. The tools that fit
// what is selected come first, so a selected edge offers Fillet and Chamfer
// and a selected flat face offers a sketch on it. Every tool can also be
// found by name from Find Tool.

extension NewFeature {
    /// What the tool does, in one line.
    var summary: String {
        switch self {
        case .extrude: "Pull a sketch region straight out into a solid, or cut it into one."
        case .revolve: "Spin a sketch region around an axis into a solid."
        case .sweep: "Move a sketch region along a path to make a solid."
        case .loft: "Blend between regions in two or more sketches."
        case .hole: "Drill a plain, counterbored or countersunk hole into a face."
        case .thread: "Model a screw thread on a shaft or inside a hole."
        case .rib: "Add a thin wall from a sketch line to support a part."
        case .fillet: "Round the selected edges."
        case .chamfer: "Bevel the selected edges."
        case .shell: "Hollow a body out, leaving walls of a set thickness."
        case .draft: "Tilt faces so a part comes out of a mould."
        case .pushPull: "Move a face in or out to change a body's size."
        case .pattern: "Repeat features or bodies in a row, grid or circle."
        case .mirror: "Copy features or bodies to the other side of a plane."
        case .combine: "Join, cut or intersect bodies."
        case .split: "Cut a body in two with a plane or face."
        case .move: "Move, turn or copy bodies."
        case .box: "A box of a set width, depth and height."
        case .cylinder: "A cylinder of a set diameter and height."
        case .sphere: "A sphere of a set diameter."
        case .cone: "A cone or truncated cone."
        case .torus: "A ring with a round cross-section."
        case .coil: "A spring: a wire wound around an axis."
        case .plane: "A reference plane to sketch on, offset or angled."
        case .joint: "Fix one body against another, or let it slide or turn."
        case .sheetMetal: "A flat plate with bent flanges, and its flat pattern."
        case .surfaceExtrude: "Pull a sketch curve out into a thin surface."
        case .surfaceRevolve: "Spin a sketch curve into a surface."
        case .surfaceLoft: "Blend a surface between curves."
        case .patch: "Fill an opening bounded by edges with a surface."
        case .sew: "Join surfaces along their edges, into a solid if they close."
        case .thicken: "Give a surface a thickness to make a solid."
        }
    }

    /// The group a tool sits in, in Find Tool and the More menu.
    var group: String {
        switch self {
        case .extrude, .revolve, .sweep, .loft, .hole, .thread, .rib: "Create"
        case .box, .cylinder, .sphere, .cone, .torus, .coil: "Primitives"
        case .fillet, .chamfer, .shell, .draft, .pushPull, .split, .combine, .move: "Modify"
        case .pattern, .mirror: "Pattern"
        case .surfaceExtrude, .surfaceRevolve, .surfaceLoft, .patch, .sew, .thicken: "Surface"
        case .sheetMetal: "Sheet metal"
        case .plane, .joint: "Construct"
        }
    }

    static let groups = ["Create", "Modify", "Pattern", "Primitives", "Surface", "Sheet metal", "Construct"]
}

/// One tool: its symbol with the name under it, a fixed width so the strip
/// reads as a row of equal buttons.
private struct ToolButton: View {
    let title: String
    let symbol: String
    var help: String = ""
    var on = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .regular))
                    .frame(height: 22)
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(width: 64, height: 46)
            .contentShape(Rectangle())
            .background(on ? Color.appAccent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .foregroundStyle(on ? Color.appAccent : Color.primary)
        }
        .buttonStyle(.plain)
        .help(help.isEmpty ? title : help)
        .accessibilityLabel(title)
        .accessibilityHint(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct CadToolStrip: View {
    let store: CadStore
    @Binding var measuring: Bool
    @Binding var sectionOn: Bool
    let sketchPlane: PlaneRef?
    @State private var finding = false
    /// How wide the strip is, so it shows only the tools that fit whole;
    /// the rest are a tap away under More.
    @State private var width: CGFloat = 1200

    private var editing: Bool { store.edit != nil }

    /// Tools for what is selected now, shown first.
    private var contextual: [NewFeature] {
        let picks = store.selection
        if picks.contains(where: { if case .edge = $0 { true } else { false } }) { return [.fillet, .chamfer] }
        if picks.contains(where: { if case .face = $0 { true } else { false } }) { return [.pushPull, .shell, .draft, .hole, .thread] }
        if picks.contains(where: { if case .region = $0 { true } else { false } }) { return [.extrude, .revolve, .sweep] }
        if picks.contains(where: { if case .body = $0 { true } else { false } }) { return [.move, .pattern, .mirror, .combine] }
        return []
    }

    private let everyday: [NewFeature] = [.extrude, .revolve, .hole, .fillet, .chamfer, .shell, .pattern, .mirror, .combine]

    var body: some View {
        HStack(spacing: 0) {
            scrolling
            // More, Find, Measure and Section stay put at the right end, so
            // the way to every other tool is always in view.
            HStack(spacing: 2) {
                Divider().frame(height: 34).padding(.trailing, 4)
                Menu {
                    ForEach(NewFeature.groups, id: \.self) { g in
                        Section(g) {
                            ForEach(NewFeature.allCases.filter { $0.group == g }) { f in
                                Button { store.start(f) } label: { Label(f.title, systemImage: f.symbol) }
                            }
                        }
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "ellipsis.circle").font(.system(size: 17)).frame(height: 22)
                        Text("More").font(.caption).minimumScaleFactor(0.85).lineLimit(1)
                    }
                    .frame(width: 64, height: 46)
                    .foregroundStyle(Color.primary)
                }
                .disabled(editing)
                .accessibilityLabel("More tools")
                ToolButton(title: "Find tool", symbol: "magnifyingglass", help: "Find any tool by name") { finding = true }
                    .disabled(editing)
                    .popover(isPresented: $finding) { ToolFinder(store: store) }
                divider
                ToolButton(title: "Measure", symbol: "ruler", help: "Tap faces or edges to measure distances and angles", on: measuring) {
                    measuring.toggle()
                }
                ToolButton(title: "Section", symbol: "square.split.diagonal", help: "Cut the view open along a plane", on: sectionOn) {
                    sectionOn.toggle()
                }
            }
            .padding(.trailing, 8)
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// The everyday tools that fit beside Sketch, the selection's tools and
    /// the fixed buttons on the right (about 66 points each).
    private var fitting: [NewFeature] {
        let rest = everyday.filter { !contextual.contains($0) }
        let button: CGFloat = 66
        // Find, More, Measure, Section, the dividers, Sketch and padding.
        let pinned: CGFloat = 374
        let selectionTools: CGFloat = contextual.isEmpty ? 0 : CGFloat(contextual.count) * button + 10
        let free: CGFloat = max(0, width - pinned - selectionTools)
        let room = Int(free / button)
        return Array(rest.prefix(max(room, 2)))
    }

    private var scrolling: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ToolButton(title: sketchPlane == nil ? "Sketch" : "Sketch on face", symbol: "pencil.and.outline",
                           help: sketchPlane == nil
                               ? "Draw a 2D sketch on the top plane. Select a flat face first to sketch on it."
                               : "Draw a 2D sketch on the selected face or plane.") {
                    store.newSketch(on: sketchPlane ?? PlaneRef(base: .xy))
                }
                .disabled(editing)
                divider
                if !contextual.isEmpty {
                    ForEach(contextual) { tool($0) }
                    divider
                }
                ForEach(fitting) { tool($0) }
            }
            .padding(.leading, 8)
            .padding(.trailing, 28)
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        .mask {
            HStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .leading, endPoint: .trailing).frame(width: 24)
            }
        }
    }

    private func tool(_ f: NewFeature) -> some View {
        let missing = missingInput(f)
        return ToolButton(title: f.title, symbol: f.symbol, help: missing ?? f.summary) { store.start(f) }
            .disabled(editing || missing != nil)
    }

    /// Why a tool can't start yet, or nil when it can. Fillet on an empty
    /// part only leads to an inspector with nothing to pick.
    private func missingInput(_ f: NewFeature) -> String? {
        switch f {
        case .extrude, .revolve, .sweep, .loft:
            store.scene.sketches.isEmpty ? "Draw a sketch first, then \(f.title.lowercased()) it." : nil
        case .hole, .thread, .fillet, .chamfer, .shell, .draft, .pushPull, .pattern, .mirror, .combine, .move:
            store.scene.bodies.isEmpty ? "Make a body first. Start with Sketch, then Extrude." : nil
        default:
            nil
        }
    }

    private var divider: some View {
        Divider().frame(height: 34).padding(.horizontal, 4)
    }
}

/// Every tool, searchable by name or by what it does.
private struct ToolFinder: View {
    let store: CadStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var matches: [NewFeature] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return NewFeature.allCases }
        return NewFeature.allCases.filter { "\($0.title) \($0.summary) \($0.group)".lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(NewFeature.groups, id: \.self) { g in
                    let tools = matches.filter { $0.group == g }
                    if !tools.isEmpty {
                        Section(g) {
                            ForEach(tools) { f in
                                Button {
                                    dismiss()
                                    store.start(f)
                                } label: {
                                    Label {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(f.title).foregroundStyle(.primary)
                                            Text(f.summary).font(.footnote).foregroundStyle(.secondary)
                                        }
                                    } icon: {
                                        Image(systemName: f.symbol)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Tool name or what it does")
            .navigationTitle("Find tool")
            .navigationBarTitleDisplayMode(.inline)
            .overlay {
                if matches.isEmpty { ContentUnavailableView.search(text: query) }
            }
        }
        .frame(minWidth: 380, minHeight: 520)
    }
}
