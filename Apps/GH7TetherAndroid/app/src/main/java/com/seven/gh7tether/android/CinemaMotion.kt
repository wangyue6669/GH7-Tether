package com.seven.gh7tether.android

import android.graphics.RenderEffect
import android.graphics.RuntimeShader
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.core.EaseInOut
import androidx.compose.animation.core.Easing
import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.lerp
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.asComposeRenderEffect
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import kotlin.math.*

internal val CinemaBlue = Color(0xff2d7ff9)
internal val ToolRailBlack = Color(0xff090c12)
internal val NavRailBlack = Color(0xff05070b)
internal val HeroSpring: SpringSpec<Float> = spring(dampingRatio = 0.81f, stiffness = 170f)
internal const val BOOT_SECONDS = 3.80f
internal const val BOOT_SKIP_SECONDS = 0.18f
internal const val GENIE_MIDFLIGHT = 0.46f
internal const val GENIE_OPEN_MS = 480
internal const val GENIE_CLOSE_MS = 420

internal fun smoothStep(a: Float, b: Float, x: Float): Float {
    val t = ((x - a) / (b - a)).coerceIn(0f, 1f)
    return t * t * (3 - 2 * t)
}

internal data class GenieSection(val left: Float, val right: Float, val top: Float, val bottom: Float)
internal fun genieSection(x: Float, p: Float, outlet: Offset, rect: Rect, unit: Float = 1f): GenieSection {
    val left = lerp(outlet.x - 5f * unit, rect.left, smoothStep(0f, .74f, p))
    val right = lerp(outlet.x + 5f * unit, rect.right, smoothStep(.36f, 1f, p))
    val u = ((x - left) / max(unit, right - left)).coerceIn(0f, 1f)
    val bend = (1f - smoothStep(.47f, 1f, p)) * (.5f - .5f * cos(PI.toFloat() * u))
    val neck = min(13f * unit, rect.height)
    val half = .5f * lerp(neck, rect.height, smoothStep(0f, .43f, p))
    return GenieSection(left, right, lerp(rect.center.y - half, outlet.y - neck * .5f, bend),
        lerp(rect.center.y + half, outlet.y + neck * .5f, bend))
}

internal fun dialGlide(start: Float, travel: Float, seconds: Float) = start + travel * (1f - exp(-5.4f * seconds))
internal fun elasticDial(position: Float, end: Float): Float {
    val edge = position.coerceIn(0f, end)
    val excess = position - edge
    return edge + .66f * excess / (1.7f + abs(excess))
}

internal enum class CinemaAnchor {
    ROOT, STAGE_REC, STAGE_CAMERA, STAGE_CARD, STAGE_LINK, HUD_CAMERA, HUD_BATTERY, MONITOR_REC, DOCK_LINK, VIEWPORT, MENU
}

internal class CinemaAnchors {
    private val anchors = mutableStateMapOf<CinemaAnchor, Rect>()
    operator fun get(key: CinemaAnchor): Rect? = anchors[key]
    fun set(key: CinemaAnchor, bounds: Rect) { if (anchors[key] != bounds) anchors[key] = bounds }
}

internal fun Modifier.anchor(anchors: CinemaAnchors?, key: CinemaAnchor): Modifier =
    if (anchors == null) this else onGloballyPositioned { anchors.set(key, it.boundsInRoot()) }

@Composable
internal fun Modifier.cinemaPress(enabled: Boolean = true, onLongClick: (() -> Unit)? = null,
                                  onClick: () -> Unit): Modifier {
    val source = remember { MutableInteractionSource() }
    val pressed by source.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) .93f else 1f, spring(.69f, 360f), label = "按键回弹")
    return graphicsLayer { scaleX = scale; scaleY = scale }.combinedClickable(interactionSource = source,
        indication = null, enabled = enabled, role = Role.Button, onClick = onClick, onLongClick = onLongClick)
}

@Composable
internal fun RollingValue(text: String, size: Int, color: Color = Ink, modifier: Modifier = Modifier) {
    AnimatedContent(text, modifier, transitionSpec = {
        ContentTransform(slideInVertically(tween(190)) { it / 2 } + fadeIn(tween(190)),
            slideOutVertically(tween(170)) { -it / 2 } + fadeOut(tween(140)))
    }, label = "滚动读数") { value -> Mono(value, size, color, bold = true) }
}

