package com.printdeck.android.model.cad

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.asin
import kotlin.math.atan
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

// Named parameters, expressions and sheet metal flat patterns, as the iPad's
// CadParameters.swift and CadSheetMetal.swift.

/** Reads "12.5", "1/4 in", "2*(3+4)", "45°", "width / 2 + wall". Lengths come out in millimetres, angles in degrees. */
object ValueParser {
    val functions = setOf("sqrt", "abs", "sin", "cos", "tan", "asin", "acos", "atan", "min", "max", "round", "floor", "ceil")
    val constants = mapOf("pi" to Math.PI)
    /** Longest first so "mm" wins over "m". */
    private val units = listOf("mm" to 1.0, "cm" to 10.0, "in" to 25.4, "ft" to 304.8, "m" to 1000.0, "\"" to 25.4, "deg" to 1.0, "°" to 1.0, "rad" to 180 / Math.PI)
    val reserved get() = functions + constants.keys + units.map { it.first }

    class Failure(message: String) : Exception(message)

    fun parse(text: String, variables: Map<String, Double> = emptyMap()): Double? = runCatching { evaluate(text, variables) }.getOrNull()

    /** Works an expression out, or says what's wrong with it. */
    fun evaluate(text: String, variables: Map<String, Double>): Double {
        val p = Parser(normalized(text).toCharArray(), variables)
        val v = p.expression()
        if (!p.atEnd()) throw Failure("Unexpected “${p.rest}”")
        if (!v.isFinite()) throw Failure("The result isn't a number")
        return v
    }

    /** The parameter names an expression uses. */
    fun names(text: String): Set<String> {
        val out = mutableSetOf<String>()
        val word = StringBuilder()
        var previousIsNumber = false
        fun flush() {
            val w = word.toString()
            val unitAfterNumber = previousIsNumber && (units.any { it.first == w } || w == "e" || w == "E")
            if (w.isNotEmpty() && w.lowercase() !in functions && constants[w.lowercase()] == null && !unitAfterNumber) out += w
            word.clear()
        }
        for (ch in normalized(text)) {
            if (ch.isLetter() || ch == '_' || (word.isNotEmpty() && ch.isDigit())) word.append(ch)
            else {
                flush()
                if (ch.isDigit() || ch == '.' || ch == ')') previousIsNumber = true else if (ch != ' ') previousIsNumber = false
            }
        }
        flush()
        return out
    }

    fun usesNames(text: String) = names(text).isNotEmpty()

    fun isValidName(name: String): Boolean {
        val first = name.firstOrNull() ?: return false
        return (first.isLetter() || first == '_') && name.all { it.isLetterOrDigit() || it == '_' } && name.lowercase() !in reserved
    }

    private fun normalized(text: String) = text.trim().replace("×", "*").replace("÷", "/").replace("−", "-")

    private class Parser(val chars: CharArray, val variables: Map<String, Double>) {
        var i = 0
        /** Inside a function call a comma separates values; outside it is a decimal comma. */
        var callDepth = 0

        fun atEnd(): Boolean { skip(); return i >= chars.size }
        val rest get() = String(chars, minOf(i, chars.size), chars.size - minOf(i, chars.size))
        fun skip() { while (i < chars.size && chars[i] == ' ') i++ }

        fun expression(): Double {
            var v = term()
            while (true) {
                skip()
                if (i >= chars.size || (chars[i] != '+' && chars[i] != '-')) return v
                val op = chars[i++]
                val r = term()
                v = if (op == '+') v + r else v - r
            }
        }

        fun term(): Double {
            var v = power()
            while (true) {
                skip()
                if (i >= chars.size || (chars[i] != '*' && chars[i] != '/')) return v
                val op = chars[i++]
                val r = power()
                if (op == '/') { if (r == 0.0) throw Failure("Division by zero"); v /= r } else v *= r
            }
        }

        fun power(): Double {
            val base = unary()
            skip()
            if (i >= chars.size || chars[i] != '^') return base
            i++
            return base.pow(power())
        }

        fun unary(): Double {
            skip()
            if (i < chars.size && chars[i] == '-') { i++; return -unary() }
            if (i < chars.size && chars[i] == '+') { i++; return unary() }
            return withUnit(primary())
        }

