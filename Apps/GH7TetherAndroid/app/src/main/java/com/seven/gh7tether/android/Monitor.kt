package com.seven.gh7tether.android

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.*
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import kotlinx.coroutines.delay
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import java.util.Locale
import kotlin.math.roundToInt

@Composable
internal fun MonitorScreen(snapshot: Snapshot?, frame: @Composable () -> VideoFrame?, peer: Hello?,
                           permission: Permission, rtt: Double?, demo: Boolean, keepOn: Boolean, peakColor: PeakColor,
                           probe: AwareProbe, runProbe: () -> Unit, setKeepOn: (Boolean) -> Unit,
                           setPeakColor: (PeakColor) -> Unit, disconnect: () -> Unit, anchors: CinemaAnchors,
                           showcase: CinemaShowcase, menuPhoto: VideoFrame?, usb: Boolean,
                           transmitter: TransmitterState?, toggleTransmitter: () -> Unit,
                           togglePeer: (String) -> Unit, send: (Command) -> Boolean) {
    var clean by rememberSaveable { mutableStateOf(false) }
    var settings by rememberSaveable { mutableStateOf(false) }
    var guide by rememberSaveable { mutableStateOf(if (showcase == CinemaShowcase.DIAL) Guide.SCOPE else Guide.OFF) }
    var peaking by rememberSaveable { mutableStateOf(false) }
    var waveformOpen by rememberSaveable { mutableStateOf(showcase in listOf(CinemaShowcase.TALLY, CinemaShowcase.WAVEFORM)) }
    var audio by rememberSaveable { mutableStateOf(false) }
    var focusPanel by rememberSaveable { mutableStateOf(false) }
    var formatPanel by remember { mutableStateOf(false) }
    var dial by remember { mutableStateOf<Parameter?>(Parameter.ANGLE.takeIf { showcase == CinemaShowcase.DIAL }) }
    var hostMenu by remember { mutableStateOf(false) }
    val writable = permission == Permission.MASTER
    val recording = snapshot?.recordingStartMillis != null
    val menu = snapshot?.menu == true
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val shutter = remember { Animatable(0f) }
    val snackbars = remember { SnackbarHostState() }
    var gateIntent by remember { mutableStateOf(false) }
    var gateIssuedAt by remember { mutableLongStateOf(0L) }
    val cameraFormat = snapshot?.recordingFormat
    val gate = cameraFormat?.takeIf { it.width > 0 && it.height > 0 }?.let { it.width.toFloat() / it.height }
    LaunchedEffect(gateIssuedAt) {
        if (gateIssuedAt != 0L) { delay(540); gateIntent = false }
    }
    LaunchedEffect(cameraFormat?.width, cameraFormat?.height) { gateIntent = false }
    val guarded: (Command) -> Boolean = { command ->
        if (writable) {
            val sent = send(command)
            if (sent && (command is Command.SetRecordingFormat || command is Command.SetRecordingQuality ||
                    command is Command.SetRecordingFrameRateFilter)) {
                gateIntent = true
                gateIssuedAt = android.os.SystemClock.elapsedRealtime()
            }
            sent
        } else {
            scope.launch {
                snackbars.currentSnackbarData?.dismiss()
                snackbars.showSnackbar("监看权限 · 请在发射端授予主控")
            }
            false
        }
    }
    val onTap: (Int, Int) -> Boolean = { x, y ->
        if (menu) guarded(Command.Touch(x, y)) else guarded(Command.TouchAF(x, y))
    }
    val onBack = {
        when {
            dial != null -> dial = null
            clean -> clean = false
            focusPanel -> focusPanel = false
            settings -> settings = false
            else -> disconnect()
        }
    }
    BackHandler(onBack = onBack)
    CompositionLocalProvider(LocalMinimumInteractiveComponentSize provides 0.dp) {
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            if (clean) {
                Viewfinder(frame, Modifier.fillMaxSize().anchor(anchors, CinemaAnchor.VIEWPORT), guide,
                    peakColor.takeIf { peaking }, recording, menu, shutter, onTap, { clean = false },
                    gate, gateIntent || snapshot?.switchingRecordingFormat == true, demo)
                Box(Modifier.align(Alignment.TopEnd).padding(15.dp).size(42.dp)
                    .background(ToolRailBlack.copy(alpha = .92f), RoundedCornerShape(8.dp))
                    .cinemaPress { clean = false }.semantics { contentDescription = "恢复监看界面" },
                    contentAlignment = Alignment.Center) {
                    Canvas(Modifier.size(23.dp)) {
                        val outline = androidx.compose.ui.graphics.Path().apply {
                            moveTo(1f, center.y)
                            quadraticTo(center.x, 0f, size.width - 1f, center.y)
                            quadraticTo(center.x, size.height, 1f, center.y)
                        }
                        drawPath(outline, Mist, style = Stroke(1.dp.toPx()))
                        drawCircle(Mist, size.width * .12f)
                    }
                }
            } else {
                Row(Modifier.fillMaxSize()) {
                    Column(Modifier.weight(1f).fillMaxHeight()) {
                        MonitorHud(snapshot, peer, writable, peaking, demo, dial, { dial = it }, { formatPanel = true },
                            { guarded(Command.Refresh) }, { clean = true }, disconnect, anchors)
                        if (settings) {
                            SettingsWorkspace(Modifier.fillMaxWidth().weight(1f), keepOn, peakColor, setKeepOn, setPeakColor,
                                { clean = true }, probe, runProbe)
                        } else {
                            BoxWithConstraints(Modifier.fillMaxWidth().weight(1f)) {
                                val inset = if (maxWidth >= 440.dp) 9.dp else 5.dp
                                val budget = (maxWidth - inset * 2 - 16.dp).coerceAtLeast(0.dp)
                                val wide = maxWidth >= 820.dp
                                val scopeWidth = minOf(if (wide) 178.dp else 132.dp, budget * .34f)
                                val storageWidth = minOf(if (wide) 174.dp else 132.dp, budget * .29f)
                                val linkWidth = minOf(if (wide) 178.dp else 132.dp, budget * .34f)
                                val scopeExpandedWidth = minOf(233.dp, (budget - storageWidth - linkWidth).coerceAtLeast(scopeWidth))
                                Column(Modifier.fillMaxSize()) {
                                    Viewfinder(frame, Modifier.weight(1f).fillMaxWidth().anchor(anchors, CinemaAnchor.VIEWPORT),
                                        guide, peakColor.takeIf { peaking }, recording, menu, shutter, onTap, { clean = true },
                                        gate, gateIntent || snapshot?.switchingRecordingFormat == true, demo)
                                    Row(Modifier.fillMaxWidth().height(56.dp).drawBehind {
                                        drawLine(Color.White.copy(alpha = .11f), Offset.Zero, Offset(size.width, 0f), .5.dp.toPx())
                                    }.padding(horizontal = inset, vertical = 4.dp),
                                        horizontalArrangement = Arrangement.SpaceBetween) {
                                        Box(Modifier.width(scopeWidth).fillMaxHeight()) {
                                            if (!waveformOpen) WaveformCard(frame, false) { waveformOpen = true }
                                        }
                                        StorageCard(Modifier.width(storageWidth), snapshot)
                                        LinkCard(Modifier.width(linkWidth), audio, snapshot, rtt, usb,
                                            transmitter?.running == true, anchors, { audio = !audio }, { hostMenu = true }) {
                                            HostConnectionMenu(hostMenu, { hostMenu = false }, usb, transmitter,
                                                peer, permission, toggleTransmitter, togglePeer)
                                        }
                                    }
                                }
                                androidx.compose.animation.AnimatedVisibility(waveformOpen,
                                    Modifier.align(Alignment.BottomStart).padding(start = inset, bottom = 4.dp)
                                        .width(scopeExpandedWidth).height(96.dp),
                                    enter = fadeIn(tween(160)) + androidx.compose.animation.expandVertically(expandFrom = Alignment.Bottom),
                                    exit = fadeOut(tween(130)) + androidx.compose.animation.shrinkVertically(shrinkTowards = Alignment.Bottom)) {
                                    WaveformCard(frame, true) { waveformOpen = false }
                                }
                                androidx.compose.animation.AnimatedVisibility(focusPanel,
                                    Modifier.align(Alignment.BottomCenter).padding(bottom = 62.dp), enter = fadeIn(), exit = fadeOut()) {
                                    Row(Modifier.background(Panel, RoundedCornerShape(10.dp)).padding(6.dp),
                                        horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                        listOf("≪ 远" to 1, "‹" to 2, "AF-ON" to -1, "›" to 3, "近 ≫" to 4, "完成" to 0)
                                            .forEach { (label, drive) ->
                                                ConsoleButton(label, accent = if (drive == -1) Mist else Ink) {
                                                    if (drive == -1) guarded(Command.AFOneshot)
                                                    else guarded(Command.Focus(drive))
                                                    if (drive == 0) focusPanel = false
                                                }
                                            }
                                    }
                                }
                                dial?.let { parameter ->
                                    ExposurePanel(parameter, snapshot, writable, { dial = null }, guarded,
                                        Modifier.align(Alignment.BottomCenter).padding(bottom = 61.dp).widthIn(max = 475.dp))
                                }
                            }
                        }
                    }
                    if (!settings) {
                        ToolRail(guide, peaking, peakColor, menu, recording, focusPanel,
                            { guide = Guide.entries[(guide.ordinal + 1) % Guide.entries.size] },
                            { guarded(Command.AFOneshot) },
                            { if (writable) focusPanel = !focusPanel else guarded(Command.Focus(0)) },
                            { guarded(Command.Record(!recording)) }, {
                                if (guarded(Command.CapturePhoto)) {
                                    haptic.performHapticFeedback(HapticFeedbackType.Confirm)
                                    scope.launch { shutter.snapTo(1f); shutter.animateTo(0f, tween(180)) }
                                }
                            }, { peaking = !peaking }, { setPeakColor(it); peaking = true },
                            { guarded(Command.Menu(!menu)) }, anchors)
                    }
                    Column(Modifier.width(44.dp).fillMaxHeight().background(NavRailBlack).railDivider(.09f),
                        verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
                        horizontalAlignment = Alignment.CenterHorizontally) {
                        WorkspaceKey("摄影机", !settings, MonitorGlyph.VIDEO) { settings = false }
                        WorkspaceKey("设置", settings, MonitorGlyph.GEAR) { settings = true; dial = null }
                    }
                }
            }
            if (!settings) GenieLayer(anchors, menu, showcase == CinemaShowcase.MENU, menuPhoto.takeIf { demo }, frame)
            SnackbarHost(snackbars, Modifier.align(Alignment.BottomCenter).padding(6.dp))
        }
    }
    if (formatPanel) FormatDialog(snapshot, writable, { formatPanel = false }, guarded)
}