@Composable
internal fun HeroFlight(anchors: CinemaAnchors, progress: State<Float>) {
    Canvas(Modifier.fillMaxSize()) {
        val p = progress.value.coerceIn(0f, 1f)
        if (p <= 0.005f || p >= 0.995f) return@Canvas
        val root = anchors[CinemaAnchor.ROOT]?.topLeft ?: Offset.Zero
        val card = anchors[CinemaAnchor.STAGE_CARD]
        val jewel = anchors[CinemaAnchor.STAGE_REC]
        val center = root + this.center
        val origin = card?.center ?: center
        val opacity = (smoothStep(0f, .13f, p) * (1f - smoothStep(.86f, 1f, p))).coerceIn(0f, 1f)

        fun travel(start: Offset, outlet: CinemaAnchor, arc: Float): Offset {
            val end = anchors[outlet]?.center ?: return start - root
            return lerp(start, end, p) - root + Offset(0f, sin(p * PI).toFloat() * arc)
        }

        val rec = travel(jewel?.center ?: center + Offset(100.dp.toPx(), -16.dp.toPx()), CinemaAnchor.MONITOR_REC, -17.dp.toPx())
        val radius = lerp(4.dp.toPx(), 9.dp.toPx(), p)
        drawCircle(Brush.radialGradient(listOf(Ruby.copy(alpha = .6f * opacity), Color.Transparent), rec, radius * 2.6f),
            radius * 2.6f, rec)
        drawCircle(Ruby.copy(alpha = opacity), radius, rec)

        val cam = travel(anchors[CinemaAnchor.STAGE_CAMERA]?.center ?: origin, CinemaAnchor.HUD_CAMERA, -23.dp.toPx())
        gh7Body(cam, 23.dp.toPx(), opacity)
        drawCircle(Lime.copy(alpha = opacity * p), 2.3.dp.toPx(), cam + Offset(9.dp.toPx(), -6.dp.toPx()))

        val pack = travel(origin, CinemaAnchor.HUD_BATTERY, -12.dp.toPx())
        val width = lerp((card?.width ?: 120.dp.toPx()) * .58f, 44.dp.toPx(), p)
        val height = lerp(30.dp.toPx(), 17.dp.toPx(), p)
        drawRoundRect(lerp(Panel, Lime.copy(alpha = .24f), p).copy(alpha = opacity * .82f),
            pack - Offset(width / 2, height / 2), Size(width, height), CornerRadius(height * .4f))
        drawRoundRect(Lime.copy(alpha = opacity * p * .66f), pack - Offset(width / 2, height / 2),
            Size(width, height), CornerRadius(height * .4f), style = Stroke(1.dp.toPx()))

        val link = travel(anchors[CinemaAnchor.STAGE_LINK]?.center ?: origin, CinemaAnchor.DOCK_LINK, 21.dp.toPx())
        wifiGlyph(link, 17.dp.toPx(), CinemaBlue.copy(alpha = opacity))
    }
}

internal fun DrawScope.wifiGlyph(center: Offset, width: Float, tint: Color) {
    for (i in 1..3) {
        val r = width * (.16f * i)
        drawArc(tint, 225f, 90f, false, center - Offset(r, r), Size(r * 2, r * 2), style = Stroke(width * .075f))
    }
    drawCircle(tint, width * .062f, center)
}

@Composable
internal fun GenieLayer(
    anchors: CinemaAnchors, open: Boolean, pinned: Boolean, photo: VideoFrame?, foreground: @Composable () -> VideoFrame?
) {
    val progress = animateFloatAsState(if (open || pinned) 1f else 0f,
        if (open) tween(GENIE_OPEN_MS, easing = EaseInOut) else tween(GENIE_CLOSE_MS,
            easing = androidx.compose.animation.core.CubicBezierEasing(.42f, 0f, .28f, 1f)), label = "菜单神灯")
    val p = if (pinned) GENIE_MIDFLIGHT else progress.value
    if (p <= .001f) return
    val bounds = anchors[CinemaAnchor.VIEWPORT] ?: return
    if (bounds.width <= 1 || bounds.height <= 1) return
    val root = anchors[CinemaAnchor.ROOT]?.topLeft ?: Offset.Zero
    val outlet = (anchors[CinemaAnchor.MENU]?.center ?: bounds.bottomRight) - root
    val target = fitRect(bounds.translate(-root), 1.5f)
    val shader = remember { if (Build.VERSION.SDK_INT >= 33) runCatching { AndroidGenie() }.getOrNull() else null }
    val painter = remember { VideoPainter() }
    val actual = photo ?: foreground()
    var departure by remember { mutableStateOf<VideoFrame?>(null) }
    SideEffect { if (open && actual != null) departure = actual }
    val image = if (open) actual ?: departure else departure ?: actual
    Canvas(Modifier.fillMaxSize().graphicsLayer {
        if (p >= .999f) return@graphicsLayer
        if (Build.VERSION.SDK_INT >= 33 && shader != null) {
            renderEffect = shader.effect(p, outlet, target, density)
        } else {
            alpha = p
            scaleX = p
            scaleY = .25f + .75f * p
            transformOrigin = androidx.compose.ui.graphics.TransformOrigin(
                (outlet.x / size.width).coerceIn(0f, 1f), (outlet.y / size.height).coerceIn(0f, 1f))
        }
    }) {
        drawRoundRect(Color(0xff10131a), target.topLeft, target.size, CornerRadius(7.dp.toPx()))
        if (image != null) painter.draw(drawContext.canvas.nativeCanvas, image, target, null)
        drawRoundRect(Gold.copy(alpha = .38f), target.topLeft, target.size, CornerRadius(4.dp.toPx()), style = Stroke(.6.dp.toPx()))
    }
}

