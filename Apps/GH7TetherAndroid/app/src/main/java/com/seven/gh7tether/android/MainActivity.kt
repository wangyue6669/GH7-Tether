package com.seven.gh7tether.android

import android.Manifest
import android.hardware.usb.UsbManager
import android.view.Window
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.ui.graphics.graphicsLayer
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.net.wifi.aware.AttachCallback
import android.net.wifi.aware.WifiAwareManager
import android.net.wifi.aware.WifiAwareSession
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

val Night = Color(0xff08090b)
val Panel = Color(0xff141619)
val StrokeColor = Color(0xff303338)
val Ink = Color(0xffedf0f2)
val Muted = Color(0xffa7adb5)
val Mist = Color(0xff70b7ff)
val Ruby = Color(0xffff3e50)
val Lime = Color(0xff76dc9b)
val Gold = Color(0xffe8cb85)

class MainActivity : ComponentActivity() {
    private var resumed by mutableStateOf(false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        applyCinemaImmersion(window)
        // The intent is local to the UI. It does not provide a network launch path.
        val offline = intent.getBooleanExtra("offline", false)
        val showcase = when {
            intent.getBooleanExtra("menu_genie_midflight", false) -> CinemaShowcase.MENU
            intent.getBooleanExtra("recording_tally", false) -> CinemaShowcase.TALLY
            intent.getBooleanExtra("dial_and_guides", false) -> CinemaShowcase.DIAL
            intent.getBooleanExtra("waveform_expanded", false) -> CinemaShowcase.WAVEFORM
            else -> CinemaShowcase.NONE
        }
        val demo = intent.getBooleanExtra("demo", false) || showcase != CinemaShowcase.NONE
        val skip = intent.getBooleanExtra("skip_boot", false)
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(primary = Mist, secondary = Gold, background = Night,
                surface = Panel, onSurface = Ink, outline = StrokeColor)) {
                CompositionLocalProvider(LocalContentColor provides Ink) {
                    CinemaApp(offline || demo, demo, skip, resumed, showcase) { keepOn ->
                        if (keepOn) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        applyCinemaImmersion(window)
    }

    override fun onPause() {
        resumed = false
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.onPause()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) applyCinemaImmersion(window)
    }

}

@Suppress("DEPRECATION")
internal fun applyCinemaImmersion(window: Window) {
    WindowCompat.setDecorFitsSystemWindows(window, false)
    if (window.attributes.layoutInDisplayCutoutMode != if (Build.VERSION.SDK_INT >= 35)
            WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        else WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES) {
        window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode = if (Build.VERSION.SDK_INT >= 35)
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            else WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
    }
    window.addFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN)
    val decor = window.decorView
    val legacy = android.view.View.SYSTEM_UI_FLAG_FULLSCREEN or android.view.View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
        android.view.View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or android.view.View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
        android.view.View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or android.view.View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
    if (decor.systemUiVisibility and legacy != legacy) decor.systemUiVisibility = decor.systemUiVisibility or legacy
    if (Build.VERSION.SDK_INT >= 31) window.setHideOverlayWindows(true)
    WindowCompat.getInsetsController(window, window.decorView).apply {
        systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        hide(WindowInsetsCompat.Type.systemBars())
    }
}

internal enum class CinemaShowcase { NONE, MENU, TALLY, DIAL, WAVEFORM }

internal fun canExploreConnections(requested: Boolean, offline: Boolean, foreground: Boolean, streaming: Boolean) =
    requested && !offline && foreground && !streaming

private data class MonitorScene(
    val snapshot: Snapshot?, val frames: kotlinx.coroutines.flow.StateFlow<VideoFrame?>?, val peer: Hello?,
    val permission: Permission, val rtt: Double?, val demo: Boolean, val usb: Boolean
)