private fun peerKind(kind: String?) = when (kind) { "ipad" -> "iPad"; "iphone" -> "iPhone"; else -> "Mac" }

@Composable
private fun HostConnectionMenu(open: Boolean, close: () -> Unit, usb: Boolean, transmitter: TransmitterState?,
                               peer: Hello?, permission: Permission, toggle: () -> Unit, grant: (String) -> Unit) {
    DropdownMenu(open, close, containerColor = Panel) {
        if (usb) {
            DropdownMenuItem(text = { Text(when {
                transmitter?.running == true -> "关闭无线发射"
                transmitter != null && transmitter.error == null -> "取消启动无线发射"
                else -> "开启无线发射"
            }) }, onClick = toggle)
            transmitter?.error?.let { Text(it, Modifier.padding(10.dp), color = Ruby, fontSize = 12.sp) }
            transmitter?.peers?.forEach { current ->
                DropdownMenuItem(text = {
                    Row(horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.CenterVertically) {
                        Badge(peerKind(current.hello.kind), Mist)
                        Text(current.hello.name, fontSize = 13.sp)
                        PermissionPill(current.permission)
                    }
                }, onClick = { grant(current.id) })
            }
        } else {
            Row(Modifier.padding(horizontal = 13.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                Badge(peerKind(peer?.kind), Mist)
                Column {
                    Text(peer?.name ?: "无线主机", fontSize = 14.sp)
                    Mono(peer?.cameraModel ?: "DC-GH7", 10, Muted)
                }
                PermissionPill(permission)
            }
        }
    }
}

@Composable
private fun PermissionPill(permission: Permission) {
    val pulse = remember { Animatable(0f) }
    LaunchedEffect(permission) {
        pulse.snapTo(1f)
        pulse.animateTo(0f, tween(630))
    }
    val tint = if (permission == Permission.MASTER) Lime else Gold
    Box(Modifier.background(tint.copy(alpha = .12f + .22f * pulse.value), RoundedCornerShape(5.dp))
        .padding(horizontal = 5.dp, vertical = 3.dp)) { Mono(permission.label, 9, tint, bold = true) }
}

@Composable
private fun MonitorHud(snapshot: Snapshot?, peer: Hello?, writable: Boolean, peaking: Boolean, demo: Boolean,
                       selected: Parameter?, dial: (Parameter) -> Unit, format: () -> Unit, refresh: () -> Unit,
                       clean: () -> Unit, disconnect: () -> Unit, anchors: CinemaAnchors) {
    var cameraMenu by remember { mutableStateOf(false) }
    var origin by remember { mutableStateOf(Offset.Zero) }
    val readoutPositions = remember { mutableStateMapOf<Parameter, Rect>() }
    val shutter = snapshot?.shutter ?: Parameter.SPEED
    val recording = snapshot?.recordingStartMillis
    val formatState = snapshot?.recordingFormat
    val wb = snapshot?.value(Parameter.WB)
    val kelvin = snapshot?.value(Parameter.KELVIN)?.takeIf { it in 1..65533 }
    val wbText = if (wb != null && wb in 0x8010..0x8013 && kelvin != null) Parameter.KELVIN.label(kelvin)
        else wb?.let(Parameter.WB::label)
    fun watch(parameter: Parameter) = Modifier.onGloballyPositioned { readoutPositions[parameter] = it.boundsInRoot() }
    Box(Modifier.fillMaxWidth().height(46.dp)
        .background(Brush.verticalGradient(listOf(Color.Black, Color(0xff080a0e))))
        .onGloballyPositioned { origin = it.boundsInRoot().topLeft }) {
        Row(Modifier.fillMaxSize().padding(start = 3.dp, end = 5.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Box {
                    Box(Modifier.size(40.dp).anchor(anchors, CinemaAnchor.HUD_CAMERA).cinemaPress { cameraMenu = true }
                        .semantics { contentDescription = "相机菜单" }, contentAlignment = Alignment.Center) {
                        Canvas(Modifier.size(26.dp, 22.dp)) {
                            gh7Body()
                            drawCircle(Lime, 1.45.dp.toPx(), Offset(size.width - 1.dp.toPx(), 3.dp.toPx()))
                        }
                    }
                    DropdownMenu(cameraMenu, { cameraMenu = false }, containerColor = Panel) {
                        DropdownMenuItem(text = { Text("刷新状态") }, onClick = { cameraMenu = false; refresh() })
                        DropdownMenuItem(text = { Text("纯净全屏") }, onClick = { cameraMenu = false; clean() })
                        DropdownMenuItem(text = { Text(if (demo) "退出离线演示" else "断开连接") },
                            onClick = { cameraMenu = false; disconnect() })
                    }
                }
                HudValue("帧率", formatState?.fpsLabel ?: snapshot?.fps?.takeIf { it > 0 }?.let {
                    String.format(Locale.US, "%.1f", it)
                })
                HudValue("快门", snapshot?.value(shutter)?.let(shutter::label), watch(shutter),
                    angle = shutter == Parameter.ANGLE) { dial(shutter) }
                HudValue("光圈", snapshot?.value(Parameter.APERTURE)?.let(Parameter.APERTURE::label),
                    watch(Parameter.APERTURE)) { dial(Parameter.APERTURE) }
            }
            Timecode(recording, formatState?.fpsLabel?.toDoubleOrNull(), writable)
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.End)) {
                HudValue("感光度", snapshot?.value(Parameter.ISO)?.let(Parameter.ISO::label), watch(Parameter.ISO)) { dial(Parameter.ISO) }
                HudValue("白平衡", wbText, watch(Parameter.WB)) { dial(Parameter.WB) }
                if (formatState?.isRaw == true) Badge("RAW", Gold)
                if (formatState?.isHLG == true) Badge("HLG", Ruby)
                if (peaking) Badge("PK", CinemaBlue)
                FormatBadge(formatState, peer?.format, format)
                Row(Modifier.anchor(anchors, CinemaAnchor.HUD_BATTERY)
                    .background(Lime.copy(alpha = .11f), RoundedCornerShape(7.dp)).padding(horizontal = 5.dp, vertical = 3.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Canvas(Modifier.size(11.dp, 8.dp)) {
                        drawRoundRect(Lime, size = Size(size.width * .82f, size.height), cornerRadius = CornerRadius(1.3.dp.toPx()),
                            style = Stroke(.7.dp.toPx()))
                        drawRect(Lime, Offset(size.width * .85f, size.height * .31f), Size(size.width * .12f, size.height * .38f))
                    }
                    RollingValue(snapshot?.body?.batteryPercent?.let { "$it%" } ?: "—%", 10, Lime)
                }
            }
        }
        var priorRole by remember { mutableStateOf(writable) }
        val roleOpacity = remember { Animatable(0f) }
        LaunchedEffect(writable) {
            if (priorRole != writable) {
                priorRole = writable
                roleOpacity.snapTo(1f)
                delay(420)
                roleOpacity.animateTo(0f, tween(530))
            }
        }
        if (roleOpacity.value > .02f) Box(Modifier.align(Alignment.BottomCenter).graphicsLayer {
            alpha = roleOpacity.value
            translationY = 15.dp.toPx() * (1 - roleOpacity.value)
        }) { PermissionPill(if (writable) Permission.MASTER else Permission.MONITOR) }
        val target = readoutPositions[selected]
        val density = LocalDensity.current
        val x by animateDpAsState(with(density) { ((target?.center?.x ?: origin.x) - origin.x).toDp() }, spring(.81f, 170f), label = "曝光指示条")
        val track by animateFloatAsState(if (selected != null && target != null) 1f else 0f, tween(150), label = "曝光提示")
        if (track > 0f) Box(Modifier.align(Alignment.BottomStart).offset(x = x - 11.dp).size(22.dp, 2.dp)
            .background(CinemaBlue.copy(alpha = track), RoundedCornerShape(2.dp)))
        Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(.5.dp).background(Color.White.copy(alpha = .10f)))
    }
}