        /** A unit right after a number or a bracket scales it. */
        fun withUnit(v: Double): Double {
            skip()
            for ((u, f) in units) {
                if (i + u.length > chars.size || String(chars, i, u.length) != u) continue
                val after = i + u.length
                if (after < chars.size && (chars[after].isLetterOrDigit() || chars[after] == '_')) continue
                i = after
                return v * f
            }
            return v
        }

        fun primary(): Double {
            skip()
            if (i >= chars.size) throw Failure("The expression ends too soon")
            val c = chars[i]
            if (c == '(') {
                i++
                val v = expression()
                skip()
                if (i >= chars.size || chars[i] != ')') throw Failure("A bracket isn't closed")
                i++
                return v
            }
            if (c.isDigit() || c == '.') {
                val start = i
                while (i < chars.size && (chars[i].isDigit() || chars[i] == '.' || (callDepth == 0 && chars[i] == ',' && i + 1 < chars.size && chars[i + 1].isDigit()))) i++
                // 1e-3 style exponents.
                if (i < chars.size && (chars[i] == 'e' || chars[i] == 'E') && i + 1 < chars.size &&
                    (chars[i + 1].isDigit() || ((chars[i + 1] == '-' || chars[i + 1] == '+') && i + 2 < chars.size && chars[i + 2].isDigit()))) {
                    i += 2
                    while (i < chars.size && chars[i].isDigit()) i++
                }
                val s = String(chars, start, i - start)
                return s.replace(',', '.').toDoubleOrNull() ?: throw Failure("“$s” isn't a number")
            }
            if (c.isLetter() || c == '_') {
                val start = i
                while (i < chars.size && (chars[i].isLetterOrDigit() || chars[i] == '_')) i++
                val name = String(chars, start, i - start)
                skip()
                if (name.lowercase() in functions && i < chars.size && chars[i] == '(') {
                    i++; callDepth++
                    val args = mutableListOf(expression())
                    skip()
                    while (i < chars.size && (chars[i] == ',' || chars[i] == ';')) { i++; args += expression(); skip() }
                    if (i >= chars.size || chars[i] != ')') throw Failure("A bracket isn't closed")
                    i++; callDepth--
                    return call(name.lowercase(), args)
                }
                variables[name]?.let { return it }
                constants[name.lowercase()]?.let { return it }
                throw Failure("“$name” isn't a parameter")
            }
            throw Failure("Unexpected “$c”")
        }

        fun call(name: String, a: List<Double>): Double {
            val r = Math.PI / 180
            return when {
                name == "sqrt" && a.size == 1 -> { if (a[0] < 0) throw Failure("Square root of a negative number"); sqrt(a[0]) }
                name == "abs" && a.size == 1 -> abs(a[0])
                name == "sin" && a.size == 1 -> sin(a[0] * r)
                name == "cos" && a.size == 1 -> cos(a[0] * r)
                name == "tan" && a.size == 1 -> tan(a[0] * r)
                name == "asin" && a.size == 1 -> asin(a[0]) / r
                name == "acos" && a.size == 1 -> acos(a[0]) / r
                name == "atan" && a.size == 1 -> atan(a[0]) / r
                name == "round" && a.size == 1 -> a[0].roundToLong().toDouble()
                name == "floor" && a.size == 1 -> floor(a[0])
                name == "ceil" && a.size == 1 -> ceil(a[0])
                name == "min" && a.isNotEmpty() -> a.min()
                name == "max" && a.isNotEmpty() -> a.max()
                else -> throw Failure("$name takes a different number of values")
            }
        }
    }
}

class ParameterValues(parameters: List<CadParameter> = emptyList()) {
    val values = mutableMapOf<String, Double>()
    /** Parameter id to what's wrong with it. */
    val errors = mutableMapOf<String, String>()

    init {
        val all = parameters.map { it.name }.toSet()
        val done = mutableSetOf<String>()
        var pending = parameters
        var progress = true
        while (progress && pending.isNotEmpty()) {
            progress = false
            val still = mutableListOf<CadParameter>()
            for (p in pending) {
                val needs = ValueParser.names(p.expression).intersect(all)
                if (!done.containsAll(needs)) { still += p; continue }
                val broken = needs.firstOrNull { values[it] == null }
                if (broken != null) errors[p.id] = "It uses “$broken”, which has a problem"
                else try { values[p.name] = ValueParser.evaluate(p.expression, values) } catch (e: Exception) { errors[p.id] = e.message ?: "Not a number" }
                done += p.name
                progress = true
            }
            pending = still
        }
        for (p in pending) errors[p.id] = "It depends on itself through other parameters"
    }
}

