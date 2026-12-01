package com.seven.gh7tether.android

import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.graphics.Typeface
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlin.math.*

@Composable
fun Mono(text: String, size: Int = 12, color: Color = Ink, modifier: Modifier = Modifier, bold: Boolean = false) {
    Text(text, modifier, color, fontSize = size.sp, lineHeight = (size + 2).sp, fontFamily = FontFamily.Monospace,
        fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal, maxLines = 1, overflow = TextOverflow.Ellipsis)
}

@Composable
fun ConsoleButton(label: String, modifier: Modifier = Modifier, accent: Color = Ink, enabled: Boolean = true,
                  selected: Boolean = false, action: () -> Unit) {
    val shape = RoundedCornerShape(8.dp)
    Box(modifier.defaultMinSize(minHeight = 34.dp)
        .background(if (selected) accent.copy(alpha = 0.14f) else Panel, shape)
        .border(1.dp, if (selected) accent.copy(alpha = 0.55f) else StrokeColor, shape)
        .cinemaPress(enabled = enabled, onClick = action).padding(horizontal = 10.dp, vertical = 4.dp),
        contentAlignment = Alignment.Center) {
        Mono(label, 12, if (enabled) accent else Muted.copy(alpha = 0.55f), bold = true)
    }
}

@Composable
fun ConsoleDialog(title: String, dismiss: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    Dialog(onDismissRequest = dismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        val dialogWindow = (androidx.compose.ui.platform.LocalView.current.parent as? androidx.compose.ui.window.DialogWindowProvider)?.window
        SideEffect { dialogWindow?.let(::applyCinemaImmersion) }
        Surface(Modifier.padding(horizontal = 20.dp, vertical = 8.dp).widthIn(max = 625.dp).fillMaxWidth()
            .heightIn(max = 440.dp), shape = RoundedCornerShape(18.dp), color = Color(0xff111316),
            border = androidx.compose.foundation.BorderStroke(1.dp, StrokeColor)) {
            Column(Modifier.padding(horizontal = 18.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(title, Modifier.weight(1f), fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
                    ConsoleButton("关闭", action = dismiss)
                }
                content()
            }
        }
    }
}

@Composable
internal fun Standby(skipBoot: Boolean, connect: () -> Unit, demo: () -> Unit, diagnostics: () -> Unit, chooser: Boolean,
            settled: () -> Unit, error: String?, anchors: CinemaAnchors) {
    var playing by remember { mutableStateOf(!skipBoot) }
    var progress by remember { mutableFloatStateOf(if (skipBoot) 0.74f else 0f) }
    var skipped by remember { mutableStateOf(false) }
    var opacity by remember { mutableFloatStateOf(1f) }
    var menu by remember { mutableStateOf(false) }
    LaunchedEffect(playing, skipped) {
        if (!playing) return@LaunchedEffect
        val start = withFrameNanos { it }
        val initial = progress
        while (true) {
            val elapsed = (withFrameNanos { it } - start) / 1e9f
            if (skipped) {
                opacity = 1 - smooth(elapsed, 0f, BOOT_SKIP_SECONDS)
                if (elapsed >= BOOT_SKIP_SECONDS) break
            } else {
                progress = (initial + elapsed / BOOT_SECONDS).coerceAtMost(1f)
                if (progress >= 1f) break
            }
        }
        playing = false
        skipped = false
        opacity = 1f
        progress = 0.74f
        settled()
    }
    BackHandler(playing) { skipped = true }
    BoxWithConstraints(Modifier.fillMaxSize().background(Color.Black)) {
        val unit = minOf(maxWidth / 720, maxHeight / 370)
        if (skipped) BootGraphic(.74f, 1f - opacity)
        BootGraphic(progress, opacity, anchors)
        if (!playing && !chooser && error != null) {
            Mono(error, 11, Ruby, Modifier.align(Alignment.BottomCenter).padding(bottom = 18.dp))
        }
        if (playing) {
            Box(Modifier.fillMaxSize().pointerInput(Unit) { detectTapGestures { skipped = true } })
        }
        val visible = !playing || progress >= 0.84f || skipped
        AnimatedVisibility(visible && !chooser, Modifier.align(Alignment.Center).offset(y = unit * 82),
            enter = fadeIn(tween(180)), exit = fadeOut(tween(180))) {
            val shape = RoundedCornerShape(28.dp)
            Box {
                Row(Modifier.background(Brush.verticalGradient(listOf(Color(0xff25282d), Color(0xff111215))), shape)
                    .border(1.dp, Color(0xff414348), shape)
                    .anchor(anchors, CinemaAnchor.STAGE_CARD)
                    .cinemaPress(enabled = !playing, onClick = connect, onLongClick = { menu = true })
                    .padding(horizontal = 23.dp, vertical = 10.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Canvas(Modifier.size(14.dp).anchor(anchors, CinemaAnchor.STAGE_LINK)) {
                        for (i in 0..2) drawArc(Mist, 222f, 96f, false, style = Stroke(1.dp.toPx()),
                            topLeft = Offset(size.width * (i + 1) / 8, size.height * (i + 1) / 8),
                            size = androidx.compose.ui.geometry.Size(size.width * (6 - i * 2) / 8, size.height * (6 - i * 2) / 8))
                        drawCircle(Mist, 1.dp.toPx(), Offset(size.width / 2, size.height * 0.6f))
                    }
                    Text("连接", fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                }
                DropdownMenu(menu, { menu = false }, containerColor = Panel) {
                    DropdownMenuItem(text = { Text("重播开机动画") }, onClick = {
                        menu = false
                        progress = 0f
                        playing = true
                    })
                    DropdownMenuItem(text = { Text("进入离线演示监看") }, onClick = { menu = false; demo() })
                    DropdownMenuItem(text = { Text("Wi-Fi Aware 硬件检测") }, onClick = { menu = false; diagnostics() })
                }
            }
        }
    }
}

private fun smooth(value: Float, start: Float, end: Float): Float {
    val t = ((value - start) / (end - start)).coerceIn(0f, 1f)
    return t * t * (3f - 2f * t)
}

@Composable
private fun BootGraphic(p: Float, opacity: Float, anchors: CinemaAnchors? = null) {
    val word = remember { Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.create("sans-serif-black", Typeface.BOLD)
    } }
    val caption = remember { Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.create("monospace", Typeface.NORMAL)
        textAlign = Paint.Align.CENTER
    } }
    Canvas(Modifier.fillMaxSize().onGloballyPositioned {
        val bounds = it.boundsInRoot()
        val u = min(bounds.width / 720, bounds.height / 370)
        val center = bounds.center + Offset(125 * u, -24 * u)
        anchors?.set(CinemaAnchor.STAGE_REC, androidx.compose.ui.geometry.Rect(center, 4.8f * u))
    }) {
        val u = min(size.width / 720, size.height / 370)
        val optics = smooth(p, 0f, 0.20f) * (1 - smooth(p, 0.36f, 0.62f)) * opacity
        if (optics > 0) {
            val lens = center - Offset(0f, 10 * u)
            val r = (68 + 16 * smooth(p, 0f, 0.48f)) * u
            val turn = (-0.32f + 0.32f * smooth(p, 0f, 0.42f))
            fun polar(angle: Double, radius: Float) = lens + Offset(cos(angle + turn).toFloat() * radius,
                sin(angle + turn).toFloat() * radius)
            drawCircle(Color(0xff6b808f).copy(alpha = 0.36f * optics), r, lens, style = Stroke(u))
            drawCircle(Color(0xff697d90).copy(alpha = 0.22f * optics), r * 0.72f, lens, style = Stroke(u))
            repeat(36) { i ->
                val angle = i * PI / 18 - PI / 2
                val color = if (i == 0) Ruby.copy(alpha = optics) else Muted.copy(alpha = 0.42f * optics)
                drawLine(color, polar(angle, r * if (i % 9 == 0) 0.90f else 0.94f), polar(angle, r), u)
            }
            repeat(8) { i ->
                val angle = i * PI / 4
                drawLine(Muted.copy(alpha = 0.31f * optics), polar(angle, r * 0.42f), polar(angle + 0.95, r * 0.72f), u)
            }
        }
        val reveal = 1 - (1 - smooth(p, 0.16f, 0.46f)).pow(3)
        val tracking = (16f - 5f * (1 - (1 - smooth(p, 0.16f, 0.52f)).pow(3))) * u
        word.textSize = (49f + 2.2f * (1f - reveal)) * u
        val letters = "LUMIX".map { it.toString() }
        val wordWidth = letters.sumOf { word.measureText(it).toDouble() }.toFloat() + tracking * 4
        val x = center.x - wordWidth / 2
        val y = center.y - 14 * u
        val baseline = y - (word.ascent() + word.descent()) / 2
        val path = android.graphics.Path()
        var left = x
        for (letter in letters) {
            val glyph = android.graphics.Path()
            word.getTextPath(letter, 0, letter.length, left, baseline, glyph)
            path.addPath(glyph)
            left += word.measureText(letter) + tracking
        }
        word.shader = LinearGradient(0f, y - 21 * u, 0f, y + 21 * u,
            intArrayOf(0xffffffff.toInt(), 0xffbdc5cd.toInt(), 0xff68717a.toInt()),
            floatArrayOf(0f, 0.55f, 1f), Shader.TileMode.CLAMP)
        word.alpha = (255 * reveal * opacity).toInt()
        val canvas = drawContext.canvas.nativeCanvas
        canvas.drawPath(path, word)
        if (p in 0.32f..0.70f) {
            val band = wordWidth * 0.55f
            val centerX = x - band + (wordWidth + 2 * band) * ((p - 0.32f) / 0.38f)
            val slant = tan(18 * PI / 180).toFloat() * band * .5f
            word.shader = LinearGradient(centerX - band / 2, y + slant, centerX + band / 2, y - slant,
                intArrayOf(0x00ffffff, 0xffffffff.toInt(), 0x00ffffff), null, Shader.TileMode.CLAMP)
            word.alpha = (180 * reveal * opacity).toInt()
            canvas.drawPath(path, word)
        }
        val dot = smooth(p, 0.38f, 0.56f) * opacity
        if (dot > 0) {
            val jewel = Offset(center.x + wordWidth / 2 + 14 * u, center.y - 24 * u)
            val pulse = sin(((p - 0.40f) / 0.34f).coerceIn(0f, 1f) * PI).toFloat()
            drawCircle(Brush.radialGradient(listOf(Ruby.copy(alpha = 0.50f * dot), Color.Transparent), jewel,
                (10 + pulse * 6) * u), (10 + pulse * 6) * u, jewel)
            drawCircle(Brush.radialGradient(listOf(Color(0xffffa2a8).copy(alpha = dot), Ruby.copy(alpha = dot),
                Color(0xffa00921).copy(alpha = dot)), jewel - Offset(u, u), 5.5f * u),
                4.8f * u * (0.6f + 0.4f * dot), jewel)
        }
        val rule = smooth(p, 0.42f, 0.68f)
        val line = center + Offset(0f, 16 * u)
        if (rule > 0) {
            val half = rule * 84 * u
            drawLine(Brush.horizontalGradient(listOf(Color.Transparent, Muted.copy(alpha = 0.55f * opacity),
                Color.Transparent), line.x - half, line.x + half), line - Offset(half, 0f), line + Offset(half, 0f), u)
        }
        caption.color = 0xffa5abb2.toInt()
        caption.alpha = (255 * smooth(p, 0.50f, 0.72f) * opacity).toInt()
        caption.textSize = 10.5f * u
        canvas.drawText("D C - G H 7   ·   C I N E M A   T E T H E R", center.x, center.y + 36 * u, caption)
    }
}

@Composable
internal fun ConnectionPanel(hosts: List<DiscoveredHost>, usb: List<UsbCamera>, error: String?, connecting: Boolean,
                             modifier: Modifier, close: () -> Unit, anchors: CinemaAnchors,
                             connectUsb: (UsbCamera) -> Unit, connect: (List<Route>) -> Unit) {
    var address by remember { mutableStateOf("") }
    val manual = Route.parse(address)
    Surface(modifier.widthIn(max = 540.dp).fillMaxWidth(.83f).anchor(anchors, CinemaAnchor.STAGE_CARD),
        shape = RoundedCornerShape(14.dp), color = NavRailBlack,
        border = androidx.compose.foundation.BorderStroke(.7.dp, StrokeColor)) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Canvas(Modifier.size(21.dp).anchor(anchors, CinemaAnchor.STAGE_CAMERA)) {
                    gh7Body(width = 21.dp.toPx())
                }
                Text("连接 DC-GH7", Modifier.weight(1f), color = Ink, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                ConsoleButton("关闭", action = close)
            }
            if (error != null) Text(error, color = Ruby, fontSize = 12.sp)
            if (connecting) Mono("正在建立连接…", 11, Mist)
            LazyColumn(Modifier.heightIn(max = 126.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                if (usb.isEmpty()) item { Mono("USB-C · 等待相机", 10, Muted, Modifier.padding(4.dp)) }
                items(usb, key = { "usb:${it.id}" }) { camera ->
                    ConnectionRow("USB-C", camera.name, "PTP", !connecting) { connectUsb(camera) }
                }
                if (hosts.isEmpty()) item { Mono("Wi-Fi · 搜索发射端", 10, Muted, Modifier.padding(4.dp)) }
                items(hosts, key = { "wifi:${it.key}" }) { host ->
                    ConnectionRow("Wi-Fi", host.key.name, host.format ?: host.kind,
                        host.routes.isNotEmpty() && !connecting) { connect(host.routes) }
                }
            }
            HorizontalDivider(color = StrokeColor)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(address, { address = it.take(100) }, Modifier.weight(1f), singleLine = true,
                    label = { Text("手动输入 IP:端口") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { if (!connecting) manual?.let { connect(listOf(it)) } }))
                ConsoleButton("连接", enabled = manual != null && !connecting, accent = CinemaBlue) {
                    manual?.let { connect(listOf(it)) }
                }
            }
        }
    }
}

@Composable
private fun ConnectionRow(bus: String, name: String, details: String, enabled: Boolean, open: () -> Unit) {
    Row(Modifier.fillMaxWidth().background(ToolRailBlack, RoundedCornerShape(6.dp))
        .cinemaPress(enabled = enabled, onClick = open).padding(horizontal = 8.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Mono(bus, 10, Mist, Modifier.width(41.dp), true)
        Column(Modifier.weight(1f)) {
            Mono(name, 13, Ink, bold = true)
            Mono(details, 10, Muted)
        }
        Mono(if (enabled) "连接" else "等待", 10, if (enabled) Mist else Muted)
    }
}
