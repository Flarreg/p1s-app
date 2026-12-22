import Foundation
import SwiftUI

// Named parameters and the expressions that use them. A document keeps a
// table of parameters ("wall = 2 mm", "width = 4 * wall"); any number in a
// feature or a sketch dimension can be an expression over them, and the
// rebuild works the numbers out again whenever a parameter changes.

/// Reads "12.5", "1/4 in", "2*(3+4)", "45°", "width / 2 + wall" and the like.
/// Lengths come out in millimetres, angles in degrees.
enum ValueParser {
    static let functions: Set<String> = ["sqrt", "abs", "sin", "cos", "tan", "asin", "acos", "atan", "min", "max",
                                         "round", "floor", "ceil"]
    static let constants: [String: Double] = ["pi": .pi]
    /// Longest first so "mm" wins over "m".
    private static let units: [(String, Double)] = [("mm", 1), ("cm", 10), ("in", 25.4), ("ft", 304.8), ("m", 1000),
                                                    ("\"", 25.4), ("deg", 1), ("°", 1), ("rad", 180 / .pi)]
    static var reserved: Set<String> { functions.union(constants.keys).union(units.map(\.0)) }

    static func parse(_ text: String, angle: Bool = false, variables: [String: Double] = [:]) -> Double? {
        try? evaluate(text, variables: variables)
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Works an expression out, or says what's wrong with it.
    static func evaluate(_ text: String, variables: [String: Double]) throws -> Double {
        var p = Parser(chars: Array(normalized(text)), variables: variables)
        let v = try p.expression()
        guard p.atEnd else { throw Failure(message: "Unexpected “\(p.rest)”") }
        guard v.isFinite else { throw Failure(message: "The result isn't a number") }
        return v
    }

    /// The parameter names an expression uses.
    static func names(in text: String) -> Set<String> {
        var out = Set<String>()
        var word = ""
        var previousIsNumber = false
        func flush() {
            let unitAfterNumber = previousIsNumber && (units.contains { $0.0 == word } || word == "e" || word == "E")
            if !word.isEmpty, !functions.contains(word.lowercased()), constants[word.lowercased()] == nil, !unitAfterNumber {
                out.insert(word)
            }
            word = ""
        }
        for ch in normalized(text) {
            if ch.isLetter || ch == "_" || (!word.isEmpty && ch.isNumber) {
                word.append(ch)
            } else {
                flush()
                if ch.isNumber || ch == "." || ch == ")" { previousIsNumber = true } else if ch != " " { previousIsNumber = false }
            }
        }
        flush()
        return out
    }

    /// Whether the text is more than a plain number with a unit.
    static func usesNames(_ text: String) -> Bool { !names(in: text).isEmpty }

    static func isValidName(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } && !reserved.contains(name.lowercased())
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
    }

    private struct Parser {
        let chars: [Character]
        let variables: [String: Double]
        var i = 0
        /// Inside a function call a comma separates values; outside it is a decimal comma.
        var callDepth = 0

        var atEnd: Bool {
            mutating get { skip(); return i >= chars.count }
        }
        var rest: String { String(chars[min(i, chars.count)...]) }

        mutating func skip() {
            while i < chars.count, chars[i] == " " { i += 1 }
        }

        mutating func expression() throws -> Double {
            var v = try term()
            while true {
                skip()
                guard i < chars.count, chars[i] == "+" || chars[i] == "-" else { return v }
                let op = chars[i]
                i += 1
                let r = try term()
                v = op == "+" ? v + r : v - r
            }
        }

        mutating func term() throws -> Double {
            var v = try power()
            while true {
                skip()
                guard i < chars.count, chars[i] == "*" || chars[i] == "/" else { return v }
                let op = chars[i]
                i += 1
                let r = try power()
                if op == "/" {
                    guard r != 0 else { throw Failure(message: "Division by zero") }
                    v /= r
                } else {
                    v *= r
                }
            }
        }

