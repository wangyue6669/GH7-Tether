package com.seven.gh7tether.android

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.animation.core.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.horizontalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.*

@Composable
fun ExposurePanel(parameter: Parameter, snapshot: Snapshot?, writable: Boolean, dismiss: () -> Unit,
                  send: (Command) -> Boolean, modifier: Modifier = Modifier) {
    var key by remember(parameter) { mutableStateOf(parameter) }
    val current = snapshot?.value(key)
    val offered = snapshot?.capabilities?.get(key.id)?.choices.orEmpty()
    val choices = remember(key, offered, current) { (offered + listOfNotNull(current)).distinct() }
    Surface(modifier.fillMaxWidth(.96f), shape = RoundedCornerShape(12.dp), color = Color(0xf20d1119),
        border = androidx.compose.foundation.BorderStroke(.7.dp, Color.White.copy(alpha = .16f))) {
        Column(Modifier.padding(horizontal = 11.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(parameter.title, Modifier.weight(1f), color = Ink, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                if (!writable) Mono("仅监看", 10, Gold)
                if (parameter == Parameter.WB && snapshot?.capabilities?.containsKey(Parameter.KELVIN.id) == true) {
                    ConsoleButton("模式", selected = key == Parameter.WB, accent = Mist) { key = Parameter.WB }
                    ConsoleButton("色温", selected = key == Parameter.KELVIN, accent = Mist) { key = Parameter.KELVIN }
                }
                Box(Modifier.size(26.dp).cinemaPress(onClick = dismiss)
                    .semantics { contentDescription = "关闭曝光拨盘" }, contentAlignment = Alignment.Center) {
                    Mono("×", 16, Muted)
                }
            }
            if (choices.isEmpty()) Mono("相机未提供可选值", 11, Muted, Modifier.padding(6.dp))
            else key(key) { BarrelDial(key, choices, current, writable, send) }
        }
    }
}

@Composable
private fun BarrelDial(parameter: Parameter, choices: List<Long>, selected: Long?, writable: Boolean,
                       send: (Command) -> Boolean) {
    val index = choices.indexOf(selected).coerceAtLeast(0)
    var position by remember(choices) { mutableFloatStateOf(index.toFloat()) }
    var proposed by remember(choices) { mutableFloatStateOf(position) }
    var editing by remember { mutableStateOf(false) }
    var glide by remember { mutableStateOf<Job?>(null) }
    val scope = rememberCoroutineScope()
    val haptic = LocalHapticFeedback.current
    val density = LocalDensity.current
    val stepPx = with(density) { 72.dp.toPx() }
    val maximum = (choices.size - 1).toFloat()
    val latestSelected by rememberUpdatedState(selected)
    val latestSend by rememberUpdatedState(send)
    val current = position.roundToInt().coerceIn(0, choices.lastIndex)
    LaunchedEffect(index) { if (!editing) position = index.toFloat() }

    fun move(value: Float) {
        val before = position.roundToInt().coerceIn(0, choices.lastIndex)
        val after = value.roundToInt().coerceIn(0, choices.lastIndex)
        position = elasticDial(value, maximum)
        if (writable && before != after) haptic.performHapticFeedback(HapticFeedbackType.SegmentFrequentTick)
    }

    fun settle(velocity: Float) {
        glide?.cancel()
        glide = scope.launch {
            val start = proposed
            val travel = (-velocity / stepPx * .18f).coerceIn(-8f, 8f)
            if (abs(travel) >= .1f) {
                val began = withFrameNanos { it }
                var running = true
                while (running) withFrameNanos {
                    val elapsed = (it - began) / 1e9f
                    val value = dialGlide(start, travel, elapsed)
                    move(value)
                    running = elapsed < .78f && value in -.62f..maximum + .62f
                }
            }
            val nearest = position.roundToInt().coerceIn(0, choices.lastIndex)
            Animatable(position).animateTo(nearest.toFloat(), spring(.79f, 250f)) { position = value }
            proposed = position
            editing = false
            val raw = choices[nearest]
            if (writable && raw != latestSelected) latestSend(Command.Write(parameter, raw))
        }
    }

    Row(Modifier.fillMaxWidth().height(66.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        if (parameter in listOf(Parameter.ANGLE, Parameter.APERTURE, Parameter.SPEED)) {
            OpticsGauge(parameter, choices[current], current, choices.lastIndex)
        }
        ConsoleButton("‹", enabled = writable) {
            editing = true
            proposed = (current - 1).coerceAtLeast(0).toFloat()
            move(proposed)
            settle(0f)
        }
        BoxWithConstraints(Modifier.weight(1f).fillMaxHeight().clip(RoundedCornerShape(8.dp))
            .background(Brush.verticalGradient(listOf(Color(0xff090c12), Color(0xff19212d), Color(0xff090b11))))
            .draggable(rememberDraggableState { delta -> proposed -= delta / stepPx; move(proposed) },
                Orientation.Horizontal, enabled = writable,
                onDragStarted = {
                    glide?.cancel()
                    proposed = position
                    editing = true
                }, onDragStopped = { velocity -> settle(velocity) }),
            contentAlignment = Alignment.Center) {
            val compression = ((maxWidth.value - 44f) / 289f).coerceIn(.60f, 1f)
            Canvas(Modifier.fillMaxSize()) {
                repeat(23) { i ->
                    val x = size.width * i / 22f
                    val height = if (i % 2 == 0) 5.dp.toPx() else 3.dp.toPx()
                    drawLine(Muted.copy(alpha = .27f), Offset(x, 0f), Offset(x, height), .6.dp.toPx())
                    drawLine(Muted.copy(alpha = .23f), Offset(x, size.height), Offset(x, size.height - height), .6.dp.toPx())
                }
                drawLine(CinemaBlue, center.copy(y = 0f), center.copy(y = 7.dp.toPx()), 1.6.dp.toPx())
                drawLine(CinemaBlue, center.copy(y = size.height - 7.dp.toPx()), center.copy(y = size.height), 1.6.dp.toPx())
            }
            for (row in maxOf(0, current - 2)..minOf(choices.lastIndex, current + 2)) {
                val delta = row - position
                val angle = (delta * 24).coerceIn(-68f, 68f)
                val x = sin(angle * PI.toFloat() / 180) * 168 * compression
                val opacity = (1f - abs(delta) * .34f).coerceIn(.10f, 1f)
                val primary = row == current
                Box(Modifier.offset(x = x.dp).width(68.dp).height(47.dp)
                    .graphicsLayer {
                        rotationY = -angle
                        cameraDistance = 14 * this.density
                        alpha = opacity
                        scaleX = (1.06f - abs(delta) * .14f).coerceAtLeast(.72f)
                        scaleY = scaleX
                    }
                    .cinemaPress(enabled = writable) {
                        proposed = row.toFloat()
                        editing = true
                        move(proposed)
                        settle(0f)
                    }, contentAlignment = Alignment.Center) {
                    Mono(parameter.label(choices[row]), if (primary) 19 else 13,
                        if (primary) Ink else Muted, bold = primary)
                }
            }
        }
        ConsoleButton("›", enabled = writable) {
            editing = true
            proposed = (current + 1).coerceAtMost(choices.lastIndex).toFloat()
            move(proposed)
            settle(0f)
        }
    }
}

@Composable
private fun OpticsGauge(parameter: Parameter, selected: Long, rank: Int, maximum: Int) {
    val ratio by animateFloatAsState(when (parameter) {
        Parameter.ANGLE -> (selected / 36000f).coerceIn(.03f, .99f)
        else -> 1f - rank.toFloat() / maximum.coerceAtLeast(1)
    }, spring(.80f, 220f), label = "光学刻度")
    Canvas(Modifier.size(43.dp)) {
        val radius = size.minDimension * .415f
        drawCircle(ToolRailBlack, radius)
        drawCircle(Muted.copy(alpha = .31f), radius, style = Stroke(.8.dp.toPx()))
        if (parameter == Parameter.ANGLE || parameter == Parameter.SPEED) {
            val start = center - Offset(radius, radius)
            val bounds = Size(radius * 2, radius * 2)
            drawArc(CinemaBlue.copy(alpha = .42f), -90f, 360f * ratio, true, start, bounds)
            drawArc(Mist, -90f, 360f * ratio, false, start, bounds, style = Stroke(1.dp.toPx()))
            drawCircle(NavRailBlack, 2.dp.toPx())
        } else {
            val inner = radius * (.15f + .61f * ratio)
            for (i in 0..8) {
                fun point(degrees: Float, r: Float) = center + Offset(cos(degrees) * r, sin(degrees) * r)
                val angle = i * PI.toFloat() / 4.5f
                val next = angle + PI.toFloat() / 4.5f
                val path = Path().apply {
                    val a = point(angle, radius)
                    val b = point(next, radius)
                    val c = point(next + .49f, inner)
                    val d = point(angle + .49f, inner)
                    moveTo(a.x, a.y); lineTo(b.x, b.y); lineTo(c.x, c.y); lineTo(d.x, d.y); close()
                }
                drawPath(path, Ink.copy(alpha = .08f + (i % 3) * .03f))
                drawPath(path, Ink.copy(alpha = .25f), style = Stroke(.65.dp.toPx()))
            }
            drawCircle(Mist, inner, style = Stroke(.65.dp.toPx()))
        }
    }
}

@Composable
fun FormatDialog(snapshot: Snapshot?, writable: Boolean, dismiss: () -> Unit, send: (Command) -> Boolean) {
    val catalog = snapshot?.recordingCatalog
    val filter = snapshot?.recordingFilter
    val editable = writable && snapshot?.canChangeRecordingFormat == true &&
        !snapshot.switchingRecordingFormat && snapshot.recordingStartMillis == null
    var resolution by remember(catalog?.currentFormatCode) { mutableStateOf<Resolution?>(null) }
    var codec by remember(catalog?.currentFormatCode) { mutableStateOf<String?>(null) }
    ConsoleDialog("录像规格", dismiss) {
        snapshot?.recordingFormat?.let { Mono(it.summary, 12, Ink) }
        if (!editable) Mono(when {
            !writable -> "仅监看 · 请在发射端授予主控"
            snapshot?.switchingRecordingFormat == true -> "相机正在切换录像规格…"
            snapshot?.recordingStartMillis != null -> "录像中 · 规格只读"
            else -> "相机当前未开放格式切换"
        }, 11, Gold)
        snapshot?.recordingFormatNotice?.let { Mono(it, 11, Mist) }
        if (catalog != null) {
            ChoiceRow("封装", catalog.availableFormatCodes, catalog.currentFormatCode, editable, ::formatLabel) {
                if (it != catalog.currentFormatCode) send(Command.SetRecordingFormat(it))
            }
            if (filter != null && filter.allowedFrameRateRaws.isNotEmpty()) {
                ChoiceRow("帧率", filter.allowedFrameRateRaws, filter.currentFrameRateRaw,
                    editable, ::rateLabel) {
                    if (it != filter.currentFrameRateRaw) send(Command.SetRecordingFrameRateFilter(it))
                }
            }
            val allowed = remember(catalog.allowedQualityIDs) { catalog.allowedQualityIDs.toSet() }
            val entries = catalog.entries.filter { it.id in allowed || it.id == catalog.currentQualityID }
            val resolutions = entries.map { it.resolution }.distinct()
            ChoiceRow("分辨率", listOf<Resolution?>(null) + resolutions, resolution, true, { it?.label ?: "全部" }) {
                resolution = it
                codec = null
            }
            val sized = entries.filter { resolution == null || it.resolution == resolution }
            ChoiceRow("编码", listOf<String?>(null) + sized.map { it.codec }.distinct(), codec, true, { it ?: "全部" }) {
                codec = it
            }
            val filtered = sized.filter { codec == null || it.codec == codec }
            LazyColumn(Modifier.heightIn(max = 120.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                items(filtered, key = { it.id }) { entry ->
                    val selected = entry.id == catalog.currentQualityID
                    Row(Modifier.fillMaxWidth().background(if (selected) Mist.copy(alpha = 0.14f) else Night,
                        RoundedCornerShape(6.dp)).cinemaPress(enabled = editable && entry.id in allowed && !selected) {
                        send(Command.SetRecordingQuality(entry.id))
                    }.padding(horizontal = 8.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Mono(entry.resolution.label, 11, if (selected) Mist else Ink)
                        Mono(entry.rate, 11, Ink)
                        Mono(entry.codec, 11, Ink, Modifier.weight(1f))
                        if (entry.hlg) Mono("HLG", 10, Gold)
                        if (entry.vfr) Mono("VFR", 10, Gold)
                        if (entry.slowAndQuick) Mono("S&Q", 10, Gold)
                        Mono(if (entry.bitrateMbps in 1..65534) "${entry.bitrateMbps} Mb/s" else "—", 10, Muted)
                        if (selected) Mono("当前", 10, Mist)
                    }
                }
            }
            if (filtered.isEmpty()) Mono("此筛选下没有可用规格", 11, Muted)
        } else if (snapshot?.recordingFormat == null) {
            Mono("等待相机规格", 11, Muted)
        }
    }
}

@Composable
private fun <T> ChoiceRow(title: String, options: List<T>, selected: T?, enabled: Boolean,
                          label: (T) -> String, select: (T) -> Unit) {
    if (options.isEmpty()) return
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        Mono(title, 11, Muted, Modifier.width(44.dp))
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            options.forEach {
                ConsoleButton(label(it), accent = if (it == selected) Mist else Ink,
                    enabled = enabled, selected = it == selected) { select(it) }
            }
        }
    }
}
