package com.seven.gh7tether.android

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffColorFilter
import android.graphics.RectF
import android.graphics.RuntimeShader
import android.graphics.Shader
import android.os.Build
import android.os.Process
import android.os.SystemClock
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.abs
import kotlin.math.min

class VideoFrame internal constructor(
    private val buffer: PreviewBuffer,
    private val generation: Int,
    val aspect: Float,
    val waveform: StateFlow<Bitmap?>,
    val peakMask: StateFlow<Bitmap?>
) {
    internal fun <T> useBitmap(block: (Bitmap) -> T): T? = buffer.use(generation, block)
}

internal class PreviewBuffer(var bitmap: Bitmap? = null) {
    private var generation = 0
    private var lastUse = 0L
    private var using = 0
    private var retired = false

    @Synchronized fun reserveIfReusable(now: Long, bytes: Int): Int? =
        if (retired && using == 0 && now - lastUse >= 175 && (bitmap?.allocationByteCount ?: 0) >= bytes) reserve()
        else null

    @Synchronized fun reserveForResize(now: Long): Int? {
        if (!retired || using != 0 || now - lastUse < 175) return null
        bitmap = null
        return reserve()
    }

    @Synchronized fun reserve(): Int {
        retired = false
        return ++generation
    }

    @Synchronized fun retire(now: Long) {
        lastUse = maxOf(now, lastUse)
        retired = true
    }

    fun <T> use(expected: Int, block: (Bitmap) -> T): T? {
        val current = synchronized(this) {
            if (generation != expected || bitmap == null) return null
            ++using
            lastUse = SystemClock.elapsedRealtime()
            checkNotNull(bitmap)
        }
        return try { block(current) } finally {
            synchronized(this) { --using; lastUse = SystemClock.elapsedRealtime() }
        }
    }
}

/** JPEG headers carry dimensions before scan data. No second native JPEG decode is needed. */
internal fun jpegShape(bytes: ByteArray): Pair<Int, Int>? {
    if (bytes.size < 4 || bytes.u16(0) != 0xd8ff) return null
    var at = 2
    while (at + 3 < bytes.size) {
        if (bytes[at++].toInt() and 255 != 255) return null
        while (at < bytes.size && bytes[at].toInt() and 255 == 255) at++
        if (bytes.size - at < 3) return null
        val code = bytes[at++].toInt() and 255
        if (code == 0xda || code == 0xd9) return null
        val length = (bytes[at].toInt() and 255) * 256 + (bytes[at + 1].toInt() and 255)
        if (length < 2 || length > bytes.size - at) return null
        if (code in 0xc0..0xcf && code !in setOf(0xc4, 0xc8, 0xcc)) {
            if (length < 7) return null
            val h = (bytes[at + 3].toInt() and 255) * 256 + (bytes[at + 4].toInt() and 255)
            val w = (bytes[at + 5].toInt() and 255) * 256 + (bytes[at + 6].toInt() and 255)
            return if (w in 1..8192 && h in 1..8192) w to h else null
        }
        at += length
    }
    return null
}

internal class JpegPipeline(scope: CoroutineScope) : AutoCloseable {
    private val replaced = AtomicInteger()
    private val input = Channel<ByteArray>(Channel.CONFLATED, onUndeliveredElement = { replaced.incrementAndGet() })
    private val scopes = Channel<VideoFrame>(Channel.CONFLATED)
    private val displayed = MutableStateFlow<VideoFrame?>(null)
    private val waveform = MutableStateFlow<Bitmap?>(null)
    private val mask = MutableStateFlow<Bitmap?>(null)
    val frame = displayed.asStateFlow()
    private val analysis = previewThread("GH7-scopes", Process.THREAD_PRIORITY_BACKGROUND)
    private val decoding = previewThread("GH7-decode", Process.THREAD_PRIORITY_DISPLAY)

