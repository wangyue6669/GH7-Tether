package com.seven.gh7tether.android

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.IOException
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean

internal const val USB_LOG = "GH7USB"

internal data class UsbCamera(val device: UsbDevice, val intf: UsbInterface, val input: UsbEndpoint, val output: UsbEndpoint) {
    val name get() = device.productName?.takeIf { it.contains("GH7", true) } ?: "Panasonic PTP · 校验 DC-GH7"
    val id get() = device.deviceName

    companion object {
        fun list(manager: UsbManager): List<UsbCamera> = manager.deviceList.values.mapNotNull { device ->
            if (device.vendorId != 0x04da) return@mapNotNull null
            (0 until device.interfaceCount).firstNotNullOfOrNull { index ->
                val intf = device.getInterface(index)
                if (intf.interfaceClass != UsbConstants.USB_CLASS_STILL_IMAGE) return@firstNotNullOfOrNull null
                val bulk = (0 until intf.endpointCount).map(intf::getEndpoint)
                    .filter { it.type == UsbConstants.USB_ENDPOINT_XFER_BULK }
                val input = bulk.firstOrNull { it.direction == UsbConstants.USB_DIR_IN } ?: return@firstNotNullOfOrNull null
                val output = bulk.firstOrNull { it.direction == UsbConstants.USB_DIR_OUT } ?: return@firstNotNullOfOrNull null
                UsbCamera(device, intf, input, output)
            }
        }.sortedBy { it.id }
    }
}

private fun bulkPipe(connection: UsbDeviceConnection, camera: UsbCamera) = ChunkedPtpPipe(
    receive = { buffer, offset, length, timeout ->
        connection.bulkTransfer(camera.input, buffer, offset, length, timeout)
    },
    send = { buffer, offset, length, timeout ->
        connection.bulkTransfer(camera.output, buffer, offset, length, timeout).also { result ->
            if (result < 0) Log.w(USB_LOG, "bulk OUT endpoint=0x%02X return=%d requested=%d timeoutMs=%d"
                .format(camera.output.address, result, length, timeout))
        }
    },
    release = {
        try { Log.i(USB_LOG, "releaseInterface: result=${connection.releaseInterface(camera.intf)}") }
        finally {
            connection.close()
            Log.i(USB_LOG, "close: USB file descriptor closed")
        }
    },
    recoverFirstOpen = {
        // Re-select the claimed alternate setting via kernel USBDEVFS_SETINTERFACE so host xHCI ring
        // and device endpoint stay synchronized. Do NOT send raw EP0 CLEAR_FEATURE(ENDPOINT_HALT),
        // which resets device sequence numbers without updating the Linux xHCI host ring on USB 3.0.
        Log.i(USB_LOG, "open retry: setInterface result=${connection.setInterface(camera.intf)}")
    }
)

private suspend fun requestUsbPermission(context: Context, manager: UsbManager, device: UsbDevice): Boolean {
    if (manager.hasPermission(device)) {
        Log.i(USB_LOG, "permission: already granted")
        return true
    }
    val action = context.packageName + ".USB_PERMISSION." + UUID.randomUUID()
    val mutable = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
    val intent = PendingIntent.getBroadcast(context, 0, Intent(action).setPackage(context.packageName),
        PendingIntent.FLAG_ONE_SHOT or mutable)
    val result = CompletableDeferred<Boolean>()
    val receiver = object : BroadcastReceiver() {
        @Suppress("DEPRECATION")
        override fun onReceive(ctx: Context, callback: Intent) {
            if (callback.action != action) return
            val returned = if (Build.VERSION.SDK_INT >= 33)
                callback.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
            else callback.getParcelableExtra<UsbDevice>(UsbManager.EXTRA_DEVICE)
            if (returned != null && returned.deviceName != device.deviceName) return
            when {
                manager.hasPermission(device) -> if (result.complete(true)) Log.i(USB_LOG, "permission: granted by broadcast")
                returned != null && callback.hasExtra(UsbManager.EXTRA_PERMISSION_GRANTED) &&
                    !callback.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false) ->
                    if (result.complete(false)) Log.i(USB_LOG, "permission: denied by broadcast")
            }
        }
    }
    var registered = false
    try {
        ContextCompat.registerReceiver(context, receiver, IntentFilter(action), ContextCompat.RECEIVER_EXPORTED)
        registered = true
        return withTimeoutOrNull(45_000) {
            coroutineScope {
                val poll = launch {
                    while (isActive && !result.isCompleted) {
                        delay(200)
                        if (manager.hasPermission(device) && result.complete(true)) {
                            Log.i(USB_LOG, "permission: granted by 200ms poll")
                        }
                    }
                }
                try {
                    Log.i(USB_LOG, "usb:permission requested")
                    manager.requestPermission(device, intent)
                    result.await()
                } finally { poll.cancel() }
            }
        } ?: throw IOException("USB 授权：等待系统确认超时")
    } finally {
        if (registered) context.unregisterReceiver(receiver)
        intent.cancel()
    }
}

