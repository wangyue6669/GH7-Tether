package com.seven.gh7tether.android

import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

internal fun DrawScope.gh7Body(center: Offset = this.center, width: Float = size.width, alpha: Float = 1f) {
    val sx = width / 36f
    val origin = center - Offset(width / 2, 14 * sx)
    fun p(x: Float, y: Float) = origin + Offset(x * sx, y * sx)
    fun s(w: Float, h: Float) = Size(w * sx, h * sx)
    drawRoundRect(Color(0xff8c8c8c).copy(alpha = alpha), p(3.5f, 5f), s(6.2f, 3f), CornerRadius(.9f * sx))
    val finder = Path().apply {
        val points = listOf(p(11.5f, 8.5f), p(14f, 1.8f), p(22f, 1.8f), p(24.5f, 8.5f))
        moveTo(points.first().x, points.first().y)
        points.drop(1).forEach { lineTo(it.x, it.y) }
        close()
    }
    drawPath(finder, Color(0xff9e9e9e).copy(alpha = alpha))
    drawRoundRect(Color(0xff757d8c).copy(alpha = alpha), p(2.5f, 7.5f), s(31f, 17.5f), CornerRadius(2.7f * sx))
    drawCircle(Color(0xff141821).copy(alpha = alpha), 7 * sx, p(18f, 16.3f))
    drawCircle(Color.White.copy(alpha = .54f * alpha), 4.8f * sx, p(18f, 16.3f), style = Stroke(.7f * sx))
    drawCircle(Color.Black.copy(alpha = alpha), 2.7f * sx, p(18f, 16.3f))
}

internal enum class MonitorGlyph { GRID, AUTOFOCUS, APERTURE, MENU, VIDEO, GEAR, CARD, USB }

internal fun DrawScope.monitorGlyph(glyph: MonitorGlyph, tone: Color) {
    val unit = min(size.width, size.height) / 24f
    val origin = center - Offset(12 * unit, 12 * unit)
    fun p(x: Float, y: Float) = origin + Offset(x * unit, y * unit)
    fun line(x: Float, y: Float, x2: Float, y2: Float, width: Float = 1.55f) {
        drawLine(tone, p(x, y), p(x2, y2), width * unit, StrokeCap.Round)
    }
    fun outline(x: Float, y: Float, w: Float, h: Float, radius: Float) {
        drawRoundRect(tone, p(x, y), Size(w * unit, h * unit), CornerRadius(radius * unit),
            style = Stroke(1.55f * unit))
    }
    fun path(points: List<Offset>, closed: Boolean = false) = Path().apply {
        moveTo(points.first().x, points.first().y)
        points.drop(1).forEach { lineTo(it.x, it.y) }
        if (closed) close()
    }
    fun stroke(path: Path) = drawPath(path, tone, style = Stroke(1.55f * unit, cap = StrokeCap.Round, join = StrokeJoin.Round))
    when (glyph) {
        MonitorGlyph.GRID -> {
            outline(3f, 3f, 18f, 18f, 2f)
            for (edge in listOf(9f, 15f)) {
                line(3.5f, edge, 20.5f, edge, 1.25f)
                line(edge, 3.5f, edge, 20.5f, 1.25f)
            }
        }
        MonitorGlyph.AUTOFOCUS -> {
            stroke(path(listOf(p(3f, 8f), p(3f, 4f), p(8f, 4f))))
            stroke(path(listOf(p(16f, 4f), p(21f, 4f), p(21f, 8f))))
            stroke(path(listOf(p(21f, 16f), p(21f, 20f), p(16f, 20f))))
            stroke(path(listOf(p(8f, 20f), p(3f, 20f), p(3f, 16f))))
            drawCircle(tone, 2.4f * unit, center, style = Stroke(1.45f * unit))
        }
        MonitorGlyph.APERTURE -> {
            drawCircle(tone, 9f * unit, center, style = Stroke(1.5f * unit))
            repeat(6) { n ->
                val angle = n * PI / 3 - PI / 2
                val inside = angle + 1.1
                stroke(path(listOf(center + Offset(cos(angle).toFloat(), sin(angle).toFloat()) * 8.6f * unit,
                    center + Offset(cos(inside).toFloat(), sin(inside).toFloat()) * 4.3f * unit)))
            }
        }
        MonitorGlyph.MENU -> {
            outline(2.5f, 4f, 19f, 16f, 2.1f)
            for (y in listOf(8f, 12f, 16f)) {
                drawCircle(tone, .85f * unit, p(6.3f, y))
                line(9.4f, y, 17.9f, y, 1.2f)
            }
        }
        MonitorGlyph.VIDEO -> {
            outline(2.1f, 6f, 12.4f, 12f, 2f)
            stroke(path(listOf(p(14.5f, 10.4f), p(21.6f, 6.8f), p(21.6f, 17.2f), p(14.5f, 13.6f))))
        }
        MonitorGlyph.GEAR -> {
            val teeth = List(40) { n ->
                val angle = n * 2 * PI / 40 - PI / 2
                val radius = if (n % 5 in 1..2) 9.4f else 7.5f
                center + Offset(cos(angle).toFloat(), sin(angle).toFloat()) * radius * unit
            }
            stroke(path(teeth, true))
            drawCircle(tone, 3.1f * unit, center, style = Stroke(1.45f * unit))
        }
        MonitorGlyph.CARD -> {
            stroke(path(listOf(p(5f, 3f), p(16f, 3f), p(19f, 6f), p(19f, 20.5f), p(5f, 20.5f)), true))
            for (x in listOf(8f, 11f, 14f)) line(x, 6f, x, 9f, 1.15f)
        }
        MonitorGlyph.USB -> {
            outline(7f, 4f, 10f, 9f, 2f)
            line(10f, 2f, 10f, 4f)
            line(14f, 2f, 14f, 4f)
            line(12f, 13f, 12f, 21f)
        }
    }
}
