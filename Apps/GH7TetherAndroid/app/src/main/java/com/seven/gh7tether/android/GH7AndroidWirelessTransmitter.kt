package com.seven.gh7tether.android

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.SystemClock
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

internal data class TransmittingPeer(val id: String, val hello: Hello, val permission: Permission)
internal data class TransmitterState(val running: Boolean = false, val peers: List<TransmittingPeer> = emptyList(),
                                    val error: String? = null)

internal class TransmitterInput {
    var hello: Hello? = null
        private set
    var permission: Permission = Permission.MONITOR
        private set
    fun identify(packet: Packet): Packet {
        check(hello == null)
        hello = Hello.decode(packet, "receiver")
        return permissionPacket(permission)
    }
    fun grant(value: Permission): Packet? {
        if (hello == null || value == permission) return null
        permission = value
        return permissionPacket(value)
    }
    fun command(packet: Packet): Command? = if (hello != null && permission == Permission.MASTER) decodeCommand(packet) else null
}

internal fun permissionPacket(permission: Permission) =
    Packet(PacketKind.PERMISSION, JSONObject.quote(permission.wire).encodeToByteArray())

internal fun decodeCommand(packet: Packet): Command? {
    if (packet.kind != PacketKind.COMMAND || !packet.kind.accepts(packet.payload.size)) return null
    return runCatching {
        val json = JSONObject(packet.payload.decodeToString())
        require(json.length() == 1)
        val name = json.keys().next()
        val fields = json.getJSONObject(name)
        fun number(key: String, max: Long): Long {
            val raw = fields.get(key) as Number
            return raw.toLong().also { require(it in 0..max && it.toDouble() == raw.toDouble()) }
        }
        fun narrow(key: String) = number(key, 65535).toInt()
        fun boolean() = fields.get("_0") as Boolean
        fun exact(n: Int) { require(fields.length() == n) }
        when (name) {
            "refresh" -> { exact(0); Command.Refresh }
            "write" -> { exact(2); Command.Write(Parameter.entries.first { it.id == number("parameter", UINT_MAX) }, number("value", UINT_MAX)) }
            "menu" -> { exact(1); Command.Menu(boolean()) }
            "touch" -> { exact(2); Command.Touch(narrow("x"), narrow("y")) }
            "touchAF" -> { exact(2); Command.TouchAF(narrow("x"), narrow("y")) }
            "afOneshot" -> { exact(0); Command.AFOneshot }
            "focus" -> { exact(1); Command.Focus(narrow("_0")) }
            "setRecordingFormat" -> { exact(1); Command.SetRecordingFormat(narrow("_0")) }
            "setRecordingQuality" -> { exact(1); Command.SetRecordingQuality(narrow("_0")) }
            "setRecordingFrameRateFilter" -> { exact(1); Command.SetRecordingFrameRateFilter(number("_0", UINT_MAX)) }
            "record" -> { exact(1); Command.Record(boolean()) }
            "capturePhoto" -> { exact(0); Command.CapturePhoto }
            else -> null
        }
    }.getOrNull()
}