internal data class UsbState(val snapshot: Snapshot? = null, val streaming: Boolean = false,
                             val finished: Boolean = false, val error: String? = null)

internal class GH7AndroidUSBSession(
    scope: CoroutineScope, private val context: Context, private val manager: UsbManager, private val camera: UsbCamera
) : AutoCloseable {
    private val stopping = AtomicBoolean(false)
    private val actions = Channel<Command>(32)
    private val stateFeed = MutableStateFlow(UsbState())
    private val jpegFeed = MutableStateFlow<ByteArray?>(null)
    private val decoder = JpegPipeline(scope)
    val frames = decoder.frame
    val state = stateFeed.asStateFlow()
    val rawJpeg = jpegFeed.asStateFlow()

    private val job = scope.launch(Dispatchers.IO) {
        var ptp: PtpSession? = null
        var pipe: ChunkedPtpPipe? = null
        var error: String? = null
        try {
            if (!requestUsbPermission(context, manager, camera.device)) throw IOException("USB 授权未通过")
            if (stopping.get()) return@launch
            Log.i(USB_LOG, "usb:open vid=%04X pid=%04X interface=%d/%d bulkOut=0x%02X bulkIn=0x%02X maxPacket=%d/%d"
                .format(camera.device.vendorId, camera.device.productId, camera.intf.id, camera.intf.alternateSetting,
                    camera.output.address, camera.input.address, camera.output.maxPacketSize, camera.input.maxPacketSize))
            val connection = manager.openDevice(camera.device) ?: throw IOException("usb:open：无法打开 USB 设备")
            if (!connection.claimInterface(camera.intf, true)) {
                connection.close()
                throw IOException("无法声明 USB PTP 接口")
            }
            pipe = bulkPipe(connection, camera)
            ptp = PtpSession(pipe) { Log.i(USB_LOG, it) }
            Log.i(USB_LOG, "usb:claimInterface succeeded")
            runCamera(ptp)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (!stopping.get()) {
                error = e.message ?: "USB 会话失败"
                Log.w(USB_LOG, "USB 会话异常", e)
            }
        } finally {
            stopping.set(true)
            stateFeed.value = UsbState(error = error)
            withContext(NonCancellable + Dispatchers.IO) {
                pipe?.startCleanup()
                runCatching { ptp?.close() }.onFailure { Log.w(USB_LOG, "USB 关闭失败", it) }
            }
            actions.cancel()
            decoder.close()
            jpegFeed.value = null
            stateFeed.value = UsbState(finished = true, error = error)
            Log.i(USB_LOG, "usb:closed")
        }
    }

    fun send(command: Command): Boolean = !stopping.get() && state.value.streaming && actions.trySend(command).isSuccess

    override fun close() {
        if (stopping.compareAndSet(false, true)) job.cancel()
    }

    private suspend fun runCamera(ptp: PtpSession) {
        val identity = ptp.begin()
        var snapshot = blankSnapshot(identity.model, identity.firmware)
        var frameMenu = false
        var menuUntil = 0L
        var recordUntil = 0L
        var stopFocus = false
        var afArea = false
        var heldTouch: Command.Touch? = null
        var lastPoll = 0L
        var lastBattery = 0L
        var lastFormat = 0L
        var missReason = ""
        val frameTimes = ArrayDeque<Long>()

        fun read(recipe: PtpRecipe): ByteArray? = try {
            ptp.exchange(recipe).takeIf { it.isNotEmpty() }
        } catch (_: PtpResponseError) { null }
        fun stateOrNull(): CameraBody? = read(PtpRecipe.read(0x9414, 0x12000010))
            ?.let { runCatching { parseBody(it, CameraBody(null, null, null, null, null)) }.getOrNull() }
        fun publish() {
            snapshot = snapshot.copy(canChangeRecordingFormat = !snapshot.menu && snapshot.recordingStartMillis == null &&
                snapshot.recordingCatalog != null && !snapshot.switchingRecordingFormat)
            stateFeed.value = UsbState(snapshot, true)
        }
        fun exposure() {
            val selected = mutableMapOf<Long, Long>()
            val options = mutableMapOf<Long, Capability>()
            for (tag in PtpRecipe.groups) {
                read(PtpRecipe.read(0x9402, tag))?.let { runCatching { selected.putAll(readExposure(it)) } }
                read(PtpRecipe.read(0x9107, tag, 0, 0))
                read(PtpRecipe.read(0x9108, tag, 0, 0))?.let { raw ->
                    val widths = Parameter.entries.filter { it.id and 0xfffffff0 == tag }
                        .associate { it.id to if (it.wide) 4 else 2 }
                    runCatching { options.putAll(capabilityTable(raw, tag, widths)) }
                }
            }
            options.forEach { (tag, capability) -> selected.putIfAbsent(tag, capability.current) }
            snapshot = snapshot.copy(parameters = selected, capabilities = options,
                videoShutterMode = selected.containsKey(Parameter.ANGLE.id))
        }
        fun format() {
            val status = read(PtpRecipe.read(0x9408, 0x06000010))
            val capabilities = read(PtpRecipe.read(0x9108, 0x06000010, 0, 0))
            val filterState = read(PtpRecipe.read(0x9408, 0x06000030))
            val filterCaps = read(PtpRecipe.read(0x9108, 0x06000030, 0, 0))
            val catalog = status?.let { runCatching { recordingCatalog(it, capabilities) }.getOrNull() }
            val filter = runCatching { filterState?.tlvs()?.get(0x06000031)?.u32(0) }.getOrNull()
            val choices = filterCaps?.let {
                runCatching { capabilityTable(it, 0x06000030, mapOf(0x06000031L to 4))[0x06000031]?.choices }.getOrNull()
            }.orEmpty()
            snapshot = snapshot.copy(recordingCatalog = catalog, recordingFormat = catalog?.current?.displayFormat(),
                recordingFilter = FormatFilter(filter, choices))
        }
        fun body(battery: Boolean) {
            val recent = stateOrNull()
            var updated = recent?.copy(focusBar = snapshot.body.focusBar, batteryPercent = snapshot.body.batteryPercent)
                ?: snapshot.body
            read(PtpRecipe.read(0x9414, 0x12010040))?.let { bytes ->
                updated = runCatching { parseBody(bytes, updated) }.getOrDefault(updated)
            }
            if (battery) read(PtpRecipe.read(0x9414, 0x16000010))?.let {
                updated = updated.copy(batteryPercent = runCatching { parseBattery(it) }.getOrNull())
            }
            var start = snapshot.recordingStartMillis
            val elapsed = updated.elapsedRaw
            if (elapsed != null && SystemClock.elapsedRealtime() >= recordUntil) {
                val statusIsRec = updated.stateRaw in setOf(1, 2, 8, 9, 10, 11)
                val explicitlyIdle = updated.stateRaw != null && !statusIsRec
                if (elapsed >= UINT_MAX - 1 || explicitlyIdle) start = null
                else if (start == null && (statusIsRec || (updated.stateRaw == null && elapsed > 0))) {
                    start = System.currentTimeMillis() - elapsed * 1000
                    recordUntil = SystemClock.elapsedRealtime() + 2500
                }
            }
            snapshot = snapshot.copy(body = updated, recordingStartMillis = start)
        }
        fun pull(): Boolean {
            val raw = try { ptp.exchange(PtpRecipe.frame) }
            catch (e: PtpResponseError) {
                if (e.code != 0x2019) throw e
                missReason = "0x2019 DeviceBusy"
                return false
            }
            val data = cameraJpeg(raw)
            val shape = data?.let { jpegShape(it.jpeg) }
            if (data == null || shape == null) {
                missReason = "${raw.size} B 无可解码 JPEG"
                return false
            }
            val now = SystemClock.elapsedRealtime()
            frameMenu = shape.first == 960 && shape.second == 640
            frameTimes.addLast(now)
            while (frameTimes.size > 1 && now - frameTimes.first() > 2000) frameTimes.removeFirst()
            val fps = if (now > frameTimes.first()) (1000.0 * (frameTimes.size - 1) / (now - frameTimes.first())).coerceIn(0.0, 120.0) else 0.0
            snapshot = snapshot.copy(menu = if (now < menuUntil) snapshot.menu else frameMenu,
                fps = fps, jpegBytes = data.jpeg.size, audioLevel = data.audio)
            jpegFeed.value = data.jpeg
            decoder.offer(data.jpeg)
            return true
        }

        suspend fun apply(command: Command) {
            if (snapshot.menu && command !is Command.Menu && command !is Command.Touch && command != Command.Focus(0)) return
            val recipe = PtpRecipe.control(command)
            when (command) {
                Command.Refresh -> { exposure(); body(true); format() }
                is Command.Write -> if (snapshot.capabilities[command.parameter.id]?.choices?.contains(command.value) == true) {
                    ptp.exchange(checkNotNull(recipe))
                    val key = command.parameter.id and 0xfffffff0
                    read(PtpRecipe.read(0x9402, key))?.let {
                        snapshot = snapshot.copy(parameters = snapshot.parameters + readExposure(it))
                    }
                }
                is Command.Menu -> if (snapshot.menu != command.open) {
                    ptp.exchange(checkNotNull(recipe))
                    snapshot = snapshot.copy(menu = command.open)
                    menuUntil = SystemClock.elapsedRealtime() + 1200
                }
                is Command.Touch -> if (snapshot.menu && frameMenu) {
                    heldTouch = command
                    ptp.exchange(checkNotNull(recipe))
                    delay(80)
                    ptp.exchange(PtpRecipe.touchUp(command))
                    heldTouch = null
                }
                is Command.TouchAF -> try { ptp.exchange(checkNotNull(recipe)) } catch (_: PtpResponseError) {
                    afArea = true
                    ptp.exchange(PtpRecipe.afArea(command))
                    ptp.exchange(PtpRecipe.afEnd)
                    afArea = false
                    ptp.exchange(checkNotNull(PtpRecipe.control(Command.AFOneshot)))
                }
                is Command.Focus -> if (command.drive != 0 || stopFocus) {
                    stopFocus = true
                    ptp.exchange(checkNotNull(recipe))
                    if (command.drive != 0) {
                        delay(200)
                        ptp.exchange(checkNotNull(PtpRecipe.control(Command.Focus(0))))
                    }
                    stopFocus = false
                }
                is Command.Record -> if ((snapshot.recordingStartMillis != null) != command.active) {
                    try {
                        ptp.exchange(checkNotNull(recipe))
                        recordUntil = SystemClock.elapsedRealtime() + 2500
                        snapshot = snapshot.copy(recordingStartMillis = System.currentTimeMillis().takeIf { command.active })
                    } catch (rejected: PtpResponseError) {
                        if (!command.active && (rejected.code == 0x2002 || rejected.code == 0x201d)) {
                            recordUntil = SystemClock.elapsedRealtime() + 2500
                            snapshot = snapshot.copy(recordingStartMillis = null)
                        } else throw rejected
                    }
                }
                is Command.SetRecordingFormat, is Command.SetRecordingQuality, is Command.SetRecordingFrameRateFilter -> {
                    val allowed = when (command) {
                        is Command.SetRecordingFormat -> snapshot.recordingCatalog?.availableFormatCodes?.contains(command.code)
                        is Command.SetRecordingQuality -> snapshot.recordingCatalog?.allowedQualityIDs?.contains(command.id)
                        is Command.SetRecordingFrameRateFilter -> snapshot.recordingFilter?.allowedFrameRateRaws?.contains(command.raw)
                        else -> false
                    }
                    if (allowed != true || snapshot.recordingStartMillis != null) return
                    val fresh = stateOrNull()
                    if (fresh?.stateRaw == null || fresh.stateRaw == 1 || fresh.stateRaw == 2 ||
                        fresh.elapsedRaw?.let { it == 0L || it >= UINT_MAX - 1 } != true) {
                        snapshot = snapshot.copy(recordingFormatNotice = "无法核对机身录像状态")
                        return
                    }
                    snapshot = snapshot.copy(switchingRecordingFormat = true, recordingFormatNotice = null)
                    publish()
                    try {
                        ptp.exchange(checkNotNull(recipe))
                        delay(300)
                        format()
                        exposure()
                    } finally { snapshot = snapshot.copy(switchingRecordingFormat = false) }
                }
                else -> ptp.exchange(checkNotNull(recipe))
            }
        }

        try {
            delay(250)
            val recommended = read(PtpRecipe.read(0x9414, 0x0d800012))
            val current = read(PtpRecipe.read(0x9414, 0x0d800011))
            val upgrade = runCatching {
                val list = recommended?.tlvs()?.get(0x0d800012) ?: return@runCatching null
                val count = list.u16(0)
                require(count <= 64 && list.size == 4 + count * 8 && list.u16(2) == 8)
                List(count) { 4 + it * 8 }.filter { list.u16(it + 2) in 1..1280 && list.u16(it) in 1..960 }
                    .maxByOrNull { list.u16(it) * list.u16(it + 2) }
                    ?.let { list.copyOfRange(it, it + 8) }
                    ?.takeUnless { it.contentEquals(current?.tlvs()?.get(0x0d800011)) }
            }.getOrNull()
            if (upgrade != null) read(PtpRecipe.setting(0x9415, 0x0d800011, upgrade))
            delay(250)
            ptp.startPreview()
            delay(426)
            val firstFrameStart = SystemClock.elapsedRealtime()
            for (attempt in 1..25) {
                if (pull()) {
                    if (withTimeoutOrNull(105) { frames.filterNotNull().first() } != null) {
                        Log.i(USB_LOG, "firstFrame: attempt=$attempt jpeg=${snapshot.jpegBytes} B elapsedMs=${SystemClock.elapsedRealtime() - firstFrameStart}")
                        break
                    }
                    missReason = "JPEG 解码未完成"
                }
                if (attempt == 1 || attempt % 5 == 0) Log.i(USB_LOG, "firstFrame: attempt=$attempt $missReason")
                if (attempt < 25) delay(40)
            }
            if (frames.value == null) throw IOException("firstFrame：25 次未取得取景画面（$missReason）")
            exposure()
            format()
            body(true)
            publish()
            var lastPublished = 0L
            var consecutiveMisses = 0
            var lastMetrics = SystemClock.elapsedRealtime()
            while (!stopping.get()) {
                val start = SystemClock.elapsedRealtime()
                val command = actions.tryReceive().getOrNull()
                if (command != null) {
                    snapshot = try { apply(command); snapshot.copy(error = null) }
                    catch (rejected: PtpResponseError) { snapshot.copy(error = rejected.message) }
                }
                if (!pull()) {
                    ++consecutiveMisses
                    if (consecutiveMisses == 1 || consecutiveMisses % 5 == 0) {
                        Log.i(USB_LOG, "frame: attempt=$consecutiveMisses $missReason")
                    }
                    if (consecutiveMisses >= 25) throw IOException("frame：25 次未取得 JPEG（$missReason）")
                    delay(40)
                    continue
                }
                consecutiveMisses = 0
                if (start - lastMetrics >= 4000) {
                    Log.i(USB_LOG, "fps: %.2f jpeg=%d B".format(snapshot.fps, snapshot.jpegBytes))
                    lastMetrics = start
                }
                if (!snapshot.menu && start - lastPoll > 900) {
                    val battery = start - lastBattery > 15000
                    body(battery)
                    lastPoll = start
                    if (battery) lastBattery = start
                } else if (!snapshot.menu && snapshot.recordingStartMillis == null && start - lastFormat > 6000) {
                    format()
                    lastFormat = start
                }
                if (command != null || start - lastPublished > 180) { publish(); lastPublished = start }
                delay((30 - (SystemClock.elapsedRealtime() - start)).coerceAtLeast(1))
            }
        } finally {
            heldTouch?.let { runCatching { ptp.exchange(PtpRecipe.touchUp(it)) } }
            if (afArea) runCatching { ptp.exchange(PtpRecipe.afEnd) }
            if (stopFocus) runCatching { ptp.exchange(checkNotNull(PtpRecipe.control(Command.Focus(0)))) }
        }
    }
}