@RequiresApi(33)
private class AndroidGenie {
    // Same inverse geometry as MenuGenieEffect.metal, evaluated in Android screen pixels.
    private val shader = RuntimeShader("""
        uniform shader image;
        uniform float progress;
        uniform float2 outlet;
        uniform float4 rect;
        uniform float unit;
        half4 main(float2 position) {
            float left = mix(outlet.x - 5.0*unit, rect.x, smoothstep(0.0, 0.74, progress));
            float right = mix(outlet.x + 5.0*unit, rect.x + rect.z, smoothstep(0.36, 1.0, progress));
            float u = clamp((position.x - left) / max(unit, right - left), 0.0, 1.0);
            float bend = (1.0 - smoothstep(0.47, 1.0, progress)) * (0.5 - 0.5*cos(3.14159265359*u));
            float neck = min(13.0*unit, rect.w);
            float halfHeight = 0.5 * mix(neck, rect.w, smoothstep(0.0, 0.43, progress));
            float center = rect.y + rect.w * 0.5;
            float top = mix(center - halfHeight, outlet.y - neck*0.5, bend);
            float bottom = mix(center + halfHeight, outlet.y + neck*0.5, bend);
            float edge = min(min(position.x - left, right - position.x), min(position.y - top, bottom - position.y));
            float coverage = smoothstep(-0.25*unit, 0.25*unit, edge) * smoothstep(0.001, 0.06, progress);
            if (coverage <= 0.0) return half4(0.0);
            float v = clamp((position.y - top)/max(unit, bottom - top), 0.0, 1.0);
            return image.eval(rect.xy + float2(u,v)*rect.zw) * half(coverage);
        }
    """.trimIndent())

    fun effect(p: Float, outlet: Offset, rect: Rect, unit: Float): androidx.compose.ui.graphics.RenderEffect {
        shader.setFloatUniform("progress", p)
        shader.setFloatUniform("outlet", outlet.x, outlet.y)
        shader.setFloatUniform("rect", rect.left, rect.top, rect.width, rect.height)
        shader.setFloatUniform("unit", unit)
        return RenderEffect.createRuntimeShaderEffect(shader, "image").asComposeRenderEffect()
    }
}

internal fun fitRect(bounds: Rect, aspect: Float): Rect {
    val width = min(bounds.width, bounds.height * aspect)
    val height = width / aspect
    return Rect(bounds.center - Offset(width * .5f, height * .5f), Size(width, height))
}

internal fun DrawScope.laserTally(rect: Rect, progress: Float, breathing: Float, outlet: Offset? = null) {
    val p = progress.coerceIn(0f, 1f)
    if (p <= 0f || rect.width < 9f || rect.height < 9f) return
    val inside = rect.deflate(1.25.dp.toPx())
    val start = Offset(inside.right, inside.center.y)
    val stop = Offset(inside.left, inside.center.y)
    val measure = PathMeasure()
    for (y in listOf(inside.top, inside.bottom)) {
        val source = Path().apply {
            outlet?.let { moveTo(it.x, it.y); lineTo(start.x, start.y) } ?: moveTo(start.x, start.y)
            lineTo(inside.right, y)
            lineTo(inside.left, y)
            lineTo(stop.x, stop.y)
        }
        measure.setPath(source, false)
        val portion = Path()
        measure.getSegment(0f, measure.length * p, portion)
        drawPath(portion, Ruby.copy(alpha = .10f + .12f * breathing), style = Stroke(10.dp.toPx()))
        drawPath(portion, Ruby.copy(alpha = .52f), style = Stroke(4.dp.toPx()))
        drawPath(portion, Ruby.copy(alpha = .86f + .14f * breathing), style = Stroke(2.dp.toPx()))
        if (p < .995f) {
            val head = Path()
            measure.getSegment(measure.length * (p - .14f).coerceAtLeast(0f), measure.length * p, head)
            drawPath(head, Color(0xffff9b93), style = Stroke(1.5.dp.toPx()))
        }
    }
}