        mutating func power() throws -> Double {
            let base = try unary()
            skip()
            guard i < chars.count, chars[i] == "^" else { return base }
            i += 1
            return pow(base, try power())
        }

        mutating func unary() throws -> Double {
            skip()
            if i < chars.count, chars[i] == "-" {
                i += 1
                return -(try unary())
            }
            if i < chars.count, chars[i] == "+" {
                i += 1
                return try unary()
            }
            return try withUnit(try primary())
        }

        /// A unit right after a number or a bracket scales it.
        mutating func withUnit(_ v: Double) throws -> Double {
            skip()
            for (u, f) in ValueParser.units {
                let uc = Array(u)
                guard i + uc.count <= chars.count, Array(chars[i..<(i + uc.count)]) == uc else { continue }
                let after = i + uc.count
                if after < chars.count, chars[after].isLetter || chars[after].isNumber || chars[after] == "_" { continue }
                i = after
                return v * f
            }
            return v
        }

        mutating func primary() throws -> Double {
            skip()
            guard i < chars.count else { throw Failure(message: "The expression ends too soon") }
            let c = chars[i]
            if c == "(" {
                i += 1
                let v = try expression()
                skip()
                guard i < chars.count, chars[i] == ")" else { throw Failure(message: "A bracket isn't closed") }
                i += 1
                return v
            }
            if c.isNumber || c == "." {
                let start = i
                while i < chars.count, chars[i].isNumber || chars[i] == "."
                    || (callDepth == 0 && chars[i] == "," && i + 1 < chars.count && chars[i + 1].isNumber) { i += 1 }
                // 1e-3 style exponents.
                if i < chars.count, chars[i] == "e" || chars[i] == "E", i + 1 < chars.count,
                   chars[i + 1].isNumber || ((chars[i + 1] == "-" || chars[i + 1] == "+") && i + 2 < chars.count && chars[i + 2].isNumber) {
                    i += 2
                    while i < chars.count, chars[i].isNumber { i += 1 }
                }
                guard let v = Double(String(chars[start..<i]).replacingOccurrences(of: ",", with: ".")) else { throw Failure(message: "“\(String(chars[start..<i]))” isn't a number") }
                return v
            }
            if c.isLetter || c == "_" {
                let start = i
                while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" { i += 1 }
                let name = String(chars[start..<i])
                skip()
                if ValueParser.functions.contains(name.lowercased()), i < chars.count, chars[i] == "(" {
                    i += 1
                    callDepth += 1
                    var args = [try expression()]
                    skip()
                    while i < chars.count, chars[i] == "," || chars[i] == ";" {
                        i += 1
                        args.append(try expression())
                        skip()
                    }
                    guard i < chars.count, chars[i] == ")" else { throw Failure(message: "A bracket isn't closed") }
                    i += 1
                    callDepth -= 1
                    return try call(name.lowercased(), args)
                }
                if let v = variables[name] { return v }
                if let v = ValueParser.constants[name.lowercased()] { return v }
                throw Failure(message: "“\(name)” isn't a parameter")
            }
            throw Failure(message: "Unexpected “\(c)”")
        }

        func call(_ name: String, _ a: [Double]) throws -> Double {
            let r = Double.pi / 180
            switch (name, a.count) {
            case ("sqrt", 1):
                guard a[0] >= 0 else { throw Failure(message: "Square root of a negative number") }
                return a[0].squareRoot()
            case ("abs", 1): return abs(a[0])
            case ("sin", 1): return sin(a[0] * r)
            case ("cos", 1): return cos(a[0] * r)
            case ("tan", 1): return tan(a[0] * r)
            case ("asin", 1): return asin(a[0]) / r
            case ("acos", 1): return acos(a[0]) / r
            case ("atan", 1): return atan(a[0]) / r
            case ("round", 1): return a[0].rounded()
            case ("floor", 1): return a[0].rounded(.down)
            case ("ceil", 1): return a[0].rounded(.up)
            case ("min", _) where !a.isEmpty: return a.min()!
            case ("max", _) where !a.isEmpty: return a.max()!
            default: throw Failure(message: "\(name) takes a different number of values")
            }
        }
    }
}