@Composable
private fun CinemaApp(offline: Boolean, launchDemo: Boolean, skipBoot: Boolean, resumed: Boolean,
                      showcase: CinemaShowcase, screenOn: (Boolean) -> Unit) {
    val activity = LocalContext.current
    val context = activity.applicationContext
    val preferences = remember { context.getSharedPreferences("cinema", Context.MODE_PRIVATE) }
    val scope = rememberCoroutineScope()
    val anchors = remember { CinemaAnchors() }
    var chooser by remember { mutableStateOf(false) }
    var demo by rememberSaveable { mutableStateOf(launchDemo) }
    var discoveryError by remember { mutableStateOf<String?>(null) }
    var hosts by remember { mutableStateOf(emptyList<DiscoveredHost>()) }
    var cameras by remember { mutableStateOf(emptyList<UsbCamera>()) }
    var link by remember { mutableStateOf<ReceiverLink?>(null) }
    var usb by remember { mutableStateOf<GH7AndroidUSBSession?>(null) }
    var transmitter by remember { mutableStateOf<GH7AndroidWirelessTransmitter?>(null) }
    var keepOn by remember { mutableStateOf(preferences.getBoolean("keep_screen_on", true)) }
    var peak by remember { mutableStateOf(PeakColor.entries.getOrElse(preferences.getInt("peak_color", 0)) { PeakColor.GREEN }) }
    var openingShown by rememberSaveable { mutableStateOf(skipBoot || launchDemo) }
    var showAware by rememberSaveable { mutableStateOf(false) }
    var usbError by remember { mutableStateOf<String?>(null) }

    val current = link
    val wired = usb
    val tx = transmitter
    val linkState = current?.state?.collectAsState()?.value
    val usbState = wired?.state?.collectAsState()?.value
    val transmitterState = tx?.state?.collectAsState()?.value
    val connected = linkState?.permission != null || usbState?.streaming == true
    val explore = canExploreConnections(chooser, offline, resumed, connected)

    DisposableEffect(current) { onDispose { current?.close() } }
    DisposableEffect(wired) { onDispose { wired?.close() } }
    DisposableEffect(tx) { onDispose { tx?.close() } }
    DisposableEffect(explore) {
        val search = if (explore) {
            hosts = emptyList()
            discoveryError = null
            HostDiscovery(context, { hosts = it }, { discoveryError = it }).also { it.start() }
        } else null
        onDispose { search?.close() }
    }
    LaunchedEffect(explore) {
        if (!explore) return@LaunchedEffect
        val manager = context.getSystemService(UsbManager::class.java) ?: return@LaunchedEffect
        Log.i(USB_LOG, "usb:enumerate")
        while (true) {
            cameras = UsbCamera.list(manager)
            delay(480)
        }
    }
    LaunchedEffect(connected) { if (connected) chooser = false }
    LaunchedEffect(usbState?.finished) {
        if (usbState?.finished == true) {
            usbError = usbState.error
            usb = null
        }
    }
    LaunchedEffect(usbState?.streaming) { if (usbState?.streaming != true) transmitter = null }
    DisposableEffect(resumed, connected, demo, keepOn) {
        screenOn(resumed && (connected || demo) && keepOn)
        onDispose { screenOn(false) }
    }
    LaunchedEffect(resumed, current) {
        if (!resumed && current != null) {
            delay(45_000)
            link = null
        }
    }
    LaunchedEffect(resumed, wired, usbState?.streaming) {
        // The system USB permission activity pauses us while the cable session is still opening.
        if (!resumed && wired != null && usbState?.streaming == true) {
            delay(45_000)
            wired.close()
        }
    }

    val probe = remember { AwareProbe(context) }
    DisposableEffect(probe) { onDispose { probe.close() } }
    val permission = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.NEARBY_WIFI_DEVICES
        else Manifest.permission.ACCESS_FINE_LOCATION
    val grant = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        if (it) probe.run() else probe.inspect("权限未授予")
    }
    val runProbe: () -> Unit = {
        when {
            offline -> probe.inspect("离线模式 · 仅读取能力")
            !probe.feature -> probe.inspect("系统未声明 Wi-Fi Aware")
            ContextCompat.checkSelfPermission(activity, permission) == PackageManager.PERMISSION_GRANTED -> probe.run()
            else -> grant.launch(permission)
        }
    }

    var demoSnapshot by remember { mutableStateOf<Snapshot?>(null) }
    val demoFrames = remember { kotlinx.coroutines.flow.MutableStateFlow<VideoFrame?>(null) }
    var demoMenu by remember { mutableStateOf<VideoFrame?>(null) }
    LaunchedEffect(demo) {
        if (!demo) return@LaunchedEffect
        withContext(Dispatchers.Default) {
            val snapshot = context.assets.open("demo.json").use { Snapshot.decode(it.readBytes()) }
            val frame = context.assets.open("demo.jpg").use { BitmapFactory.decodeStream(it) }
            val menu = context.assets.open("demo-menu.jpg").use { BitmapFactory.decodeStream(it) }
            Triple(snapshot, videoFrame(frame), videoFrame(menu))
        }.let { (snapshot, frame, menu) ->
            demoSnapshot = snapshot?.let {
                when (showcase) {
                    CinemaShowcase.MENU -> it.copy(menu = true)
                    CinemaShowcase.TALLY -> it.copy(recordingStartMillis = System.currentTimeMillis() - 83_200)
                    else -> it
                }
            }
            demoFrames.value = frame
            demoMenu = menu
        }
    }
    val scene = when {
        demo -> MonitorScene(demoSnapshot, demoFrames, Hello("transmitter", "离线演示", "mac"),
            Permission.MASTER, 9.0, true, false)
        usbState?.streaming == true ->
            MonitorScene(usbState.snapshot, wired.frames, null, Permission.MASTER, null, false, true)
        linkState?.permission != null ->
            MonitorScene(linkState.snapshot, current.frame, linkState.peer, linkState.permission, linkState.rtt, false, false)
        else -> null
    }
    val motion = remember { Animatable(if (launchDemo) 1f else 0f) }
    var retained by remember { mutableStateOf<MonitorScene?>(null) }
    SideEffect { if (scene != null) retained = scene }
    LaunchedEffect(scene != null) {
        motion.animateTo(if (scene != null) 1f else 0f, HeroSpring)
        if (scene == null) retained = null
    }
    val shown = scene ?: retained
    val flight = motion.asState()
    val chooserMotion = androidx.compose.animation.core.animateFloatAsState(if (chooser) 1f else 0f,
        HeroSpring, label = "连接列表展开")
    val pending = usb != null && usbState?.streaming != true && usbState?.finished != true ||
        current != null && linkState?.error == null && linkState?.permission == null

    Box(Modifier.fillMaxSize().background(Color.Black).windowInsetsPadding(WindowInsets.displayCutout)
        .anchor(anchors, CinemaAnchor.ROOT)) {
        if (scene == null || flight.value < .995f) {
            Box(Modifier.fillMaxSize().graphicsLayer { alpha = 1f - smoothStep(.12f, .86f, flight.value) }) {
                Standby(openingShown, {
                    if (offline) demo = true else { usbError = null; chooser = true }
                }, { demo = true }, { showAware = true }, chooserMotion.value > .05f,
                    { openingShown = true }, usbError ?: linkState?.error, anchors)
            }
        }
        if (shown != null) {
            Box(Modifier.fillMaxSize().graphicsLayer { alpha = smoothStep(.18f, .88f, flight.value) }) {
                MonitorScreen(shown.snapshot, { shown.frames?.collectAsState()?.value }, shown.peer, shown.permission,
                    shown.rtt, shown.demo, keepOn, peak, probe, runProbe,
                    { keepOn = it; preferences.edit().putBoolean("keep_screen_on", it).apply() },
                    { peak = it; preferences.edit().putInt("peak_color", it.ordinal).apply() },
                    {
                        if (shown.demo) demo = false else if (shown.usb) {
                            transmitter = null
                            usb?.close()
                        } else link = null
                    }, anchors, if (shown.demo) showcase else CinemaShowcase.NONE,
                    if (shown.demo) demoMenu else null, shown.usb, transmitterState,
                    {
                        if (tx != null && transmitterState?.error == null) transmitter = null
                        else if (wired != null && usbState?.streaming == true && !offline) {
                            val tablet = context.resources.configuration.smallestScreenWidthDp >= 600
                            val identity = Hello.receiver(Build.MODEL, tablet).copy(role = "transmitter", cameraModel = "DC-GH7",
                                format = usbState.snapshot?.recordingFormat?.summary)
                            transmitter = GH7AndroidWirelessTransmitter(scope, context, wired, identity)
                        }
                    }, { peer -> tx?.grant(peer) }) { command ->
                    when {
                        scene == null -> false
                        shown.demo -> { demoSnapshot = demoSnapshot?.applyDemo(command); true }
                        shown.usb -> wired?.send(command) == true
                        else -> current?.send(command) == true
                    }
                }
            }
        }
        if (chooser || (chooserMotion.value > .005f && flight.value < .89f)) {
            val close: () -> Unit = {
                chooser = false
                link = null
                usb?.close()
            }
            BackHandler(chooser, onBack = close)
            ConnectionPanel(hosts, cameras, usbError ?: linkState?.error ?: discoveryError, pending,
                Modifier.align(Alignment.Center).graphicsLayer {
                    val p = chooserMotion.value.coerceIn(0f, 1f)
                    alpha = p * (1f - smoothStep(.05f, .80f, flight.value))
                    scaleX = .42f + .58f * p
                    scaleY = .22f + .78f * p
                    translationY = 46.dp.toPx() * (1 - p)
                }, close = close, anchors = anchors,
                connectUsb = { camera ->
                    val manager = context.getSystemService(UsbManager::class.java)
                    if (explore && manager != null && usb == null) {
                        usbError = null
                        link = null
                        usb = GH7AndroidUSBSession(scope, context, manager, camera)
                    }
                }, connect = { routes ->
                    if (explore && !pending) {
                        val tablet = context.resources.configuration.smallestScreenWidthDp >= 600
                        link = ReceiverLink(scope, routes, Hello.receiver(Build.MODEL, tablet))
                    }
                })
        }
        HeroFlight(anchors, flight)
    }

    if (showAware) {
        ConsoleDialog("本机无线能力探测", { showAware = false }) { ProbeCard(probe, runProbe, card = false) }
    }
}