@Composable
private fun HudValue(label: String, value: String?, modifier: Modifier = Modifier, angle: Boolean = false,
                     action: (() -> Unit)? = null) {
    val hit = if (action != null) Modifier.cinemaPress(onClick = action) else Modifier
    Column(modifier.then(hit).padding(horizontal = 1.dp, vertical = 3.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
            Mono(label, 9, Muted)
            if (angle) Mono("角", 8, Color.White, Modifier.background(CinemaBlue, RoundedCornerShape(2.dp))
                .padding(horizontal = 3.dp, vertical = 1.dp), true)
        }
        RollingValue(value ?: "—", 14, Ink)
    }
}

@Composable
private fun FormatBadge(format: RecordingFormat?, fallback: String?, onClick: () -> Unit) {
    val pulse = remember { Animatable(0f) }
    var previous by remember { mutableStateOf<Pair<Int, Int>?>(null) }
    val gate = format?.let { it.width to it.height }
    LaunchedEffect(gate) {
        if (previous != null && gate != null && previous != gate) {
            pulse.snapTo(1f)
            pulse.animateTo(0f, tween(720))
        }
        previous = gate
    }
    val edge = Color.White.copy(alpha = .17f + .48f * pulse.value)
    Row(Modifier.cinemaPress(onClick = onClick).semantics { contentDescription = "录像格式" }
        .background(CinemaBlue.copy(alpha = pulse.value * .31f), RoundedCornerShape(4.dp))
        .border(.7.dp, if (pulse.value > .01f) CinemaBlue else edge, RoundedCornerShape(4.dp))
        .clip(RoundedCornerShape(4.dp)), horizontalArrangement = Arrangement.spacedBy(0.dp)) {
        Mono(format?.resolutionBadge ?: fallback?.substringBefore(" · ") ?: "格式", 10, Color(0xff131618),
            Modifier.background(Color(0xffeef0f1)).padding(horizontal = 5.dp, vertical = 4.dp), true)
        Mono(format?.aspectBadge ?: "—", 10, Color.White,
            Modifier.background(Color(0xff080a0e)).padding(horizontal = 5.dp, vertical = 4.dp), true)
    }
}

