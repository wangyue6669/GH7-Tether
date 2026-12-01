package com.seven.gh7tether.android

import android.content.Context
import android.net.Network
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.SystemClock
import android.util.Log
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.util.ArrayDeque
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

internal const val NETWORK_LOG = "GH7Network"
private const val SERVICE_TYPE = "_gh7tether._tcp."

data class Route(val host: String, val port: Int, val address: InetAddress? = null, val network: Network? = null) {
    companion object {
        private val ipPort = Regex("""(?:\[([0-9a-fA-F:.]+(?:%[A-Za-z0-9_.-]+)?)\]|(\d{1,3}(?:\.\d{1,3}){3})):(\d{1,5})""")
        fun parse(text: String): Route? {
            val match = ipPort.matchEntire(text.trim()) ?: return null
            val port = match.groupValues[3].toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
            val v4 = match.groupValues[2]
            if (v4.isNotEmpty() && v4.split('.').any { it.toInt() !in 0..255 }) return null
            val v6 = match.groupValues[1]
            if (v6.isNotEmpty() && ':' !in v6) return null
            return Route(v6.ifEmpty { v4 }, port)
        }
    }
}

data class ServiceKey(val name: String, val type: String, val domain: String)
data class DiscoveredHost(val key: ServiceKey, val kind: String, val format: String?, val routes: List<Route>)

/** Created only while the user has opened the connection chooser. Callbacks run on the main thread. */
@Suppress("DEPRECATION")
class HostDiscovery(private val context: Context, private val onHosts: (List<DiscoveredHost>) -> Unit,
                    private val onError: (String) -> Unit) : AutoCloseable {
    private val manager = context.getSystemService(NsdManager::class.java)
    private val entries = linkedMapOf<Pair<ServiceKey, Network?>, DiscoveredHost>()
    private val activeServices = linkedSetOf<Pair<ServiceKey, Network?>>()
    private val removers = mutableMapOf<Pair<ServiceKey, Network?>, () -> Unit>()
    private val resolves = ArrayDeque<NsdServiceInfo>()
    private var resolving = false
    private var lock: WifiManager.MulticastLock? = null
    private var closed = false
    private var discoveryRequested = false

    private val discovery = object : NsdManager.DiscoveryListener {
        override fun onDiscoveryStarted(serviceType: String) = Unit
        override fun onDiscoveryStopped(serviceType: String) = Unit
        override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) = main {
            fail("搜索失败（$errorCode），可手动输入 IP")
        }
        override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) = Unit
        override fun onServiceFound(serviceInfo: NsdServiceInfo) = main { found(serviceInfo) }
        override fun onServiceLost(serviceInfo: NsdServiceInfo) = main { remove(key(serviceInfo)) }
    }

    fun start() {
        Log.i(NETWORK_LOG, "discovery:start")
        runCatching {
            if (Build.VERSION.SDK_INT < 34) {
                lock = context.getSystemService(WifiManager::class.java)?.createMulticastLock("GH7 discovery")
                    ?.apply { setReferenceCounted(false); acquire() }
            }
            checkNotNull(manager).discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discovery)
            discoveryRequested = true
        }.onFailure { fail("无法搜索无线主机，可手动输入 IP") }
    }

    private fun main(block: () -> Unit) {
        context.mainExecutor.execute { if (!closed) block() }
    }

    private fun key(info: NsdServiceInfo): Pair<ServiceKey, Network?> {
        val parts = info.serviceType.trim('.').lowercase(Locale.ROOT).split('.', limit = 3)
        val type = parts.take(2).joinToString(".")
        val domain = parts.getOrNull(2)?.plus(".") ?: "local."
        return ServiceKey(info.serviceName, type, domain) to if (Build.VERSION.SDK_INT >= 33) info.network else null
    }

    private fun found(info: NsdServiceInfo) {
        val key = key(info)
        if (key.first.type != SERVICE_TYPE.trimEnd('.') || activeServices.size >= 64 || !activeServices.add(key)) return
        publish(info, key)
        if (Build.VERSION.SDK_INT >= 34 && register(info, key)) return
        enqueue(info)
    }

    @androidx.annotation.RequiresApi(34)
    private fun register(info: NsdServiceInfo, key: Pair<ServiceKey, Network?>): Boolean {
        val callback = object : NsdManager.ServiceInfoCallback {
            override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                removers.remove(key)
                if (!closed && key in activeServices) enqueue(info)
            }
            override fun onServiceUpdated(serviceInfo: NsdServiceInfo) {
                if (!closed && key in activeServices) publish(serviceInfo, key)
            }
            override fun onServiceLost() = remove(key)
            override fun onServiceInfoCallbackUnregistered() = Unit
        }
        return runCatching {
            manager.registerServiceInfoCallback(info, context.mainExecutor, callback)
            removers[key] = { manager.unregisterServiceInfoCallback(callback) }
        }.isSuccess
    }

    private fun enqueue(info: NsdServiceInfo) {
        resolves.addLast(info)
        resolveNext()
    }

    private fun resolveNext() {
        if (closed || resolving) return
        val info = resolves.pollFirst() ?: return
        val key = key(info)
        if (key !in activeServices) {
            resolveNext()
            return
        }
        resolving = true
        val listener = object : NsdManager.ResolveListener {
            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) = main {
                resolving = false
                resolveNext()
            }
            override fun onServiceResolved(serviceInfo: NsdServiceInfo) = main {
                if (key in activeServices) publish(serviceInfo, key)
                resolving = false
                resolveNext()
            }
        }
        runCatching { manager.resolveService(info, listener) }.onFailure { listener.onResolveFailed(info, -1) }
    }

    private fun publish(info: NsdServiceInfo, key: Pair<ServiceKey, Network?>) {
        val addresses = if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)
        val network = if (Build.VERSION.SDK_INT >= 33) info.network ?: key.second else null
        val routes = addresses.asSequence().filter { info.port in 1..65535 }.map {
            Route(it.hostAddress ?: info.serviceName, info.port, it, network)
        }.toList()
        val attributes = info.attributes
        entries[key] = DiscoveredHost(key.first, attributes["kind"]?.decodeToString() ?: "mac",
            listOfNotNull(attributes["camera"]?.decodeToString()?.takeIf(String::isNotBlank),
                attributes["format"]?.decodeToString()?.takeIf(String::isNotBlank)).joinToString(" · ")
                .ifBlank { null }, routes)
        publishDirectory()
    }

    private fun remove(key: Pair<ServiceKey, Network?>) {
        if (closed) return
        activeServices.remove(key)
        entries.remove(key)
        removers.remove(key)?.let { runCatching(it) }
        publishDirectory()
    }

    private fun publishDirectory() {
        onHosts(entries.values.groupBy { it.key }.values.map { sightings ->
            val preferred = sightings.maxBy { it.format?.length ?: 0 }
            preferred.copy(routes = sightings.flatMap { it.routes }.distinct()
                .sortedBy { it.address?.isLinkLocalAddress == true })
        }.sortedBy { it.key.name.lowercase(Locale.ROOT) })
    }

    private fun fail(message: String) {
        close()
        onError(message)
    }

    override fun close() {
        if (closed) return
        closed = true
        if (discoveryRequested) runCatching { manager.stopServiceDiscovery(discovery) }
        removers.values.forEach { runCatching(it) }
        removers.clear()
        activeServices.clear()
        entries.clear()
        resolves.clear()
        lock?.let { if (it.isHeld) it.release() }
        lock = null
        Log.i(NETWORK_LOG, "discovery:stop")
    }
}