private fun Snapshot.applyDemo(command: Command): Snapshot = when (command) {
    is Command.Write -> copy(parameters = parameters + (command.parameter.id to command.value))
    is Command.Record -> copy(recordingStartMillis = if (command.active) System.currentTimeMillis() else null)
    is Command.Menu -> copy(menu = command.open)
    is Command.SetRecordingFormat -> copy(recordingCatalog = recordingCatalog?.copy(currentFormatCode = command.code))
    is Command.SetRecordingFrameRateFilter -> copy(recordingFilter = recordingFilter?.copy(currentFrameRateRaw = command.raw))
    is Command.SetRecordingQuality -> {
        val entry = recordingCatalog?.entries?.firstOrNull { it.id == command.id }
        copy(recordingCatalog = recordingCatalog?.copy(currentQualityID = command.id),
            recordingFormat = entry?.let {
                RecordingFormat(it.resolution.width, it.resolution.height, it.rate.dropLast(1),
                    when (it.resolution.width) { 4096 -> "C4K"; 5760 -> "5.8K"; else -> "4K" },
                    when (it.resolution.width) { 4096 -> "17:9"; 5760 -> "4:3"; else -> "16:9" },
                    it.bitrateMbps, it.hlg, it.codec)
            } ?: recordingFormat)
    }
    else -> this
}