@Composable
private fun Timecode(start: Long?, fps: Double?, writable: Boolean) {
    var time by remember(start) { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(start) {
        if (start == null) return@LaunchedEffect
        val interval = 1_000_000_000L / 60
        var next = withFrameNanos { it }
        while (true) withFrameNanos { nanos ->
            if (nanos >= next) {
                time = System.currentTimeMillis()
                next += ((nanos - next) / interval + 1) * interval
            }
        }
    }
    val elapsed = start?.let { (time - it).coerceIn(0L, 359_999_000L) } ?: 0L
    val seconds = elapsed / 1000
    val rate = fps?.takeIf { it.isFinite() }?.roundToInt()?.coerceIn(1, 120) ?: 30
    Row(Modifier.widthIn(min = 118.dp).padding(horizontal = 5.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally)) {
        if (start != null) {
            val transition = rememberInfiniteTransition(label = "录像红点")
            val pulse by transition.animateFloat(.55f, 1f,
                infiniteRepeatable(tween(680), RepeatMode.Reverse), label = "Tally")
            Canvas(Modifier.size(7.dp)) { drawCircle(Ruby.copy(alpha = pulse), size.minDimension * .41f) }
        }
        Mono(String.format(Locale.US, "%02d:%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60,
            elapsed % 1000 * rate / 1000), 15, if (start != null) Ruby else Ink, bold = true)
        if (!writable) Canvas(Modifier.size(11.dp).semantics { contentDescription = "仅监看" }) {
            drawRoundRect(Muted, Offset(size.width * 0.17f, size.height * 0.45f),
                Size(size.width * 0.66f, size.height * 0.49f), CornerRadius(1.dp.toPx()))
            drawArc(Muted, 180f, 180f, false, Offset(size.width * 0.28f, size.height * 0.12f),
                Size(size.width * 0.44f, size.height * 0.7f), style = Stroke(1.dp.toPx()))
        }
    }
}

@Composable
private fun Badge(label: String, color: Color) {
    Mono(label, 9, color, Modifier.background(color.copy(alpha = 0.10f), RoundedCornerShape(4.dp))
        .border(1.dp, color.copy(alpha = 0.25f), RoundedCornerShape(4.dp)).padding(horizontal = 5.dp, vertical = 3.dp),
        bold = true)
}

private fun Modifier.railDivider(alpha: Float = .11f) = drawBehind {
    drawLine(Color.White.copy(alpha = alpha), Offset(0f, 0f), Offset(0f, size.height), .5.dp.toPx())
}

@Composable
private fun WorkspaceKey(label: String, selected: Boolean, glyph: MonitorGlyph, action: () -> Unit) {
    val tone = if (selected) Color(0xff73adff) else Color.White.copy(alpha = .54f)
    Box(Modifier.fillMaxWidth().height(44.dp).cinemaPress(onClick = action), contentAlignment = Alignment.Center) {
        Column(Modifier.size(37.dp, 40.dp)
            .background(if (selected) CinemaBlue.copy(alpha = .17f) else Color.Transparent, RoundedCornerShape(7.dp)),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically)) {
            Canvas(Modifier.size(15.dp)) { monitorGlyph(glyph, tone) }
            Text(label, color = tone, fontSize = 9.sp, lineHeight = 11.sp, maxLines = 1)
        }
    }
}