data class LinkState(val peer: Hello? = null, val permission: Permission? = null, val snapshot: Snapshot? = null,
                     val rtt: Double? = null, val error: String? = null)

class ReceiverLink(scope: CoroutineScope, private val routes: List<Route>, private val hello: Hello) : AutoCloseable {
    private val lock = Any()
    private var socket: Socket? = null
    private var closed = false
    private val decoder = JpegPipeline(scope)
    private val outgoing = Channel<Packet>(32)
    private val mutableState = MutableStateFlow(LinkState())
    val state = mutableState.asStateFlow()
    val frame = decoder.frame
    private val job: Job = scope.launch(Dispatchers.IO) {
        try {
            runLink()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: EOFException) {
            mutableState.value = LinkState(error = "无线主机已断开")
        } catch (failure: Exception) {
            Log.w(NETWORK_LOG, "link:failed", failure)
            mutableState.value = LinkState(error = failure.message ?: "无线连接失败")
        } finally {
            synchronized(lock) {
                closed = true
                runCatching { socket?.close() }
                socket = null
            }
            decoder.close()
            outgoing.cancel()
        }
    }

    fun send(command: Command): Boolean {
        if (state.value.permission != Permission.MASTER) return false
        if (outgoing.trySend(command.packet()).isSuccess) return true
        synchronized(lock) { runCatching { socket?.close() } }
        return false
    }

    private fun open(): Socket {
        var failure: IOException? = null
        for (route in routes.take(6)) {
            val candidate = synchronized(lock) {
                if (closed) throw CancellationException()
                (route.network?.socketFactory?.createSocket() ?: Socket()).also { socket = it }
            }
            try {
                candidate.tcpNoDelay = true
                candidate.connect(route.address?.let { InetSocketAddress(it, route.port) }
                    ?: InetSocketAddress(route.host, route.port), 2500)
                return candidate
            } catch (e: IOException) {
                runCatching { candidate.close() }
                failure = e
            }
        }
        throw IOException("无法连接无线主机", failure)
    }