data class ProbeResult(val available: Boolean?, val instant: Boolean?, val pairing: Boolean?, val attach: String)

class AwareProbe(private val context: Context) {
    val feature = context.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_AWARE)
    val usb = context.packageManager.hasSystemFeature(PackageManager.FEATURE_USB_HOST)
    var result by mutableStateOf<ProbeResult?>(null)
        private set
    private val handler = Handler(Looper.getMainLooper())
    private var request = 0
    private var timer: Runnable? = null
    private var attached: WifiAwareSession? = null

    fun inspect(status: String): WifiAwareManager? {
        val manager = if (feature) context.getSystemService(WifiAwareManager::class.java) else null
        val characteristics = runCatching { manager?.characteristics }.onFailure {
            Log.w("GH7Aware", "读取 Wi-Fi Aware 特性失败", it)
        }.getOrNull()
        result = ProbeResult(runCatching { manager?.isAvailable }.getOrNull() ?: if (!feature) false else null,
            if (Build.VERSION.SDK_INT >= 31) characteristics?.isInstantCommunicationModeSupported else null,
            if (Build.VERSION.SDK_INT >= 34) characteristics?.isAwarePairingSupported else null, status)
        Log.i("GH7Aware", "feature=$feature usb=$usb result=$result")
        return manager
    }

    fun run() {
        close()
        val generation = request
        val manager = inspect("正在检测…") ?: run { inspect("服务不可用"); return }
        if (result?.available != true) {
            inspect("当前不可用")
            return
        }
        Log.i(NETWORK_LOG, "aware:attach")
        timer = Runnable {
            if (generation == request) {
                close()
                inspect("附着超时")
            }
        }.also { handler.postDelayed(it, 8_000) }
        val callback = object : AttachCallback() {
            override fun onAttached(session: WifiAwareSession) {
                if (generation != request) {
                    session.close()
                    return
                }
                attached = session
                inspect("附着成功")
                val readingMissing = Build.VERSION.SDK_INT >= 31 && result?.instant == null ||
                    Build.VERSION.SDK_INT >= 34 && result?.pairing == null
                if (readingMissing) {
                    timer?.let(handler::removeCallbacks)
                    timer = Runnable {
                        if (generation == request) {
                            inspect("附着成功")
                            if (result?.instant == null && result?.pairing == null) inspect("已附着 · 系统未返回特性")
                            close()
                        }
                    }.also { handler.postDelayed(it, 650) }
                } else close()
            }
            override fun onAttachFailed() {
                if (generation != request) return
                close()
                inspect("附着失败")
            }
        }
        runCatching { manager.attach(callback, handler) }.onFailure {
            close()
            inspect("无法附着 · ${it.javaClass.simpleName}")
        }
    }

    fun close() {
        request++
        timer?.let(handler::removeCallbacks)
        timer = null
        attached?.close()
        attached = null
    }
}

@Composable
fun ProbeCard(probe: AwareProbe, run: () -> Unit, card: Boolean = true) {
    Column(Modifier.fillMaxWidth().then(if (card) Modifier.background(Panel, MaterialTheme.shapes.medium) else Modifier)
        .padding(if (card) 12.dp else 0.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
        if (card) Text("本机无线能力探测", color = Ink)
        val result = probe.result
        Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
            ProbeValue("Wi-Fi Aware", probe.feature)
            ProbeValue("当前可用", result?.available)
            ProbeValue("即时通信", result?.instant)
            ProbeValue("NAN 4.0 配对", result?.pairing)
            ProbeValue("USB Host", probe.usb)
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            ConsoleButton("检测本机 Wi-Fi Aware", accent = Mist, enabled = result?.attach != "正在检测…", action = run)
            result?.let { Mono(it.attach, 11, Muted) }
        }
    }
}

@Composable
private fun ProbeValue(label: String, value: Boolean?) {
    Column {
        Mono(label, 10, Muted)
        Mono(when (value) { true -> "支持"; false -> "否"; null -> "—" }, 13,
            if (value == true) Lime else Ink)
    }
}
