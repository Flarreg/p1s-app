package com.printdeck.android.model

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Paint
import android.graphics.Rect
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import uniffi.p1s_ffi.TimelapseIndex
import java.io.File
import java.io.RandomAccessFile
import java.nio.MappedByteBuffer
import java.nio.channels.FileChannel

/**
 * A downloaded timelapse and where its frames are. The P1S records MJPEG AVI
 * files that Android's player can't open either, so the Rust core indexes
 * the frames, the app plays them itself and turns them into MP4 to share.
 * The file is memory-mapped, so a 200 MB clip isn't held on the heap.
 */
class TimelapseClip(val file: File, val index: TimelapseIndex) {
    private val map: MappedByteBuffer = RandomAccessFile(file, "r").use { it.channel.map(FileChannel.MapMode.READ_ONLY, 0, it.length()) }
    val count get() = index.offsets.size
    val fps get() = if (index.fps.isFinite() && index.fps > 0) minOf(index.fps, 60.0) else 30.0

    fun jpeg(i: Int): ByteArray? {
        if (i !in 0 until count) return null
        val start = index.offsets[i].toLong()
        val len = index.lengths[i].toInt()
        if (start < 0 || start + len > map.capacity()) return null
        val out = ByteArray(len)
        map.duplicate().apply { position(start.toInt()) }.get(out)
        return out
    }

    fun bitmap(i: Int): Bitmap? = jpeg(i)?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }

    companion object {
        /** Each clip is 50 to 200 MB, so the cache keeps the newest few and their MP4s, about 1 GB at most. */
        fun prune(dir: File, keep: File) {
            var total = 0L
            dir.listFiles().orEmpty().sortedByDescending { it.lastModified() }.forEach { f ->
                total += f.length()
                if (f != keep && f.nameWithoutExtension != keep.nameWithoutExtension && total > 1_000_000_000L) f.delete()
            }
        }
    }
}

/** MJPEG frames to an H.264 MP4 with MediaCodec and MediaMuxer, the Android way to do what the iPad does with AVAssetWriter. */
object TimelapseExporter {
    class EncoderStopped : Exception("The video encoder stopped")

    fun write(clip: TimelapseClip, out: File, progress: (Float) -> Unit = {}) {
        out.delete()
        // H.264 wants even dimensions.
        val w = clip.index.width.toInt() and 1.inv()
        val h = clip.index.height.toInt() and 1.inv()
        if (w <= 0 || h <= 0) throw IllegalStateException("The file has no frames")
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, (w * h * 4).coerceAtMost(40_000_000))
            setInteger(MediaFormat.KEY_FRAME_RATE, clip.fps.toInt().coerceAtLeast(1))
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val surface = codec.createInputSurface()
        codec.start()
        val muxer = MediaMuxer(out.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        val info = MediaCodec.BufferInfo()
        var track = -1
        var written = 0L
        val frameUs = (1_000_000.0 / clip.fps).toLong()
        var done = false
        fun drain(end: Boolean) {
            while (true) {
                val i = codec.dequeueOutputBuffer(info, if (end) 10_000 else 0)
                when {
                    i == MediaCodec.INFO_TRY_AGAIN_LATER -> if (!end) return
                    i == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> { track = muxer.addTrack(codec.outputFormat); muxer.start() }
                    i >= 0 -> {
                        val buf = codec.getOutputBuffer(i) ?: throw EncoderStopped()
                        if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) info.size = 0
                        if (info.size > 0 && track >= 0) {
                            // A canvas-fed surface stamps frames with the clock, so the
                            // clip's own frame rate is written here instead.
                            info.presentationTimeUs = written * frameUs
                            written++
                            muxer.writeSampleData(track, buf, info)
                        }
                        codec.releaseOutputBuffer(i, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) { done = true; return }
                    }
                }
            }
        }
        try {
            val dst = Rect(0, 0, w, h)
            val paint = Paint(Paint.FILTER_BITMAP_FLAG)
            for (i in 0 until clip.count) {
                val bmp = clip.bitmap(i) ?: continue
                val canvas = surface.lockHardwareCanvas()
                canvas.drawBitmap(bmp, null, dst, paint)
                surface.unlockCanvasAndPost(canvas)
                bmp.recycle()
                drain(false)
                if (i % 30 == 0) progress(i.toFloat() / clip.count)
            }
            codec.signalEndOfInputStream()
            var spins = 0
            while (!done && spins++ < 500) drain(true)
            if (!done) throw EncoderStopped()
        } finally {
            runCatching { codec.stop() }
            codec.release()
            surface.release()
            runCatching { if (track >= 0) muxer.stop() }
            muxer.release()
        }
    }
}