@Composable
private fun ToolRail(guide: Guide, peaking: Boolean, peakColor: PeakColor, menu: Boolean, recording: Boolean, focusPanel: Boolean,
                     cycleGuide: () -> Unit, af: () -> Unit, focus: () -> Unit, record: () -> Unit, photo: () -> Unit,
                     peak: () -> Unit, selectPeak: (PeakColor) -> Unit, toggleMenu: () -> Unit, anchors: CinemaAnchors) {
    Column(Modifier.width(48.dp).fillMaxHeight().background(ToolRailBlack).railDivider().padding(vertical = 6.dp)) {
        RailKey(Modifier.weight(1f), guide != Guide.OFF, guide.label, cycleGuide, glyph = MonitorGlyph.GRID)
        RailKey(Modifier.weight(1f), false, "自动对焦", af, glyph = MonitorGlyph.AUTOFOCUS)
        RailKey(Modifier.weight(1f), focusPanel, "手动对焦", focus, label = "MF")
        val radius by animateFloatAsState(if (recording) 4f else 12f, spring(.70f, 480f), label = "录像圆角")
        val width by animateDpAsState(if (recording) 15.dp else 22.dp, spring(.70f), label = "录像键")
        val absorbed = remember { Animatable(0f) }
        var wasRecording by remember { mutableStateOf(recording) }
        LaunchedEffect(recording) {
            val stopping = wasRecording && !recording
            wasRecording = recording
            if (stopping) {
                delay(390)
                absorbed.snapTo(1f)
                absorbed.animateTo(0f, tween(350))
            } else absorbed.snapTo(0f)
        }
        Box(Modifier.weight(1.25f).fillMaxWidth().cinemaPress(onClick = record)
            .semantics { contentDescription = if (recording) "停止录像" else "开始录像" }, contentAlignment = Alignment.Center) {
            Box(Modifier.size(32.dp).anchor(anchors, CinemaAnchor.MONITOR_REC), contentAlignment = Alignment.Center) {
                Canvas(Modifier.fillMaxSize()) {
                    if (absorbed.value > .01f) drawCircle(Brush.radialGradient(listOf(
                        Ruby.copy(alpha = .75f * absorbed.value), Color.Transparent), center, size.width * .63f),
                        size.width * .63f, center)
                    drawCircle(Color.White.copy(alpha = .78f + .22f * absorbed.value),
                        radius = size.width * .47f, style = Stroke((1.05f + absorbed.value * .8f).dp.toPx()))
                }
                Box(Modifier.size(width).background(if (recording) Color(0xffff313b) else Color(0xffa91d2a),
                    RoundedCornerShape(radius.coerceAtLeast(0f).dp)))
            }
        }
        RailKey(Modifier.weight(1f), false, "拍照", photo, glyph = MonitorGlyph.APERTURE)
        var colorMenu by remember { mutableStateOf(false) }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            Box(Modifier.fillMaxSize().cinemaPress(onClick = peak, onLongClick = { colorMenu = true })
                .semantics { contentDescription = "峰值对焦" }, contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Mono("PK", 11, if (peaking) peakColor.color else Ink, bold = true)
                    Canvas(Modifier.size(4.dp)) { if (peaking) drawCircle(peakColor.color) }
                }
            }
            DropdownMenu(colorMenu, { colorMenu = false }, containerColor = Panel) {
                PeakColor.entries.forEach {
                    DropdownMenuItem(text = { Mono(it.label, 12, it.color) }, onClick = { selectPeak(it); colorMenu = false })
                }
            }
        }
        RailKey(Modifier.weight(1f), menu, "机身菜单", toggleMenu,
            glyph = MonitorGlyph.MENU, glyphModifier = Modifier.anchor(anchors, CinemaAnchor.MENU))
    }
}

