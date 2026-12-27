package com.printdeck.android.model

import uniffi.p1s_ffi.ParsedSearch
import uniffi.p1s_ffi.SearchFilter

/**
 * The words and filter chips in a search box, as on the iPad (SmartSearch):
 * typo-tolerant words, plus filters like "result: Failed" or "date: this week"
 * picked from chips or typed as "key: value".
 */
data class SmartSearchState(val text: String = "", val chips: List<Pair<String, String>> = emptyList()) {
    val isEmpty get() = text.isBlank() && chips.isEmpty()

    fun query(keys: List<String>): ParsedSearch {
        val parsed = uniffi.p1s_ffi.parseSearch(text, keys)
        return parsed.copy(filters = chips.map { SearchFilter(it.first, it.second.lowercase()) } + parsed.filters)
    }
}