internal class GH7AndroidWirelessTransmitter(
    scope: CoroutineScope, context: Context, private val usb: GH7AndroidUSBSession, private val identity: Hello
) : AutoCloseable {
    private val manager = context.getSystemService(NsdManager::class.java)
    private val mutableState = MutableStateFlow(TransmitterState())
    val state = mutableState.asStateFlow()
    private val lock = Any()
    private var stopped = false
    private var registerPending = false
    private var server: ServerSocket? = null
    private val peers = linkedMapOf<String, Peer>()
    private val listener = object : NsdManager.RegistrationListener {
        override fun onServiceRegistered(info: NsdServiceInfo) {
            synchronized(lock) {
                if (!stopped) mutableState.update { it.copy(running = true) }
                else runCatching { manager.unregisterService(this) }
            }
        }
        override fun onRegistrationFailed(info: NsdServiceInfo, error: Int) {
            stop("无线发射注册失败（$error）")
        }
        override fun onServiceUnregistered(info: NsdServiceInfo) = Unit
        override fun onUnregistrationFailed(info: NsdServiceInfo, error: Int) = Unit
    }

    private val worker = scope.launch(Dispatchers.IO) {
        try {
            if (!usb.state.value.streaming) return@launch
            coroutineScope {
                val serverSocket = synchronized(lock) {
                    if (stopped) return@coroutineScope
                    ServerSocket(0, 8).also { server = it }
                }
                val service = NsdServiceInfo().apply {
                    serviceType = "_gh7tether._tcp."
                    serviceName = (identity.name + " · GH7").utf8Prefix(63)
                    port = serverSocket.localPort
                    setAttribute("kind", identity.kind)
                    setAttribute("camera", identity.cameraModel.orEmpty().utf8Prefix(200))
                    setAttribute("format", identity.format.orEmpty().utf8Prefix(200))
                    setAttribute("version", "1")
                }
                synchronized(lock) {
                    if (stopped) return@coroutineScope
                    checkNotNull(manager).registerService(service, NsdManager.PROTOCOL_DNS_SD, listener)
                    registerPending = true
                }
                Log.i(NETWORK_LOG, "transmitter:start")
                launch { usb.rawJpeg.collect { data -> if (data != null) broadcast(Packet(PacketKind.JPEG, data)) } }
                launch {
                    usb.state.collect { event ->
                        if (!event.streaming) stop(null)
                        else event.snapshot?.wirePacket()?.let(::broadcast)
                    }
                }
                while (isActive) {
                    val socket = serverSocket.accept()
                    val peer = synchronized(lock) {
                        if (stopped || peers.size >= 8) null else Peer(socket).also { peers[it.id] = it }
                    }
                    if (peer == null) socket.close() else launch { peer.run() }
                }
            }
        } catch (e: Exception) {
            synchronized(lock) { if (!stopped) stop(e.message ?: "无线发射失败") }
        } finally { stop(null) }
    }

    fun grant(id: String) = synchronized(lock) {
        peers[id]?.let { peer ->
            val current = peer.input.permission
            peer.input.grant(if (current == Permission.MONITOR) Permission.MASTER else Permission.MONITOR)?.let(peer::reliable)
        }
        publishPeers()
    }

    private fun publishPeers() {
        mutableState.update { state -> state.copy(peers = peers.values.mapNotNull { p ->
            p.input.hello?.let { TransmittingPeer(p.id, it, p.input.permission) }
        }) }
    }

    private fun broadcast(packet: Packet) {
        if (!packet.kind.accepts(packet.payload.size)) return
        synchronized(lock) { peers.values.forEach { if (it.input.hello != null) it.offer(packet) } }
    }

    private fun stop(error: String?) {
        synchronized(lock) {
            if (stopped) return
            stopped = true
            if (registerPending) runCatching { manager.unregisterService(listener) }
            runCatching { server?.close() }
            peers.values.forEach { it.close() }
            peers.clear()
            mutableState.value = TransmitterState(error = error)
            Log.i(NETWORK_LOG, "transmitter:stop")
        }
    }

    override fun close() {
        stop(null)
        worker.cancel()
    }

    private inner class Peer(private val socket: Socket) {
        val id = UUID.randomUUID().toString()
        val input = TransmitterInput()
        private val recentSnapshot = AtomicReference<Packet?>(null)
        private val recentJPEG = AtomicReference<Packet?>(null)
        private val reliable = Channel<Packet>(32)
        private val signal = Channel<Unit>(Channel.CONFLATED)
        private val lastTraffic = AtomicLong(SystemClock.elapsedRealtime())

        fun reliable(packet: Packet) {
            if (reliable.trySend(packet).isSuccess) signal.trySend(Unit) else close()
        }
        fun offer(packet: Packet) {
            when (packet.kind) {
                PacketKind.SNAPSHOT -> recentSnapshot.set(packet)
                PacketKind.JPEG -> recentJPEG.set(packet)
                else -> return
            }
            signal.trySend(Unit)
        }

        suspend fun run() {
            try {
                coroutineScope {
                    socket.tcpNoDelay = true
                    val read = DataInputStream(BufferedInputStream(socket.getInputStream(), 64 * 1024))
                    val write = DataOutputStream(BufferedOutputStream(socket.getOutputStream()))
                    identity.packet().write(write)
                    write.flush()
                    val sender = launch {
                        try {
                            for (ignored in signal) {
                                while (true) {
                                    val packet = reliable.tryReceive().getOrNull() ?: recentSnapshot.getAndSet(null)
                                        ?: recentJPEG.getAndSet(null) ?: break
                                    packet.write(write)
                                    write.flush()
                                }
                            }
                        } finally { close() }
                    }
                    val heart = launch {
                        var sequence = 0L
                        while (isActive) {
                            delay(2000)
                            val identified = synchronized(lock) { input.hello != null }
                            val timeout = if (identified) 12_000 else 8_000
                            if (SystemClock.elapsedRealtime() - lastTraffic.get() > timeout) {
                                close()
                                break
                            }
                            if (identified) reliable(Packet(PacketKind.PING, ByteBuffer.allocate(8).putLong(++sequence).array()))
                        }
                    }
                    try {
                        while (isActive) {
                            val packet = Packet.read(read)
                            lastTraffic.set(SystemClock.elapsedRealtime())
                            synchronized(lock) {
                                if (stopped) return@synchronized
                                if (input.hello == null) {
                                    reliable(input.identify(packet))
                                    publishPeers()
                                    usb.state.value.snapshot?.wirePacket()?.takeIf { it.kind.accepts(it.payload.size) }?.let(::offer)
                                    usb.rawJpeg.value?.let { offer(Packet(PacketKind.JPEG, it)) }
                                } else if (packet.kind == PacketKind.PING) {
                                    reliable(Packet(PacketKind.PONG, packet.payload))
                                } else {
                                    input.command(packet)?.let(usb::send)
                                }
                            }
                        }
                    } finally { close(); sender.cancel(); heart.cancel() }
                }
            } catch (_: Exception) {
                // The peer owns its connection. A malformed or closed link does not stop the transmitter.
            } finally {
                close()
                synchronized(lock) { peers.remove(id); publishPeers() }
            }
        }

        fun close() {
            runCatching { socket.close() }
            signal.cancel()
            reliable.cancel()
        }
    }
}

private fun String.utf8Prefix(max: Int): String {
    val iterator = java.text.BreakIterator.getCharacterInstance(java.util.Locale.ROOT).apply { setText(this@utf8Prefix) }
    var used = 0
    var start = 0
    while (true) {
        val end = iterator.next()
        if (end == java.text.BreakIterator.DONE) return this
        used += substring(start, end).encodeToByteArray().size
        if (used > max) return substring(0, start)
        start = end
    }
}