/** Puts expression results into a copy of the document, so the rebuild sees plain numbers. Angles in sketch dimensions turn into radians. */
object ExpressionResolver {
    fun apply(doc: CadDocument): Pair<CadDocument, Map<String, String>> {
        val params = ParameterValues(doc.parameterList)
        if (params.values.isEmpty() && doc.features.none { !it.expressions.isNullOrEmpty() }) return doc to emptyMap()
        val errors = mutableMapOf<String, String>()
        val features = doc.features.map { feature ->
            var f = feature
            val k = f.kind
            if (k is FeatureKind.Sketch && k.sketch.constraints.any { it.expression != null }) {
                val cons = k.sketch.constraints.map { c ->
                    val e = c.expression ?: return@map c
                    try {
                        var v = ValueParser.evaluate(e, params.values)
                        if (c.kind == SketchConstraint.Kind.ANGLE) v *= Math.PI / 180
                        c.copy(value = v)
                    } catch (ex: Exception) { errors[f.id] = "${c.kind.title}: ${ex.message}"; c }
                }
                f = f.copy(kind = k.copy(sketch = k.sketch.copy(constraints = cons)))
            }
            val exprs = f.expressions
            if (!exprs.isNullOrEmpty()) {
                val numbers = mutableMapOf<String, Double>()
                for ((key, text) in exprs) {
                    try { numbers[key] = ValueParser.evaluate(text, params.values) } catch (ex: Exception) { errors[f.id] = "${fieldTitle(key)}: ${ex.message}" }
                }
                if (numbers.isNotEmpty()) setting(numbers, f.kind)?.let { f = f.copy(kind = it) }
            }
            f
        }
        return doc.copy(features = features) to errors
    }

    fun fieldTitle(key: String) = key.split(".").first().replace("°", "")

    /** The feature with numbers set at their paths ("distance", "size.0", "plane.offset"). A leading ° only marks the field as an angle. */
    fun setting(numbers: Map<String, Double>, kind: FeatureKind): FeatureKind? = runCatching {
        var root: JsonElement = CadJson.encodeToJsonElement(FeatureKind.serializer(), kind)
        for ((key, v) in numbers) root = set(v, key.replace("°", "").split("."), root)
        CadJson.decodeFromJsonElement(FeatureKind.serializer(), root)
    }.getOrNull()

    /** The number at a path, for showing a field's value. */
    fun value(kind: FeatureKind, key: String): Double? = runCatching {
        var node: JsonElement = CadJson.encodeToJsonElement(FeatureKind.serializer(), kind)
        for (part in key.replace("°", "").split(".")) node = if (node is JsonArray) node[part.toInt()] else node.jsonObject[part]!!
        (node as JsonPrimitive).content.toDouble()
    }.getOrNull()

    private fun set(v: Double, path: List<String>, node: JsonElement): JsonElement {
        val head = path.firstOrNull() ?: return JsonPrimitive(v)
        if (node is JsonObject && node[head] != null) return JsonObject(node + (head to set(v, path.drop(1), node[head]!!)))
        val k = head.toIntOrNull()
        if (node is JsonArray && k != null && k in node.indices) return JsonArray(node.mapIndexed { i, e -> if (i == k) set(v, path.drop(1), e) else e })
        return node
    }
}

// Sheet metal

/** A straight outer edge of a plate, with the side that faces out. */
data class SheetEdge(val a: V2, val b: V2, val out: V2) {
    val length get() = (b - a).length
    val mid get() = (a + b) * 0.5
}

/** A curve of a flat pattern, in sketch coordinates. Angles are radians. */
sealed class FlatItem {
    data class Line(val a: V2, val b: V2) : FlatItem()
    data class Arc(val c: V2, val r: Double, val start: Double, val sweep: Double) : FlatItem()
    data class Circle(val c: V2, val r: Double) : FlatItem()