@Composable
private fun RailKey(modifier: Modifier, selected: Boolean, description: String, action: () -> Unit,
                    glyph: MonitorGlyph? = null, label: String = "", glyphModifier: Modifier = Modifier) {
    val tone = if (selected) Color(0xff73adff) else Color.White.copy(alpha = .85f)
    Box(modifier.fillMaxWidth().cinemaPress(onClick = action).semantics { contentDescription = description },
        contentAlignment = Alignment.Center) {
        if (glyph == null) Mono(label, 11, tone, bold = true)
        else Canvas(Modifier.size(18.dp).then(glyphModifier)) { monitorGlyph(glyph, tone) }
    }
}
@Composable
private fun SettingsWorkspace(modifier: Modifier, keepOn: Boolean, peakColor: PeakColor,
                              setKeepOn: (Boolean) -> Unit, setPeak: (PeakColor) -> Unit, clean: () -> Unit,
                              probe: AwareProbe, runProbe: () -> Unit) {
    Column(modifier.fillMaxHeight().verticalScroll(rememberScrollState()).padding(horizontal = 7.dp, vertical = 3.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth().background(Panel, RoundedCornerShape(9.dp)).padding(10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("峰值颜色", Modifier.weight(1f), fontSize = 14.sp)
            PeakColor.entries.forEach { color ->
                ConsoleButton(color.label, accent = color.color, selected = peakColor == color) { setPeak(color) }
            }
        }
        Row(Modifier.fillMaxWidth().background(Panel, RoundedCornerShape(9.dp)).padding(horizontal = 10.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("防息屏常亮", Modifier.weight(1f), fontSize = 14.sp)
            Switch(keepOn, setKeepOn)
            ConsoleButton("纯净全屏", accent = Mist, action = clean)
        }
        ProbeCard(probe, runProbe)
    }
}

private val DockSurface = Color(0xff0e1117)

private fun Modifier.dockSurface(): Modifier {
    val shape = RoundedCornerShape(7.dp)
    return background(DockSurface, shape).border(.5.dp, Color.White.copy(alpha = .15f), shape)
}

@Composable
private fun WaveformCard(frame: @Composable () -> VideoFrame?, expanded: Boolean, toggle: () -> Unit) {
    Column(Modifier.fillMaxSize().dockSurface().cinemaPress(onClick = toggle)
        .semantics { contentDescription = if (expanded) "收起亮度波形" else "展开亮度波形" }
        .padding(horizontal = 7.dp, vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Mono("WFM", 8, Gold, bold = true)
            Mono("LUMA", 8, Muted)
            Spacer(Modifier.weight(1f))
            Mono(if (expanded) "▾" else "▴", 8, Gold)
        }
        Row(Modifier.fillMaxWidth().weight(1f), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
            Box(Modifier.weight(1f).fillMaxHeight().clip(RoundedCornerShape(3.dp)).background(Color(0xff0b0c0e))) {
                Canvas(Modifier.fillMaxSize()) {
                    repeat(5) { i ->
                        val y = size.height * i / 4f
                        drawLine(Gold.copy(alpha = 0.16f), Offset(0f, y), Offset(size.width, y), 1.dp.toPx() / 2)
                    }
                    repeat(7) { i ->
                        val x = size.width * (i + 1) / 8
                        drawLine(Gold.copy(alpha = 0.10f), Offset(x, 0f), Offset(x, size.height), 0.5.dp.toPx())
                    }
                }
                frame()?.waveform?.collectAsState()?.value?.let { Image(it.asImageBitmap(), "实时亮度波形", Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds) }
            }
            if (expanded) Column(Modifier.width(27.dp).fillMaxHeight(), verticalArrangement = Arrangement.SpaceBetween,
                horizontalAlignment = Alignment.End) {
                listOf("1023", "896", "768", "640", "512", "384", "256", "128", "0").forEach { Mono(it, 6, Gold) }
            }
        }
    }
}

@Composable
private fun StorageCard(modifier: Modifier, snapshot: Snapshot?) {
    val remaining = snapshot?.body?.remainingRaw?.takeIf { it < UINT_MAX - 1 }
    var observedMax by remember { mutableLongStateOf(0) }
    LaunchedEffect(remaining) { observedMax = maxOf(observedMax, remaining ?: 0) }
    val ratio = if (observedMax > 0 && remaining != null) (remaining.toFloat() / observedMax).coerceIn(0f, 1f) else 0f
    Column(modifier.fillMaxHeight().dockSurface().padding(horizontal = 7.dp, vertical = 4.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(5.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Canvas(Modifier.size(14.dp)) { monitorGlyph(MonitorGlyph.CARD, Color.White.copy(alpha = .66f)) }
            Column {
                Mono("CFexpress Card 1", 8, Muted)
                Mono(remaining?.let { String.format(Locale.US, "%02d:%02d:%02d", it / 3600, it / 60 % 60, it % 60) }
                    ?: "—", 13, Ink, bold = true)
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically) {
            LinearProgressIndicator(progress = { ratio }, modifier = Modifier.weight(1f).height(2.dp), color = CinemaBlue,
                trackColor = Color.White.copy(alpha = .10f), gapSize = 0.dp, drawStopIndicator = {})
            Mono(snapshot?.recordingFormat?.bitrateMbps?.let { "$it Mb/s" } ?: "—", 7, Muted)
        }
    }
}

@Composable
private fun LinkCard(modifier: Modifier, audio: Boolean, snapshot: Snapshot?, rtt: Double?, usb: Boolean, transmitting: Boolean,
                     anchors: CinemaAnchors, toggle: () -> Unit, openHost: () -> Unit, hostMenu: @Composable () -> Unit) {
    val label = if (audio) "AUDIO" else "LINK"
    val meter = snapshot?.audioLevel
    val fps = snapshot?.fps?.takeIf { it > 0 }
    val decibels = meter?.let { maxOf(it.leftLevel, it.rightLevel) }?.takeIf { it > 0 }?.let {
        "${(20 * kotlin.math.log10(it / 24.0)).roundToInt()} dB"
    }
    val flip = remember { Animatable(0f) }
    var face by remember { mutableStateOf(audio) }
    LaunchedEffect(audio) {
        if (face != audio) {
            flip.animateTo(-82f, tween(120))
            face = audio
            flip.snapTo(82f)
            flip.animateTo(0f, tween(180))
        } else flip.animateTo(0f, tween(90))
    }
    val color = if (face) Gold else Mist
    val connectionColor = if (usb && !transmitting) Lime else Mist
    val pulse by rememberInfiniteTransition(label = "图传指示")
        .animateFloat(.62f, 1f, infiniteRepeatable(tween(860), RepeatMode.Reverse), label = "连接")
    Column(modifier.fillMaxHeight().dockSurface().cinemaPress(onClick = toggle)
        .semantics { contentDescription = label }.padding(horizontal = 6.dp, vertical = 4.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically)) {
        Row(Modifier.fillMaxWidth().height(13.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(3.dp)) {
            Box(Modifier.size(17.dp, 15.dp).cinemaPress(onClick = openHost)
                .semantics { contentDescription = if (usb) "USB-C 与无线发射" else "无线主机" },
                contentAlignment = Alignment.Center) {
                Canvas(Modifier.size(12.dp).anchor(anchors, CinemaAnchor.DOCK_LINK)) {
                    val tint = connectionColor.copy(alpha = pulse)
                    if (usb) monitorGlyph(MonitorGlyph.USB, tint) else wifiGlyph(center, size.minDimension * .94f, tint)
                }
                hostMenu()
            }
            Row(Modifier.weight(1f).graphicsLayer {
                rotationX = flip.value
                cameraDistance = 12 * density
                alpha = 1f - kotlin.math.abs(flip.value) / 96
            }, verticalAlignment = Alignment.CenterVertically) {
                Mono(if (face) "AUDIO" else "LINK", 8, color, Modifier.weight(1f), true)
                val status = if (face) decibels ?: "−∞ dB"
                    else if (usb) fps?.let { "${it.roundToInt()} fps" } ?: "USB-C"
                    else listOfNotNull(rtt?.let { "${it.roundToInt()} ms" }, fps?.let { "${it.roundToInt()} fps" })
                        .joinToString(" · ").ifEmpty { "—" }
                Mono(status, 7, Muted)
            }
        }
        LedRow(if (face) "L" else "ms", if (face) meter?.leftLevel ?: 0 else linkLevel(rtt?.div(100)),
            if (face) meter?.leftPeak ?: 0 else 0, face)
        LedRow(if (face) "R" else "fps", if (face) meter?.rightLevel ?: 0 else linkLevel(fps?.let { (30 - it) / 30 }),
            if (face) meter?.rightPeak ?: 0 else 0, face)
    }
}

private fun linkLevel(pressure: Double?) = ((pressure ?: 0.0).coerceIn(0.0, 1.0) * 12).roundToInt() * 2

@Composable
private fun LedRow(label: String, level: Int, peak: Int, audio: Boolean) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        Mono(label, 7, Muted, Modifier.width(16.dp))
        Canvas(Modifier.weight(1f).height(3.5.dp)) {
            val gap = 2.dp.toPx()
            val width = (size.width - gap * 11) / 12
            val green = if (audio) 7 else 6
            val yellow = if (audio) 10 else 9
            if (width <= 0) return@Canvas
            repeat(12) { i ->
                val color = when { i < green -> Color(0xff33d168); i < yellow -> Color(0xffff9c31); else -> Color(0xffff4545) }
                val marker = peak > 0 && (peak - 1) / 2 == i
                val lit = i * 2 < level || marker
                val start = Offset(i * (width + gap), 0f)
                drawRoundRect(color.copy(alpha = if (lit) .95f else .28f), start, Size(width, size.height),
                    CornerRadius(1.dp.toPx()))
                if (marker) drawRoundRect(Color.White.copy(alpha = .68f), start, Size(width, size.height),
                    CornerRadius(1.dp.toPx()), style = Stroke(.55.dp.toPx()))
            }
        }
    }
}
