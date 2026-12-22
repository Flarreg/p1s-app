import SwiftUI

// The full-screen sketch editor: the canvas, a tool rail down the left, a
// bar along the top with the sketch's state, and a small panel for whatever
// is selected.

struct SketchEditorView: View {
    @Bindable var model: SketchEditorModel
    let store: CadStore
    @State private var fitRequest = 0
    @State private var patternKind: SketchPatternKind?
    @State private var patternCount = 4.0
    @State private var patternDX = 20.0
    @State private var patternDY = 0.0
    @State private var patternAngle = 360.0
    @State private var dimensionText = ""
    @FocusState private var dimensionFocused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            SketchCanvas(model: model, fitRequest: fitRequest)
                .ignoresSafeArea(edges: .bottom)
            VStack(spacing: 0) {
                topBar
                HStack(alignment: .top, spacing: 12) {
                    toolRail
                    Spacer(minLength: 0)
                    if !model.selection.isEmpty || model.tool.isConstraint || model.tool.isModify || model.tool == .dimension {
                        selectionPanel
                            .dsTransition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .padding(12)
                Spacer(minLength: 0)
                statusLine
            }
        }
        .animation(.dsSpring, value: model.selection.isEmpty)
        .animation(.dsSpring, value: model.tool)
        .sheet(isPresented: dimensionSheet) { dimensionEditor }
        .background(keyboardShortcuts)
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            Button("Cancel", role: .cancel) { store.cancelSketch() }
                .keyboardShortcut(.cancelAction)
            Divider().frame(height: 20)
            TextField("Sketch name", text: $model.name)
                .textFieldStyle(.plain)
                .font(.headline)
                .frame(maxWidth: 220)
            Text(model.plane.title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(model.undoName == nil)
                .help("Undo")
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(model.redoName == nil)
                .help("Redo")
            Button { fitRequest += 1 } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .help("Zoom to fit")
            Button("Finish sketch") { store.finishSketch() }
                .primaryActionStyle()
                .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: - Tools

    /// The tools down the left. Sized to its buttons when they fit, and
    /// scrolling when they don't (an iPad on its side has less height than
    /// the rail needs, and a rail taller than the screen pushed the top bar
    /// off the top).
    private var toolRail: some View {
        ViewThatFits(in: .vertical) {
            railButtons
            ScrollView(.vertical, showsIndicators: false) { railButtons }
        }
        .frame(width: 56)
        .glassSurface(in: DS.tile)
    }

    private var railButtons: some View {
        VStack(spacing: 2) {
            toolButton(.select)
            railDivider
            ForEach(SketchTool.drawing) { toolButton($0) }
            railDivider
            toolButton(.dimension)
            Menu {
                ForEach(SketchTool.constraints) { t in
                    Button { model.tool = t } label: { Label(t.title, systemImage: t.symbol) }
                }
            } label: {
                railIcon(model.tool.isConstraint ? model.tool.symbol : "link", selected: model.tool.isConstraint)
            }
            .help("Constraints")
            Menu {
                ForEach(SketchTool.modify) { t in
                    Button { model.tool = t } label: { Label(t.title, systemImage: t.symbol) }
                }
            } label: {
                railIcon(model.tool.isModify ? model.tool.symbol : "scissors", selected: model.tool.isModify)
            }
            .help("Modify")
            railDivider
            Button { model.construction.toggle() } label: {
                railIcon("line.diagonal", selected: model.construction, dashed: true)
            }
            .help(model.construction ? "Construction geometry on" : "Construction geometry off")
            Button { model.gridSnap.toggle() } label: { railIcon("grid", selected: model.gridSnap) }
                .help(model.gridSnap ? "Snap to grid on" : "Snap to grid off")
            Button { model.autoConstrain.toggle() } label: { railIcon("wand.and.rays", selected: model.autoConstrain) }
                .help(model.autoConstrain ? "Automatic constraints on" : "Automatic constraints off")
        }
        .padding(6)
    }

    private var railDivider: some View {
        Divider().padding(.vertical, 4).padding(.horizontal, 6)
    }

    private func toolButton(_ t: SketchTool) -> some View {
        Button { model.tool = t } label: { railIcon(t.symbol, selected: model.tool == t) }
            .help(t.title)
            .accessibilityLabel(t.title)
    }

    private func railIcon(_ symbol: String, selected: Bool, dashed: Bool = false) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .regular))
            .frame(width: 44, height: 40)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background {
                if selected { RoundedRectangle(cornerRadius: DS.innerRadius, style: .continuous).fill(Color.appAccent) }
            }
            .contentShape(Rectangle())
    }

    // MARK: - Selection

    private var selectionPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.tool.isConstraint || model.tool.isModify || model.tool == .dimension {
                Text(model.tool.title).font(.headline)
                Text(toolHint).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.selection.isEmpty {
                if model.tool.isConstraint || model.tool.isModify || model.tool == .dimension { Divider() }
                Text(selectionTitle).font(.headline)
                let constraints = selectedConstraints
                if !constraints.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(constraints, id: \.self) { i in
                            let c = model.data.constraints[i]
                            HStack {
                                Text(c.kind.title)
                                    .foregroundStyle(model.isFailing(i) ? Color.statusRed : Color.primary)
                                if let v = c.value {
                                    Text(c.kind == .angle ? Format.degrees(v) : Format.mm(v))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                Spacer()
                                if c.kind.isDimension {
                                    Button("Edit") { model.editingDimension = i }
                                        .buttonStyle(.borderless)
                                }
                                Button(role: .destructive) { model.deleteConstraint(i) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Delete \(c.kind.title)")
                            }
                            .font(.subheadline)
                        }
                    }
                }
                if hasSelectedEntities, let kind = patternKind {
                    patternFields(kind)
                }
                HStack {
                    if hasSelectedEntities {
                        Button { model.toggleConstruction() } label: { Label("Construction", systemImage: "line.diagonal") }
                        Menu {
                            Button("Linear pattern") { patternKind = .linear }
                            Button("Circular pattern") { patternKind = .circular }
                        } label: { Label("Pattern", systemImage: "square.grid.3x3") }
                    }
                    Spacer()
                    Button(role: .destructive) { model.deleteSelection() } label: { Label("Delete", systemImage: "trash") }
                        .keyboardShortcut(.delete, modifiers: [])
                }
                .font(.subheadline)
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
        .glassSurface(in: DS.tile)
    }

    private var toolHint: String {
        switch model.tool {
        case .spline: "Tap fit points in order. Tap the first point again to close the curve, or the last point again to end it. Drag a fit point to reshape."
        case .dimension: "Tap a line for its length, two points for a distance, a circle for its diameter, or two lines for their angle. Tap a value to change it."
        case .coincident: "Tap two points, or a point and a curve."
        case .horizontal, .vertical: "Tap a line, or two points."
        case .parallel, .perpendicular: "Tap two lines."
        case .equal: "Tap two lines, or two circles or arcs."
        case .tangent: "Tap a line and an arc or circle, or two arcs."
        case .concentric: "Tap two circles or arcs."
        case .midpoint: "Tap a point, then the line it should sit at the middle of."
        case .symmetric: "Tap two points, then the line they mirror across."
        case .fix: "Tap a point to lock it where it is."
        case .trim: "Tap the piece of a curve to cut away, up to where other curves cross it. A curve that nothing crosses is deleted."
        case .offset: "Tap a curve to pick its connected chain, then tap the side to offset to."
        case .fillet: "Tap a corner where two lines meet to round it."
        case .mirror: "Select curves with the Select tool, then come back and tap the line to mirror across."
        case .project: "Tap a model edge behind the sketch to turn it into fixed sketch geometry."
        default: ""
        }
    }

    @ViewBuilder
    private func patternFields(_ kind: SketchPatternKind) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(kind == .linear ? "Linear pattern" : "Circular pattern").font(.subheadline.weight(.semibold))
            NumberField(title: "Count", value: $patternCount, unit: "")
            if kind == .linear {
                NumberField(title: "Step X", value: $patternDX, allowNegative: true)
                NumberField(title: "Step Y", value: $patternDY, allowNegative: true)
            } else {
                NumberField(title: "Angle", value: $patternAngle, unit: "°", allowNegative: true)
                Text("Around the selected point, or the origin.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel") { patternKind = nil }
                Spacer()
                Button("Apply") {
                    let n = max(2, min(Int(patternCount.rounded()), 200))
                    if kind == .linear {
                        model.patternLinear(count: n, step: SIMD2(patternDX, patternDY))
                    } else {
                        model.patternCircular(count: n, center: model.patternCenter, total: patternAngle * .pi / 180)
                    }
                    patternKind = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .font(.subheadline)
    }

    private var selectionTitle: String {
        var points = 0, curves = 0, constraints = 0
        for item in model.selection {
            switch item {
            case .point: points += 1
            case .entity: curves += 1
            case .constraint: constraints += 1
            }
        }
        var parts: [String] = []
        if curves > 0 { parts.append(curves == 1 ? "1 curve" : "\(curves) curves") }
        if points > 0 { parts.append(points == 1 ? "1 point" : "\(points) points") }
        if constraints > 0 { parts.append(constraints == 1 ? "1 constraint" : "\(constraints) constraints") }
        return parts.joined(separator: ", ")
    }

    private var hasSelectedEntities: Bool {
        model.selection.contains { item in
            if case .entity = item { return true }
            return false
        }
    }

    /// Constraints that are selected, or that touch what is selected.
    private var selectedConstraints: [Int] {
        var entities = Set<Int>(), points = Set<Int>(), direct = Set<Int>()
        for item in model.selection {
            switch item {
            case .entity(let e): entities.insert(e)
            case .point(let p): points.insert(p)
            case .constraint(let c): direct.insert(c)
            }
        }
        return model.data.constraints.indices.filter { i in
            let c = model.data.constraints[i]
            return direct.contains(i) || !entities.isDisjoint(with: c.entities) || !points.isDisjoint(with: c.pointRefs)
        }
        .prefix(8)
        .map { $0 }
    }

    // MARK: - Status

    private var statusLine: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.hasProblem ? Color.statusRed : model.isFullyDefined ? Color.primary : Color.blue)
                .frame(width: 8, height: 8)
            Text(model.statusText)
                .font(.footnote.weight(.medium))
            if model.tool == .polygon {
                Divider().frame(height: 14)
                Stepper("\(model.polygonSides) sides", value: $model.polygonSides, in: 3...64)
                    .font(.footnote)
                    .fixedSize()
            }
            if model.tool == .offset || model.tool == .fillet {
                Divider().frame(height: 14)
                Text(model.tool == .offset ? "Distance" : "Radius")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                TextField("mm", value: model.tool == .offset ? $model.offsetDistance : $model.filletRadius, format: .number.precision(.fractionLength(0...3)))
                    .font(.footnote.monospacedDigit())
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 56)
                Text("mm").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(model.regions.count) \(model.regions.count == 1 ? "profile" : "profiles")")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassSurface(in: Capsule())
        .padding(12)
    }

    // MARK: - Dimension value

    private var dimensionSheet: Binding<Bool> {
        Binding(
            get: { model.editingDimension != nil },
            set: { if !$0 { model.editingDimension = nil } }
        )
    }

    private var dimensionEditor: some View {
        let index = model.editingDimension ?? 0
        let c = model.data.constraints.indices.contains(index) ? model.data.constraints[index] : nil
        let isAngle = c?.kind == .angle
        let parsed = ValueParser.parse(dimensionText, angle: isAngle, variables: model.variables)
        let names = model.variables.keys.sorted()
        return NavigationStack {
            Form {
                Section {
                    TextField(isAngle ? "Degrees" : "Millimeters", text: $dimensionText)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($dimensionFocused)
                        .onSubmit(applyDimension)
                        .font(.title3.monospacedDigit())
                } footer: {
                    if let parsed {
                        Text(isAngle ? Format.degrees(parsed * .pi / 180) : Format.mm(parsed))
                    } else {
                        Text(isAngle ? "Type an angle, such as 45 or 90 - 30." : "Type a value or a sum, such as 25, 1 in or 40 / 2.")
                    }
                }
                if !names.isEmpty {
                    Section("Parameters") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(names, id: \.self) { name in
                                    Button(name) {
                                        let t = dimensionText.trimmingCharacters(in: .whitespaces)
                                        dimensionText = t.isEmpty || ValueParser.parse(t, variables: model.variables) != nil && !ValueParser.usesNames(t) ? name : t + " " + name
                                    }
                                    .buttonStyle(.bordered)
                                    .font(.callout.monospaced())
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(c?.kind.title ?? "Dimension")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.editingDimension = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: applyDimension).disabled(parsed == nil || (parsed ?? 0) <= 0 && !isAngle)
                }
            }
        }
        .presentationDetents([.height(names.isEmpty ? 240 : 330)])
        .onAppear {
            if let e = c?.expression {
                dimensionText = e
            } else if let v = c?.value {
                dimensionText = Format.number(isAngle ? v * 180 / .pi : v, digits: 3)
            } else {
                dimensionText = ""
            }
            dimensionFocused = true
        }
    }

    private func applyDimension() {
        guard let i = model.editingDimension, model.data.constraints.indices.contains(i) else { return }
        let isAngle = model.data.constraints[i].kind == .angle
        let text = dimensionText.trimmingCharacters(in: .whitespaces)
        guard let v = ValueParser.parse(text, angle: isAngle, variables: model.variables), isAngle || v > 0 else { return }
        model.setDimension(i, value: isAngle ? v * .pi / 180 : v, expression: ValueParser.usesNames(text) ? text : nil)
        model.editingDimension = nil
    }

    // MARK: - Keyboard

    private var keyboardShortcuts: some View {
        Group {
            shortcut("l", .line)
            shortcut("r", .rectangle)
            shortcut("c", .circle)
            shortcut("a", .arc)
            shortcut("p", .point)
            shortcut("d", .dimension)
            shortcut("s", .select)
            Button("") { model.construction.toggle() }.keyboardShortcut("x", modifiers: [])
            Button("") {
                if model.tool == .spline, model.draft.count >= 2 { model.finishSpline() } else if model.draft.isEmpty { model.tool = .select } else { model.cancelDraft() }
            }
            .keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func shortcut(_ key: Character, _ tool: SketchTool) -> some View {
        Button("") { model.tool = tool }.keyboardShortcut(KeyEquivalent(key), modifiers: [])
    }
}

enum SketchPatternKind { case linear, circular }