// MARK: - The parameter table

struct CadParameter: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var expression: String
    var comment: String = ""
}

struct ParameterValues: Equatable {
    var values: [String: Double] = [:]
    /// Parameter id to what's wrong with it.
    var errors: [UUID: String] = [:]

    /// Works out every parameter, in whatever order they depend on each other.
    init(_ parameters: [CadParameter]) {
        let all = Set(parameters.map(\.name))
        var done = Set<String>()
        var pending = parameters
        var progress = true
        while progress, !pending.isEmpty {
            progress = false
            var still: [CadParameter] = []
            for p in pending {
                let needs = ValueParser.names(in: p.expression).intersection(all)
                guard needs.isSubset(of: done) else {
                    still.append(p)
                    continue
                }
                if let broken = needs.first(where: { values[$0] == nil }) {
                    errors[p.id] = "It uses “\(broken)”, which has a problem"
                } else {
                    do {
                        values[p.name] = try ValueParser.evaluate(p.expression, variables: values)
                    } catch {
                        errors[p.id] = error.localizedDescription
                    }
                }
                done.insert(p.name)
                progress = true
            }
            pending = still
        }
        for p in pending { errors[p.id] = "It depends on itself through other parameters" }
    }

    init() {}
}

extension CadDocument {
    var parameterList: [CadParameter] {
        get { parameters ?? [] }
        set { parameters = newValue.isEmpty ? nil : newValue }
    }
}

// MARK: - Expressions on features

/// Puts expression results into a copy of the document, so the rebuild sees
/// plain numbers. Angles in sketch dimensions turn into radians.
enum ExpressionResolver {
    static func apply(_ doc: CadDocument) -> (CadDocument, [UUID: String]) {
        let params = ParameterValues(doc.parameterList)
        guard !params.values.isEmpty || doc.features.contains(where: { $0.expressions?.isEmpty == false }) else {
            return (doc, [:])
        }
        var out = doc
        var errors: [UUID: String] = [:]
        for (n, feature) in doc.features.enumerated() {
            var f = feature
            if case .sketch(let plane, var data) = f.kind {
                var changed = false
                for (k, c) in data.constraints.enumerated() {
                    guard let e = c.expression else { continue }
                    do {
                        var v = try ValueParser.evaluate(e, variables: params.values)
                        if c.kind == .angle { v *= .pi / 180 }
                        if data.constraints[k].value != v { data.constraints[k].value = v; changed = true }
                    } catch {
                        errors[f.id] = "\(c.kind.title): \(error.localizedDescription)"
                    }
                }
                if changed { f.kind = .sketch(plane: plane, sketch: data) }
            }
            if let exprs = f.expressions, !exprs.isEmpty {
                var numbers: [String: Double] = [:]
                for (key, text) in exprs {
                    do {
                        numbers[key] = try ValueParser.evaluate(text, variables: params.values)
                    } catch {
                        errors[f.id] = "\(fieldTitle(key)): \(error.localizedDescription)"
                    }
                }
                if !numbers.isEmpty, let kind = setting(numbers, in: f.kind) { f.kind = kind }
            }
            out.features[n] = f
        }
        return (out, errors)
    }

    static func fieldTitle(_ key: String) -> String {
        key.split(separator: ".").first.map { String($0) }?.replacingOccurrences(of: "°", with: "") ?? key
    }

