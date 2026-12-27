package com.printdeck.android.model

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PathMeasure
import android.graphics.Typeface
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.p1s_ffi.BedPoint
import uniffi.p1s_ffi.CommandResult
import uniffi.p1s_ffi.MakeMaterial
import uniffi.p1s_ffi.PrinterSession
import uniffi.p1s_ffi.StatusSnapshot
import uniffi.p1s_ffi.Tray
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * Runs a Playground routine as small batches, each sent only when the
 * printer has about finished the last, so Stop takes effect within a couple
 * of seconds: the batch already sent finishes, nothing after it goes. As the
 * iPad's PlaygroundRunner.
 */
class PlaygroundRunner(private val printer: PrinterModel) {
    class Step(val seconds: Double, val run: suspend (PrinterSession) -> CommandResult)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var job: Job? = null
    private val _label = MutableStateFlow<String?>(null)
    val label: StateFlow<String?> = _label
    private val _done = MutableStateFlow(0)
    val done: StateFlow<Int> = _done
    private val _total = MutableStateFlow(0)
    val total: StateFlow<Int> = _total
    private val _running = MutableStateFlow(false)
    val running: StateFlow<Boolean> = _running

    fun run(label: String, steps: List<Step>) {
        if (job != null || steps.isEmpty()) return
        val session = printer.currentSession ?: return
        _label.value = label; _done.value = 0; _total.value = steps.size; _running.value = true
        printer.forgetToolhead()
        Diagnostics.note("Playground: $label")
        job = scope.launch {
            try {
                for (step in steps) {
                    if (!isActive) return@launch
                    try {
                        withContext(Dispatchers.IO) { step.run(session) }
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        printer.show(e); return@launch
                    }
                    _done.value++
                    // Wait out most of this batch before sending the next.
                    delay((max(0.2, step.seconds - 0.6) * 1000).toLong())
                }
            } finally {
                job = null; _running.value = false; _label.value = null
            }
        }
    }

    fun stop() { job?.cancel(); job = null; _running.value = false }

    companion object {
        fun feed(mmPerSecond: Double): UInt = (mmPerSecond * 60).coerceIn(60.0, 12_000.0).toUInt()

        /** Splits a path into batches of about three seconds each. */
        fun pathSteps(points: List<BedPoint>, lift: Float, mmPerSecond: Double): List<Step> {
            if (points.size < 2) return emptyList()
            val f = feed(mmPerSecond)
            val steps = mutableListOf<Step>()
            var batch = mutableListOf(points[0])
            var length = 0.0
            var first = true
            fun flush() {
                if (batch.size < 2) return
                val pts = batch.toList()
                val l = if (first) lift else 0f
                steps += Step(length / mmPerSecond + if (first) lift / 10.0 else 0.0) { it.tracePath(pts, l, f) }
                first = false
            }
            for (p in points.drop(1)) {
                val q = batch.last()
                length += hypot((p.x - q.x).toDouble(), (p.y - q.y).toDouble())
                batch += p
                if (length / mmPerSecond >= 3 || batch.size >= 200) { flush(); batch = mutableListOf(p); length = 0.0 }
            }
            flush()
            return steps
        }

        /**
         * Letter outlines centred on the bed, [widthMm] wide, at most 500
         * points. Android's own glyph outlines, where the iPad uses Core Text.
         */
        fun textPath(text: String, widthMm: Double): List<BedPoint> {
            val t = text.take(24)
            if (t.isBlank()) return emptyList()
            val paint = Paint().apply { typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD); textSize = 100f }
            val path = Path()
            paint.getTextPath(t, 0, t.length, 0f, 0f, path)
            val pm = PathMeasure(path, false)
            val raw = mutableListOf<Pair<Float, Float>>()
            val pos = FloatArray(2)
            do {
                val len = pm.length
                if (len > 0) {
                    val n = max(2, (len / 2f).toInt())
                    for (k in 0..n) { pm.getPosTan(len * k / n, pos, null); raw += pos[0] to -pos[1] }
                }
            } while (pm.nextContour())
            if (raw.isEmpty()) return emptyList()
            val minX = raw.minOf { it.first }; val maxX = raw.maxOf { it.first }
            val minY = raw.minOf { it.second }; val maxY = raw.maxOf { it.second }
            if (maxX <= minX) return emptyList()
            val scale = widthMm / (maxX - minX)
            val height = (maxY - minY) * scale
            val ox = 128 - widthMm / 2; val oy = 128 - height / 2
            val pts = raw.map { BedPoint((ox + (it.first - minX) * scale).toFloat(), (oy + (it.second - minY) * scale).toFloat()) }
            return uniffi.p1s_ffi.simplifyPath(pts, 500u)
        }