    private val scopeJob = scope.launch(analysis) {
        for (frame in scopes) {
            frame.useBitmap {
                waveform.value = makeWaveform(it)
                if (Build.VERSION.SDK_INT < 33) mask.value = edgeMask(it)
            }
            delay(85)
        }
    }
    private val decodeJob = scope.launch(decoding) {
        val buffers = ArrayList<PreviewBuffer>()
        val options = BitmapFactory.Options().apply {
            inMutable = true
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        var last: PreviewBuffer? = null
        var frames = 0
        var start = 0L
        var reused = 0
        var decodeNanos = 0L
        for (bytes in input) {
            val (width, height) = jpegShape(bytes) ?: continue
            options.inSampleSize = 1
            while (width / options.inSampleSize > 1920 || height / options.inSampleSize > 1440) {
                options.inSampleSize *= 2
            }
            val sample = options.inSampleSize
            val bytesNeeded = ((width + sample - 1) / sample) * ((height + sample - 1) / sample) * 4
            val begin = SystemClock.elapsedRealtimeNanos()
            val now = begin / 1_000_000
            val (slot, generation) = buffers.firstNotNullOfOrNull { buffer ->
                buffer.reserveIfReusable(now, bytesNeeded)?.let { buffer to it }
            } ?: buffers.firstNotNullOfOrNull { buffer ->
                buffer.reserveForResize(now)?.let { buffer to it }
            } ?: PreviewBuffer().let { buffer ->
                if (buffers.size < 10) buffers.add(buffer)
                buffer to buffer.reserve()
            }
            options.inBitmap = slot.bitmap
            val usingPool = options.inBitmap != null
            val decoded = try {
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options).also { if (usingPool && it != null) reused++ }
            } catch (_: IllegalArgumentException) {
                options.inBitmap = null
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
            }
            options.inBitmap = null
            if (decoded == null) {
                slot.retire(now)
                continue
            }
            slot.bitmap = decoded
            val frame = VideoFrame(slot, generation, decoded.width.toFloat() / decoded.height, waveform, mask)
            displayed.value = frame
            last?.retire(SystemClock.elapsedRealtime())
            last = slot
            scopes.trySend(frame)
            val time = SystemClock.elapsedRealtimeNanos()
            decodeNanos += time - begin
            if (frames == 0) start = time
            frames++
            if (frames == 121) {
                val fps = 120_000_000_000.0 / (time - start).coerceAtLeast(1)
                val ms = decodeNanos / (frames * 1_000_000.0)
                Log.i(NETWORK_LOG, String.format(Locale.US,
                    "jpeg:decoded=121 averageFps=%.2f reused=%d superseded=%d decodeMs=%.2f",
                    fps, reused, replaced.getAndSet(0), ms))
                frames = 1
                start = time
                reused = 0
                decodeNanos = 0
            }
        }
    }

    fun offer(bytes: ByteArray) { input.trySend(bytes) }

    override fun close() {
        input.cancel()
        scopes.cancel()
        decodeJob.cancel()
        scopeJob.cancel()
        analysis.close()
        decoding.close()
        displayed.value = null
    }
}

private fun previewThread(name: String, priority: Int) = Executors.newSingleThreadExecutor { work ->
    Thread({
        runCatching { Process.setThreadPriority(priority) }
        work.run()
    }, name)
}.asCoroutineDispatcher()

fun videoFrame(bitmap: Bitmap): VideoFrame {
    val slot = PreviewBuffer(bitmap)
    return VideoFrame(slot, slot.reserve(), bitmap.width.toFloat() / bitmap.height,
        MutableStateFlow(makeWaveform(bitmap)), MutableStateFlow(if (Build.VERSION.SDK_INT < 33) edgeMask(bitmap) else null))
}

private fun makeWaveform(bitmap: Bitmap): Bitmap {
    val columns = 128
    val rows = 80
    val sample = luma(bitmap, columns, rows)
    val density = IntArray(columns * 96)
    for (i in sample.indices) {
        val y = 95 - sample[i] * 95 / 255
        density[y * columns + i % columns]++
    }
    val trace = IntArray(density.size) {
        if (density[it] == 0) 0 else (min(245, 49 + density[it] * 28) shl 24) or 0xefd496
    }
    return Bitmap.createBitmap(trace, columns, 96, Bitmap.Config.ARGB_8888)
}