    /// The feature's JSON with numbers set at their paths ("distance",
    /// "size.0", "plane.offset"). A leading ° only marks the field as an angle.
    static func setting(_ numbers: [String: Double], in kind: FeatureKind) -> FeatureKind? {
        guard let data = try? JSONEncoder().encode(kind),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let caseName = root.keys.first, var payload = root[caseName] as? [String: Any] else { return nil }
        let unlabeled = payload["_0"] != nil
        var body: Any = unlabeled ? payload["_0"]! : payload
        for (key, v) in numbers {
            let path = key.replacingOccurrences(of: "°", with: "").split(separator: ".").map(String.init)
            body = set(v, at: path[...], in: body)
        }
        if unlabeled { payload["_0"] = body } else if let b = body as? [String: Any] { payload = b }
        root[caseName] = payload
        guard let back = try? JSONSerialization.data(withJSONObject: root) else { return nil }
        return try? JSONDecoder().decode(FeatureKind.self, from: back)
    }

    private static func set(_ v: Double, at path: ArraySlice<String>, in node: Any) -> Any {
        guard let head = path.first else { return v }
        if var dict = node as? [String: Any], let child = dict[head] {
            dict[head] = set(v, at: path.dropFirst(), in: child)
            return dict
        }
        if var arr = node as? [Any], let k = Int(head), arr.indices.contains(k) {
            arr[k] = set(v, at: path.dropFirst(), in: arr[k])
            return arr
        }
        return node
    }
}

/// Lets number fields in the inspector read and write expressions on the
/// feature being edited.
struct CadExpressionContext {
    var variables: [String: Double] = [:]
    var expression: (String) -> String? = { _ in nil }
    var setExpression: (String, String?) -> Void = { _, _ in }
}

private struct CadExpressionKey: EnvironmentKey {
    static let defaultValue = CadExpressionContext()
}

extension EnvironmentValues {
    var cadExpressions: CadExpressionContext {
        get { self[CadExpressionKey.self] }
        set { self[CadExpressionKey.self] = newValue }
    }
}

// MARK: - The parameters sheet

struct ParametersView: View {
    @Bindable var store: CadStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [CadParameter] = []
    @FocusState private var focus: UUID?

    private var values: ParameterValues { ParameterValues(draft) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($draft) { $p in
                        row($p)
                    }
                    .onDelete { draft.remove(atOffsets: $0) }
                    .onMove { draft.move(fromOffsets: $0, toOffset: $1) }
                } footer: {
                    Text("Type a parameter's name in any number field or sketch dimension, for example “width / 2 + wall”. Functions: sqrt, sin, cos, tan, min, max, round. Angles are in degrees.")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Parameters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        store.setParameters(draft.filter { !$0.name.isEmpty })
                        dismiss()
                    }
                    .disabled(!namesAreValid)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        var n = draft.count + 1
                        while draft.contains(where: { $0.name == "p\(n)" }) { n += 1 }
                        let p = CadParameter(name: "p\(n)", expression: "10 mm")
                        draft.append(p)
                        focus = p.id
                    } label: {
                        Label("Add parameter", systemImage: "plus")
                    }
                }
            }
            .onAppear { draft = store.doc.parameterList }
        }
    }

    private var namesAreValid: Bool {
        let names = draft.map(\.name).filter { !$0.isEmpty }
        return Set(names).count == names.count && names.allSatisfy(ValueParser.isValidName)
    }

    private func row(_ p: Binding<CadParameter>) -> some View {
        let v = values
        let id = p.wrappedValue.id
        let nameOK = p.wrappedValue.name.isEmpty || (ValueParser.isValidName(p.wrappedValue.name)
            && draft.filter { $0.name == p.wrappedValue.name }.count == 1)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                TextField("Name", text: p.name)
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focus, equals: id)
                    .frame(width: 150)
                    .foregroundStyle(nameOK ? Color.primary : Color.statusRed)
                Text("=").foregroundStyle(.secondary)
                TextField("Value or expression", text: p.expression)
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Spacer(minLength: 8)
                if let value = v.values[p.wrappedValue.name] {
                    Text(Format.number(value))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            if let error = v.errors[id] {
                Text(error).font(.caption).foregroundStyle(.statusRed)
            } else if !nameOK {
                Text("Use letters, digits and _, starting with a letter, and a name no other parameter has")
                    .font(.caption).foregroundStyle(.statusRed)
            }
            TextField("Comment", text: p.comment)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