        /** The spirograph's loops, as on the iPad. */
        fun spirograph(big: Double, small: Double, pen: Double, size: Double): List<BedPoint> {
            val r = max(small, 1.0)
            fun gcd(a: Int, b: Int): Int = if (b == 0) max(a, 1) else gcd(b, a % b)
            val turns = (r / gcd(big.toInt(), r.toInt())).toInt().coerceIn(1, 60)
            val n = 900
            val pts = (0..n).map { k ->
                val t = k.toDouble() / n * 2 * Math.PI * turns
                ((big - r) * kotlin.math.cos(t) + pen * kotlin.math.cos((big - r) / r * t)) to ((big - r) * kotlin.math.sin(t) - pen * kotlin.math.sin((big - r) / r * t))
            }
            val reach = pts.maxOf { max(abs(it.first), abs(it.second)) }.coerceAtLeast(1.0)
            val scale = size / 2 / reach
            return uniffi.p1s_ffi.simplifyPath(pts.map { BedPoint((128 + it.first * scale).toFloat(), (128 + it.second * scale).toFloat()) }, 500u)
        }

        /** An hourglass lap, [laps] times. */
        fun speedRun(laps: Int): List<BedPoint> {
            val m = 40f; val w = 256f
            val lap = listOf(BedPoint(m, m), BedPoint(w - m, m), BedPoint(m, w - m), BedPoint(w - m, w - m), BedPoint(m, m))
            return List(laps) { lap }.flatten()
        }

        val SHAKE_HZ = (10..100 step 10).toList()

        /** Half a millimetre left and right at the centre, two seconds at each speed. */
        fun shakeSteps(): List<Step> = SHAKE_HZ.map { f ->
            val a = 0.5f
            val v = 4.0 * a * f
            val n = max(2, (2.0 * f * 2).toInt())
            val pts = (0..n).map { k -> BedPoint(128 + if (k % 2 == 0) -a else a, 128f) }
            Step(2.0) { it.tracePath(pts, 0f, feed(v)) }
        }

        /** Cuts a tune into pieces of about eight seconds, up to [maxMs]. */
        fun tuneSteps(t: uniffi.p1s_ffi.MotorTune, maxMs: Long): List<Step> {
            val out = mutableListOf<Step>()
            var piece = mutableListOf<uniffi.p1s_ffi.TuneNote>()
            var pieceMs = 0L; var total = 0L
            fun flush() {
                if (piece.none { it.frequencyHz > 0 }) { piece = mutableListOf(); pieceMs = 0; return }
                val part = uniffi.p1s_ffi.MotorTune(piece.toList(), pieceMs.toULong(), t.approximate, false)
                out += Step(pieceMs / 1000.0 + 1) { it.playTune(part) }
                piece = mutableListOf(); pieceMs = 0
            }
            for (n in t.notes) {
                total += n.durationMs.toLong()
                if (total > maxMs) break
                piece += n; pieceMs += n.durationMs.toLong()
                if (pieceMs >= 8_000) flush()
            }
            flush()
            return out
        }

        /** Mono samples from any audio file Android can decode, up to [maxSeconds]. */
        fun decodeMono(path: String, maxSeconds: Double): Pair<FloatArray, Int> {
            val ex = MediaExtractor()
            ex.setDataSource(path)
            val track = (0 until ex.trackCount).firstOrNull { ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true }
                ?: throw IllegalArgumentException("No sound in this file")
            ex.selectTrack(track)
            val format = ex.getTrackFormat(track)
            val rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            val codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            codec.configure(format, null, null, 0)
            codec.start()
            val limit = (rate * maxSeconds).toInt()
            val out = FloatArray(limit)
            var n = 0
            val info = MediaCodec.BufferInfo()
            var inputDone = false; var outputDone = false
            var pcmFloat = false
            try {
                while (!outputDone && n < limit) {
                    if (!inputDone) {
                        val i = codec.dequeueInputBuffer(10_000)
                        if (i >= 0) {
                            val buf = codec.getInputBuffer(i)!!
                            val size = ex.readSampleData(buf, 0)
                            if (size < 0) { codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM); inputDone = true }
                            else { codec.queueInputBuffer(i, 0, size, ex.sampleTime, 0); ex.advance() }
                        }
                    }
                    val o = codec.dequeueOutputBuffer(info, 10_000)
                    when {
                        o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val f = codec.outputFormat
                            channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            pcmFloat = f.containsKey(MediaFormat.KEY_PCM_ENCODING) && f.getInteger(MediaFormat.KEY_PCM_ENCODING) == android.media.AudioFormat.ENCODING_PCM_FLOAT
                        }
                        o >= 0 -> {
                            val buf = codec.getOutputBuffer(o)!!.order(ByteOrder.LITTLE_ENDIAN)
                            buf.position(info.offset); buf.limit(info.offset + info.size)
                            if (pcmFloat) {
                                val fb = buf.asFloatBuffer()
                                while (fb.remaining() >= channels && n < limit) { var s = 0f; repeat(channels) { s += fb.get() }; out[n++] = s / channels }
                            } else {
                                val sb = buf.asShortBuffer()
                                while (sb.remaining() >= channels && n < limit) { var s = 0f; repeat(channels) { s += sb.get() / 32768f }; out[n++] = s / channels }
                            }
                            codec.releaseOutputBuffer(o, false)
                            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                        }
                    }
                }
            } finally {
                runCatching { codec.stop() }; codec.release(); ex.release()
            }
            return out.copyOf(n) to rate
        }
    }
}

