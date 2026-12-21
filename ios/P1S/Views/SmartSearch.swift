import SwiftUI

/// A filter shown as a chip in a search field: "type: STL".
struct SearchChip: Identifiable, Hashable {
    let key: String
    let value: String
    var id: String { "\(key):\(value.lowercased())" }
    var label: String { "\(key): \(value)" }
    var filter: SearchFilter { SearchFilter(key: key, value: value.lowercased()) }
}

/// The search every list in the app shares: words match titles with typos
/// allowed, and `key: value` filters (as listed in `keys`) turn into chips
/// once typed or picked from the suggestions. Ranking is in the Rust core
/// (`search_items`), so it behaves the same everywhere.
struct SmartSearchState {
    var text = ""
    var chips: [SearchChip] = []

    var isEmpty: Bool { chips.isEmpty && text.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Words and filters together, ready for `searchItems`.
    func query(keys: [String]) -> ParsedSearch {
        var parsed = parseSearch(text: text, keys: keys)
        parsed.filters = chips.map(\.filter) + parsed.filters
        return parsed
    }

    /// Moves filters typed in full ("type: stl ") out of the text into chips.
    mutating func absorbTypedFilters(keys: [String], values: [String: [String]]) {
        guard text.hasSuffix(" ") else { return }
        let parsed = parseSearch(text: text, keys: keys)
        guard !parsed.filters.isEmpty else { return }
        for f in parsed.filters where !chips.contains(where: { $0.key == f.key && $0.value.lowercased() == f.value }) {
            // Show the value as the list spells it ("STL"), when it's one.
            let shown = values[f.key]?.first { $0.lowercased() == f.value } ?? f.value
            chips.append(SearchChip(key: f.key, value: shown))
        }
        text = parsed.terms.joined(separator: " ")
        if !text.isEmpty { text += " " }
    }

    /// Chips to offer for what's being typed: keys first ("ty" → type
    /// filters), then values that match the last word. A handful only.
    func suggestions(keys: [String], values: [String: [String]]) -> [SearchChip] {
        let last = text.split(separator: " ", omittingEmptySubsequences: false).last.map(String.init)?.lowercased() ?? ""
        guard !last.isEmpty else { return [] }
        var out: [SearchChip] = []
        let typedKey = last.hasSuffix(":") ? String(last.dropLast()) : nil
        for key in keys {
            for value in values[key] ?? [] {
                let chip = SearchChip(key: key, value: value)
                guard !chips.contains(chip) else { continue }
                if let typedKey, key == typedKey {
                    out.append(chip)
                } else if typedKey == nil, key.hasPrefix(last) || value.lowercased().hasPrefix(last) {
                    out.append(chip)
                }
            }
        }
        return Array(out.prefix(6))
    }
}

extension View {
    /// A search field with filter chips and suggestions. `values` lists the
    /// values each filter can take on this screen, for the suggestions.
    func smartSearchable(_ state: Binding<SmartSearchState>, keys: [String], values: [String: [String]],
                         prompt: String) -> some View {
        modifier(SmartSearchModifier(state: state, keys: keys, values: values, prompt: prompt))
    }

    /// Search only when there's something to search: an empty list shows
    /// no search field.
    @ViewBuilder
    func smartSearchable(_ state: Binding<SmartSearchState>, keys: [String], values: [String: [String]],
                         prompt: String, when enabled: Bool) -> some View {
        if enabled {
            smartSearchable(state, keys: keys, values: values, prompt: prompt)
        } else {
            self
        }
    }
}

private struct SmartSearchModifier: ViewModifier {
    @Binding var state: SmartSearchState
    let keys: [String]
    let values: [String: [String]]
    let prompt: String

    func body(content: Content) -> some View {
        content
            .searchable(text: $state.text, tokens: $state.chips,
                        suggestedTokens: .constant(state.suggestions(keys: keys, values: values)),
                        prompt: Text(prompt)) { chip in
                Text(chip.label)
            }
            .onChange(of: state.text) { _, _ in state.absorbTypedFilters(keys: keys, values: values) }
            .onChange(of: state.chips) { old, new in
                // Picking a suggestion adds a chip; drop the partial word
                // that led to it.
                guard new.count > old.count else { return }
                var words = state.text.split(separator: " ").map(String.init)
                if !words.isEmpty, !state.text.hasSuffix(" ") { words.removeLast() }
                state.text = words.joined(separator: " ")
            }
    }
}

/// Hint under an empty search field: which filters this screen takes.
struct SearchFilterHint: View {
    let keys: [String]
    var body: some View {
        Text("Filter with " + keys.map { "\($0):" }.joined(separator: ", "))
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}