    val segment: Segment get() = when (this) {
        is Line -> Segment.line(a, b)
        is Arc -> Segment.arc(c, r, start, sweep)
        is Circle -> Segment.circle(c, r)
    }

    /** Points that bound the curve: ends, plus quadrant points an arc passes. */
    val extremePoints: List<V2> get() = when (this) {
        is Line -> listOf(a, b)
        is Circle -> listOf(c - V2(r, r), c + V2(r, r))
        is Arc -> {
            val pts = mutableListOf(c + V2(cos(start), sin(start)) * r, c + V2(cos(start + sweep), sin(start + sweep)) * r)
            val lo = min(start, start + sweep); val hi = max(start, start + sweep)
            var q = ceil(lo / (Math.PI / 2)) * (Math.PI / 2)
            while (q <= hi) { pts += c + V2(cos(q), sin(q)) * r; q += Math.PI / 2 }
            pts
        }
    }
}

object SheetMetalMath {
    /** The straight edges of a region's outline, each with its outward side. */
    fun edges(region: SketchRegion): List<SheetEdge> = region.outer.segments.filter { it.kind == ProfileSegment.Kind.LINE }.mapNotNull { seg ->
        val a = seg.a; val b = seg.b
        if (a == null || b == null || a.size < 2 || b.size < 2) return@mapNotNull null
        val pa = V2(a[0], a[1]); val pb = V2(b[0], b[1])
        val d = pb - pa
        val len = d.length
        if (len <= 1e-6) return@mapNotNull null
        var out = V2(d.y, -d.x) * (1 / len)
        if (region.contains((pa + pb) * 0.5 + out * min(len * 1e-3, 0.01))) out = out * -1.0
        SheetEdge(pa, pb, out)
    }

    private fun distance(p: V2, e: SheetEdge): Double {
        val d = e.b - e.a
        val t = (((p.x - e.a.x) * d.x + (p.y - e.a.y) * d.y) / max(d.x * d.x + d.y * d.y, 1e-12)).coerceIn(0.0, 1.0)
        return (p - (e.a + d * t)).length
    }

    /** The edge a flange stands on: the one whose middle is nearest its point. */
    fun edge(f: SheetFlange, edges: List<SheetEdge>): SheetEdge? {
        val best = edges.minByOrNull { distance(f.at, it) } ?: return null
        return if (distance(f.at, best) <= max(best.length * 0.25, 1.0)) best else null
    }

    /** Flat length of a bend along the neutral line. */
    fun bendAllowance(m: FeatureKind.SheetMetal, angle: Double) = abs(angle) * Math.PI / 180 * (max(m.bendRadius, 0.0) + m.kFactor.coerceIn(0.0, 1.0) * max(m.thickness, 0.0))

    /** The part of an edge a flange uses, after its insets. */
    fun span(e: SheetEdge, inset: Double): Pair<V2, V2>? {
        val len = e.length
        val i = min(max(inset, 0.0), len / 2 - 1e-3)
        if (len - 2 * i <= 1e-3) return null
        val u = (e.b - e.a) * (1 / len)
        return (e.a + u * i) to (e.b - u * i)
    }

    /** The region a feature uses: the first one under its picked points. */
    fun region(m: FeatureKind.SheetMetal, regions: List<SketchRegion>): SketchRegion? {
        val p = m.profile.points.firstOrNull() ?: return null
        return regions.firstOrNull { it.contains(p) }
    }

