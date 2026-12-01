package com.seven.gh7tether.android

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.AnimationVector1D
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.drag
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.min
import kotlin.math.roundToInt

enum class Guide(val label: String) {
    OFF("参考线关闭"), THIRDS("三分线"), SCOPE("2.39:1 电影遮幅"), SAFE("90% 安全框")
}

@Composable
fun Viewfinder(frame: @Composable () -> VideoFrame?, modifier: Modifier, guide: Guide, peak: PeakColor?,
               recording: Boolean, menu: Boolean, shutter: Animatable<Float, AnimationVector1D>,
               tap: (Int, Int) -> Boolean, doubleTap: () -> Unit,
               gateAspect: Float?, gatePending: Boolean, keepMenuBackground: Boolean) {
    val image = frame()
    val painter = remember { VideoPainter() }
    var lens by remember { mutableStateOf<Offset?>(null) }
    var marker by remember { mutableStateOf<Offset?>(null) }
    var tapCount by remember { mutableIntStateOf(0) }
    val focusAnimation = remember { Animatable(0f) }
    val aspect by animateFloatAsState(gateAspect ?: image?.aspect ?: 16f / 9f, spring(.82f, 171f), label = "电影片门")
    val menuOpen by animateFloatAsState(if (menu) 1f else 0f, tween(220), label = "菜单背景")
    val gate by animateFloatAsState(if (gatePending) 1f else 0f, tween(if (gatePending) 135 else 275), label = "画幅预判")
    val thirds by animateFloatAsState(if (guide == Guide.THIRDS) 1f else 0f, spring(.82f, 269f), label = "三分线")
    val safe by animateFloatAsState(if (guide == Guide.SAFE) 1f else 0f, spring(.82f, 269f), label = "安全框")
    val scopeMask by animateFloatAsState(if (guide == Guide.SCOPE) 1f else 0f, spring(.81f, 189f), label = "电影遮幅")
    var lastLens by remember { mutableStateOf<Offset?>(null) }
    SideEffect { if (lens != null) lastLens = lens }
    val lensStrength by animateFloatAsState(if (lens != null) 1f else 0f, spring(.70f, 380f), label = "2.5倍放大镜")
    val tallyProgress by animateFloatAsState(if (recording) 1f else 0f,
        if (recording) spring(.91f, 132f) else tween(430, easing = CubicBezierEasing(.64f, 0f, .82f, .55f)),
        label = "镭射进退")
    val currentTap by rememberUpdatedState(tap)
    val currentDoubleTap by rememberUpdatedState(doubleTap)
    val currentAspect by rememberUpdatedState(aspect)
    val hasImage by rememberUpdatedState(image != null)
    val isCameraMenu by rememberUpdatedState(menu)
    val tally = if (recording) {
        val transition = rememberInfiniteTransition(label = "录像边框")
        transition.animateFloat(initialValue = 0f, targetValue = 1f, animationSpec =
            infiniteRepeatable(tween(1600, easing = LinearEasing), RepeatMode.Reverse), label = "Tally")
    } else null

    LaunchedEffect(tapCount) {
        if (marker != null) {
            focusAnimation.snapTo(1f)
            focusAnimation.animateTo(0.55f, spring(dampingRatio = .64f, stiffness = 370f))
            delay(430)
            focusAnimation.animateTo(0f, tween(170))
            marker = null
        }
    }
    Box(modifier.clip(RoundedCornerShape(8.dp)).background(Color.Black)
        .semantics { contentDescription = "取景器" }
        .pointerInput(Unit) {
            coroutineScope {
                var pending: Job? = null
                var lastTapTime = 0L
                var lastTapPosition = Offset.Zero
                var firstTapHandled = false
                fun singleTap(location: Offset, area: IntSize) {
                    val rect = viewport(Size(area.width.toFloat(), area.height.toFloat()), if (isCameraMenu) 1.5f else currentAspect)
                    if (!hasImage || !rect.contains(location)) return
                    val normalized = Offset((location.x - rect.left) / rect.width, (location.y - rect.top) / rect.height)
                    if (currentTap((normalized.x * 999).roundToInt(), (normalized.y * 999).roundToInt()) && !isCameraMenu) {
                        marker = normalized
                        tapCount++
                    }
                }
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val area = size
                    down.consume()
                    var ended = false
                    val up = withTimeoutOrNull(360) {
                        waitForUpOrCancellation().also { ended = true }
                    }
                    if (!ended) {
                        val bounds = viewport(Size(area.width.toFloat(), area.height.toFloat()), if (isCameraMenu) 1.5f else currentAspect)
                        if (hasImage && bounds.contains(down.position) && !isCameraMenu) {
                            lens = down.position
                            try {
                                drag(down.id) { change ->
                                    lens = Offset(change.position.x.coerceIn(bounds.left, bounds.right),
                                        change.position.y.coerceIn(bounds.top, bounds.bottom))
                                    change.consume()
                                }
                            } finally { lens = null }
                        }
                    } else if (up != null) {
                        up.consume()
                        val delta = up.uptimeMillis - lastTapTime
                        if (!firstTapHandled && delta in 40..viewConfiguration.doubleTapTimeoutMillis &&
                            (up.position - lastTapPosition).getDistance() < 54.dp.toPx()) {
                            pending?.cancel()
                            firstTapHandled = true
                            currentDoubleTap()
                        } else {
                            if (pending?.isActive == true && !firstTapHandled) singleTap(lastTapPosition, area)
                            pending?.cancel()
                            lastTapTime = up.uptimeMillis
                            lastTapPosition = up.position
                            firstTapHandled = false
                            val point = up.position
                            pending = launch {
                                delay(viewConfiguration.doubleTapTimeoutMillis)
                                firstTapHandled = true
                                singleTap(point, area)
                            }
                        }
                    }
                }
            }
        }) {
        if (image == null) Mono("等待实时取景", 12, Muted, Modifier.align(Alignment.Center))
        Canvas(Modifier.fillMaxSize().graphicsLayer {
            if (gate > .02f && android.os.Build.VERSION.SDK_INT >= 31) {
                val radius = (.25f + gate * 2.25f).dp.toPx()
                renderEffect = BlurEffect(radius, radius, TileMode.Clamp)
            }
        }) {
            val target = viewport(size, aspect.coerceIn(.2f, 5f))
            val canvas = drawContext.canvas.nativeCanvas
            val line = 1.dp.toPx()
            if (image != null) {
                if (!menu || keepMenuBackground) {
                    clipRect(target.left, target.top, target.right, target.bottom) {
                        val width = maxOf(target.width, target.height * image.aspect)
                        val height = width / image.aspect
                        val source = Rect(target.center - Offset(width / 2, height / 2), Size(width, height))
                        painter.draw(canvas, image, source, peak)
                    }
                }
                if (menuOpen > 0.01f) {
                    drawRect(Color.Black.copy(alpha = .64f * menuOpen), target.topLeft, target.size)
                }
                if (gate > .01f) drawRect(Color.Black.copy(alpha = .29f * gate), target.topLeft, target.size)
                if (!menu) clipRect(target.left, target.top, target.right, target.bottom) {
                    if (thirds > .01f) for (index in 1..2) {
                        val x = target.left + target.width * index / 3
                        val y = target.top + target.height * index / 3
                        val ink = Color.White.copy(alpha = .52f * thirds.coerceIn(0f, 1f))
                        drawLine(ink, Offset(x, target.top), Offset(x, target.bottom), line)
                        drawLine(ink, Offset(target.left, y), Offset(target.right, y), line)
                    }
                    val shade = ((target.height - target.width / 2.39f) / 2).coerceAtLeast(0f) * scopeMask.coerceIn(0f, 1f)
                    if (shade > .5f) {
                        drawRect(Color.Black.copy(alpha = .86f), target.topLeft, Size(target.width, shade))
                        drawRect(Color.Black.copy(alpha = .86f), Offset(target.left, target.bottom - shade), Size(target.width, shade))
                        for (y in listOf(target.top + shade, target.bottom - shade)) {
                            drawLine(Gold.copy(alpha = .54f), Offset(target.left, y), Offset(target.right, y), line)
                        }
                    }
                    if (safe > .01f) drawRect(Color.White.copy(alpha = .62f * safe.coerceIn(0f, 1f)),
                        target.topLeft + Offset(target.width * .05f, target.height * .05f),
                        Size(target.width * .90f, target.height * .90f), style = Stroke(line))
                }
            }
            laserTally(target, tallyProgress, tally?.value ?: 0f)
            marker?.let { point ->
                val pos = target.topLeft + Offset(target.width * point.x, target.height * point.y)
                val amount = focusAnimation.value
                val radius = (16 + amount * 13).dp.toPx()
                val corner = 8.dp.toPx()
                val tone = Lime.copy(alpha = (amount * 2f).coerceIn(0f, 1f))
                for (xSign in listOf(-1, 1)) for (ySign in listOf(-1, 1)) {
                    val origin = pos + Offset(radius * xSign, radius * ySign)
                    drawLine(tone, origin, origin - Offset(corner * xSign, 0f), line * 1.5f)
                    drawLine(tone, origin, origin - Offset(0f, corner * ySign), line * 1.5f)
                }
            }
            val lensPoint = lens ?: lastLens
            if (lensPoint != null && image != null && lensStrength > .015f) {
                val r = min(58.dp.toPx(), size.height * .30f) * lensStrength.coerceIn(.02f, 1.12f)
                val c = Offset(lensPoint.x.coerceIn(r, size.width - r),
                    (lensPoint.y - r * .6f).coerceIn(r, size.height - r))
                val path = Path().apply { addOval(Rect(c - Offset(r, r), Size(r * 2, r * 2))) }
                clipPath(path) {
                    drawCircle(Color.Black, r, c)
                    val width = maxOf(target.width, target.height * image.aspect)
                    val height = width / image.aspect
                    val picture = Rect(target.center - Offset(width / 2, height / 2), Size(width, height))
                    val topLeft = c - (lensPoint - picture.topLeft) * 2.5f
                    painter.draw(canvas, image, Rect(topLeft, picture.size * 2.5f), peak)
                    drawLine(Ink.copy(alpha = 0.8f), c - Offset(r * 0.35f, 0f), c + Offset(r * 0.35f, 0f), line)
                    drawLine(Ink.copy(alpha = 0.8f), c - Offset(0f, r * 0.35f), c + Offset(0f, r * 0.35f), line)
                }
                drawCircle(Ink, r, c, style = Stroke(line))
                val label = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = android.graphics.Color.WHITE
                    textSize = 12.dp.toPx()
                    textAlign = android.graphics.Paint.Align.CENTER
                    setShadowLayer(3.dp.toPx(), 0f, 0f, android.graphics.Color.BLACK)
                }
                canvas.drawText("2.5×", c.x, c.y + r * 0.75f, label)
            }
            val flash = shutter.value
            if (flash > 0f) drawRect(Color.Black.copy(alpha = flash), target.topLeft, target.size)
        }
        if (menu) Mono("机身 MENU", 10, Gold,
            Modifier.align(Alignment.TopStart).padding(8.dp).background(Night, RoundedCornerShape(4.dp)).padding(4.dp))
    }
}

private fun viewport(size: Size, aspect: Float): Rect = fitRect(Rect(Offset.Zero, size), aspect)