private fun luma(bitmap: Bitmap, width: Int, height: Int): IntArray {
    val sample = Bitmap.createScaledBitmap(bitmap, width, height, true)
    val pixels = IntArray(width * height)
    sample.getPixels(pixels, 0, width, 0, 0, width, height)
    if (sample !== bitmap) sample.recycle()
    for (i in pixels.indices) {
        val p = pixels[i]
        pixels[i] = ((p shr 16 and 255) * 54 + (p shr 8 and 255) * 183 + (p and 255) * 19) shr 8
    }
    return pixels
}

private fun edgeMask(bitmap: Bitmap): Bitmap {
    val width = 480
    val height = (width * bitmap.height / bitmap.width).coerceIn(16, 480)
    val sample = luma(bitmap, width, height)
    val pixels = IntArray(sample.size)
    for (y in 1 until height - 1) for (x in 1 until width - 1) {
        val i = y * width + x
        val dx = abs(sample[i - 1] - sample[i + 1])
        val dy = abs(sample[i - width] - sample[i + width])
        val alpha = ((dx + dy - 25) * 7).coerceIn(0, 235)
        pixels[i] = (alpha shl 24) or 0xffffff
    }
    return Bitmap.createBitmap(pixels, width, height, Bitmap.Config.ARGB_8888)
}

enum class PeakColor(val label: String, val color: Color) {
    GREEN("绿色", Color(0xff56ff89)), RED("红色", Color(0xffff404c)),
    BLUE("蓝色", Color(0xff409aff)), WHITE("白色", Color(0xfff8fbff))
}

class VideoPainter {
    private val imagePaint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val maskPaint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val destination = RectF()
    private val gpu = if (Build.VERSION.SDK_INT >= 33) runCatching { GpuPeaking() }.getOrNull() else null
    fun draw(canvas: android.graphics.Canvas, frame: VideoFrame, rect: Rect, peaking: PeakColor?) {
        frame.useBitmap { bitmap ->
            destination.set(rect.left, rect.top, rect.right, rect.bottom)
            if (peaking != null && gpu != null && canvas.isHardwareAccelerated) {
                gpu.draw(canvas, bitmap, destination, peaking.color)
            } else {
                canvas.drawBitmap(bitmap, null, destination, imagePaint)
                if (peaking != null) frame.peakMask.value?.let {
                    maskPaint.colorFilter = PorterDuffColorFilter(peaking.color.toArgb(), PorterDuff.Mode.SRC_IN)
                    canvas.drawBitmap(it, null, destination, maskPaint)
                }
            }
        }
    }
}

@RequiresApi(33)
private class GpuPeaking {
    private val shader = RuntimeShader("""
        uniform shader image;
        uniform float stepSize;
        uniform float3 tint;
        float luma(float2 p) {
            return dot(float3(image.eval(p).rgb), float3(0.2126, 0.7152, 0.0722));
        }
        half4 main(float2 p) {
            float2 dx = float2(stepSize, 0.0);
            float2 dy = float2(0.0, stepSize);
            float edge = abs(luma(p + dx) - luma(p - dx)) + abs(luma(p + dy) - luma(p - dy));
            float amount = smoothstep(0.10, 0.31, edge) * 0.92;
            return half4(mix(float3(image.eval(p).rgb), tint, amount), 1.0);
        }
    """.trimIndent())
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG).apply { shader = this@GpuPeaking.shader }
    private var previous: Bitmap? = null

    fun draw(canvas: android.graphics.Canvas, bitmap: Bitmap, rect: RectF, tint: Color) {
        if (previous !== bitmap) {
            val input = BitmapShader(bitmap, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
            input.setFilterMode(BitmapShader.FILTER_MODE_LINEAR)
            shader.setInputShader("image", input)
            shader.setFloatUniform("stepSize", (bitmap.width / 760f).coerceIn(0.8f, 2.5f))
            previous = bitmap
        }
        shader.setFloatUniform("tint", tint.red, tint.green, tint.blue)
        canvas.save()
        canvas.translate(rect.left, rect.top)
        canvas.scale(rect.width() / bitmap.width, rect.height() / bitmap.height)
        canvas.drawRect(0f, 0f, bitmap.width.toFloat(), bitmap.height.toFloat(), paint)
        canvas.restore()
    }
}