    /** The flat blank as lines and arcs, plus the bend lines, in sketch coordinates. */
    fun flatPattern(m: FeatureKind.SheetMetal, region: SketchRegion): Pair<List<FlatItem>, List<FlatItem>> {
        val edges = edges(region)
        val flanged = m.flanges.mapNotNull { f -> edge(f, edges)?.let { it to f } }
        val outline = mutableListOf<FlatItem>(); val bends = mutableListOf<FlatItem>()
        fun same(e: SheetEdge, a: V2, b: V2) = ((e.a - a).length < 1e-6 && (e.b - b).length < 1e-6) || ((e.a - b).length < 1e-6 && (e.b - a).length < 1e-6)
        fun items(loop: ProfileLoop, outer: Boolean) {
            for (seg in loop.segments) when (seg.kind) {
                ProfileSegment.Kind.LINE -> {
                    val a = seg.a; val b = seg.b
                    if (a == null || b == null || a.size < 2 || b.size < 2) continue
                    val pa = V2(a[0], a[1]); val pb = V2(b[0], b[1])
                    val hit = if (outer) flanged.firstOrNull { same(it.first, pa, pb) } else null
                    val sp = hit?.let { span(it.first, it.second.inset) }
                    if (hit != null && sp != null) {
                        val e = hit.first; val (sa, sb) = sp
                        val ba = bendAllowance(m, hit.second.angle)
                        val depth = ba + max(hit.second.length, 0.0)
                        if ((sa - e.a).length > 1e-6) outline += FlatItem.Line(e.a, sa)
                        if ((e.b - sb).length > 1e-6) outline += FlatItem.Line(sb, e.b)
                        outline += FlatItem.Line(sa, sa + e.out * depth)
                        outline += FlatItem.Line(sa + e.out * depth, sb + e.out * depth)
                        outline += FlatItem.Line(sb + e.out * depth, sb)
                        bends += FlatItem.Line(sa, sb)
                        bends += FlatItem.Line(sa + e.out * ba, sb + e.out * ba)
                    } else outline += FlatItem.Line(pa, pb)
                }
                ProfileSegment.Kind.ARC -> seg.center?.takeIf { it.size >= 2 }?.let { outline += FlatItem.Arc(V2(it[0], it[1]), seg.radius ?: 0.0, seg.start ?: 0.0, seg.sweep ?: 0.0) }
                ProfileSegment.Kind.CIRCLE -> seg.center?.takeIf { it.size >= 2 }?.let { outline += FlatItem.Circle(V2(it[0], it[1]), seg.radius ?: 0.0) }
                ProfileSegment.Kind.SPLINE -> seg.splinePoints.zipWithNext { p, q -> outline += FlatItem.Line(p, q) }
            }
        }
        items(region.outer, true)
        region.holes.forEach { items(it, false) }
        return outline to bends
    }

    /** The blank's overall size. */
    fun flatSize(items: List<FlatItem>): V2? {
        val pts = items.flatMap { it.extremePoints }
        if (pts.isEmpty()) return null
        return V2(pts.maxOf { it.x } - pts.minOf { it.x }, pts.maxOf { it.y } - pts.minOf { it.y })
    }

    /** The flat pattern as an R12 DXF: OUTLINE for cutting, BEND for the bend lines. */
    fun dxf(m: FeatureKind.SheetMetal, region: SketchRegion): String {
        val (outline, bends) = flatPattern(m, region)
        val out = StringBuilder("0\nSECTION\n2\nTABLES\n0\nTABLE\n2\nLAYER\n70\n2\n")
        out.append("0\nLAYER\n2\nOUTLINE\n70\n0\n62\n7\n6\nCONTINUOUS\n")
        out.append("0\nLAYER\n2\nBEND\n70\n0\n62\n1\n6\nDASHED\n")
        out.append("0\nENDTAB\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n")
        fun n(v: Double) = String.format(java.util.Locale.US, "%.6f", v)
        for ((items, layer) in listOf(outline to "OUTLINE", bends to "BEND")) for (item in items) when (item) {
            is FlatItem.Line -> out.append("0\nLINE\n8\n$layer\n10\n${n(item.a.x)}\n20\n${n(item.a.y)}\n30\n0\n11\n${n(item.b.x)}\n21\n${n(item.b.y)}\n31\n0\n")
            is FlatItem.Arc -> {
                var s0 = item.start; var s1 = item.start + item.sweep
                if (item.sweep < 0) { val t = s0; s0 = s1; s1 = t }
                out.append("0\nARC\n8\n$layer\n10\n${n(item.c.x)}\n20\n${n(item.c.y)}\n30\n0\n40\n${n(item.r)}\n50\n${n(s0 * 180 / Math.PI)}\n51\n${n(s1 * 180 / Math.PI)}\n")
            }
            is FlatItem.Circle -> out.append("0\nCIRCLE\n8\n$layer\n10\n${n(item.c.x)}\n20\n${n(item.c.y)}\n30\n0\n40\n${n(item.r)}\n")
        }
        out.append("0\nENDSEC\n0\nEOF\n")
        return out.toString()
    }
}