    private suspend fun runLink() = coroutineScope {
        Log.i(NETWORK_LOG, "socket:start")
        val socket = open()
        val started = SystemClock.elapsedRealtime()
        val lastTraffic = AtomicLong(started)
        val pendingPing = AtomicReference<Pair<Long, Long>?>(null)
        val input = DataInputStream(BufferedInputStream(socket.getInputStream(), 64 * 1024))
        val output = DataOutputStream(BufferedOutputStream(socket.getOutputStream()))
        // Closing the socket unblocks native reads/writes when a sibling fails.
        try {
            hello.packet().write(output)
            output.flush()
            val writer = launch {
                try {
                    for (packet in outgoing) {
                        if (packet.kind != PacketKind.COMMAND || state.value.permission == Permission.MASTER) {
                            packet.write(output)
                            output.flush()
                        }
                    }
                } catch (e: IOException) {
                    runCatching { socket.close() }
                    throw e
                }
            }
            val timeout = AtomicReference<String?>(null)
            val heartbeat = launch {
                var sequence = 0L
                var nextPing = started + 2000
                while (isActive) {
                    delay(1000)
                    val now = SystemClock.elapsedRealtime()
                    if (state.value.permission == null && now - started > 8000) {
                        timeout.set("等待无线握手超时")
                        socket.close()
                        break
                    }
                    if (state.value.permission != null && now - lastTraffic.get() > 12000) {
                        timeout.set("无线主机未响应")
                        socket.close()
                        break
                    }
                    if (state.value.permission == null || now < nextPing) continue
                    nextPing = now + 2000
                    if (pendingPing.get()?.let { now - it.second < 4000 } == true) continue
                    val token = ++sequence
                    pendingPing.set(token to now)
                    outgoing.send(Packet(PacketKind.PING, ByteBuffer.allocate(8).putLong(token).array()))
                }
            }
            var identified = false
            var receivedFrames = 0
            var receivedWindow = 0L
            try {
                while (isActive) {
                    val packet = Packet.read(input)
                    val now = SystemClock.elapsedRealtime()
                    lastTraffic.set(now)
                    if (!identified) {
                        val peer = Hello.decode(packet, "transmitter")
                        mutableState.update { it.copy(peer = peer) }
                        identified = true
                        continue
                    }
                    if (packet.kind == PacketKind.PERMISSION) {
                        val permission = Permission.decode(packet.payload)
                        mutableState.update { it.copy(permission = permission) }
                        Log.i(NETWORK_LOG, "permission:${permission.wire}")
                        continue
                    }
                    if (state.value.permission == null) continue
                    when (packet.kind) {
                        PacketKind.SNAPSHOT -> Snapshot.decode(packet.payload)?.let { snapshot ->
                            mutableState.update { it.copy(snapshot = snapshot) }
                        }
                        PacketKind.JPEG -> {
                            if (packet.payload.size >= 2 && packet.payload[0] == 0xff.toByte() &&
                                packet.payload[1] == 0xd8.toByte()) {
                                decoder.offer(packet.payload)
                                val time = SystemClock.elapsedRealtimeNanos()
                                if (receivedFrames == 0) receivedWindow = time
                                receivedFrames++
                                if (receivedFrames == 121) {
                                    val fps = 120_000_000_000.0 / (time - receivedWindow).coerceAtLeast(1)
                                    Log.i(NETWORK_LOG, String.format(Locale.US, "jpeg:received=121 averageFps=%.2f", fps))
                                    receivedFrames = 1
                                    receivedWindow = time
                                }
                            }
                        }
                        PacketKind.PING -> outgoing.send(Packet(PacketKind.PONG, packet.payload))
                        PacketKind.PONG -> {
                            val pending = pendingPing.get()
                            if (pending != null && pending.first == ByteBuffer.wrap(packet.payload).long &&
                                pendingPing.compareAndSet(pending, null)) {
                                mutableState.update { it.copy(rtt = (now - pending.second).toDouble()) }
                            }
                        }
                        else -> Unit
                    }
                }
            } catch (e: IOException) {
                throw timeout.get()?.let { IOException(it, e) } ?: e
            } finally {
                heartbeat.cancel()
                writer.cancel()
            }
        } finally {
            runCatching { socket.close() }
            Log.i(NETWORK_LOG, "socket:stop")
        }
    }

    override fun close() {
        job.cancel()
        synchronized(lock) {
            closed = true
            runCatching { socket?.close() }
        }
    }
}