/** The filament the quick prints are set up for, from what's loaded, as on the iPad. */
class MakeFilament(status: StatusSnapshot?) {
    val material: MakeMaterial
    val source: String
    val problem: String?

    init {
        var tray: Tray? = null
        status?.activeTray?.let { i -> tray = if (i.toInt() == 254) status.externalSpool else status.ams.flatMap { it.trays }.firstOrNull { it.index == i } }
        var firstLoaded = false
        if (tray == null && status != null) {
            status.ams.flatMap { it.trays }.firstOrNull { it.loaded && !it.material.isNullOrEmpty() }?.let { tray = it; firstLoaded = true }
        }
        val t = tray
        val kind = (t?.material ?: "PLA").uppercase()
        val petg = kind.startsWith("PETG")
        val lo = t?.nozzleTempMin?.toInt(); val hi = t?.nozzleTempMax?.toInt()
        val nozzle = if (lo != null && hi != null && lo > 0 && hi >= lo) (lo + hi) / 2 else if (petg) 250 else 220
        material = MakeMaterial(if (petg) "PETG" else "PLA", t?.colorHex ?: "FFFFFF", nozzle.toUInt(), (if (petg) 70 else 55).toUInt())
        source = if (t != null) {
            val slot = if (t.index.toInt() == 254) "the external spool" else "AMS slot ${t.index.toInt() % 4 + 1}"
            if (firstLoaded) "${t.material ?: "Unknown"}, from $slot, the first slot with filament" else "${t.material ?: "Unknown"}, from $slot"
        } else "PLA: no filament is loaded yet, so it's set up for PLA"
        problem = if (kind.startsWith("PLA") || petg) null
            else "These quick prints are set up for PLA or PETG, and ${t?.material ?: "this filament"} is loaded. Load PLA or PETG first."
    }
}

/** A picture in grey, at most [maxSide] pixels on its longest side, for the lithophane and image prints. */
class GreyPicture(val pixels: ByteArray, val width: Int, val height: Int, val preview: Bitmap) {
    companion object {
        fun from(data: ByteArray, maxSide: Int): GreyPicture? {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
            if (bounds.outWidth <= 1 || bounds.outHeight <= 1) return null
            var sample = 1
            while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxSide) sample *= 2
            val src = BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
            val k = min(1f, maxSide.toFloat() / max(src.width, src.height))
            val w = max(2, (src.width * k).toInt()); val h = max(2, (src.height * k).toInt())
            val scaled = Bitmap.createScaledBitmap(src, w, h, true)
            // On white, so transparent parts read as light.
            val flat = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            Canvas(flat).apply { drawColor(Color.WHITE); drawBitmap(scaled, 0f, 0f, null) }
            val argb = IntArray(w * h); flat.getPixels(argb, 0, w, 0, 0, w, h)
            val grey = ByteArray(w * h)
            val previewPx = IntArray(w * h)
            for (i in argb.indices) {
                val c = argb[i]
                val y = (0.299 * Color.red(c) + 0.587 * Color.green(c) + 0.114 * Color.blue(c)).toInt().coerceIn(0, 255)
                grey[i] = y.toByte(); previewPx[i] = Color.rgb(y, y, y)
            }
            val preview = Bitmap.createBitmap(previewPx, w, h, Bitmap.Config.ARGB_8888)
            return GreyPicture(grey, w, h, preview)
        }
    }
}
