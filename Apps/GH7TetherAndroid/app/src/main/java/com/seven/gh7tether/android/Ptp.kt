package com.seven.gh7tether.android

import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder

private const val HEADER = 12
internal const val PTP_MAX_DATA = 1_048_576

internal fun ByteArray.u16(at: Int): Int {
    require(at in 0..size - 2)
    return (this[at].toInt() and 255) or ((this[at + 1].toInt() and 255) shl 8)
}
internal fun ByteArray.u32(at: Int): Long = u16(at).toLong() or (u16(at + 2).toLong() shl 16)
internal fun le(size: Int) = ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN)
private fun word(value: Int) = le(2).putShort(value.toShort()).array()
private fun dword(value: Long) = le(4).putInt(value.toInt()).array()

internal enum class PtpKind(val wire: Int) { COMMAND(1), DATA(2), RESPONSE(3) }

internal data class PtpContainer(val kind: PtpKind, val code: Int, val transaction: Long, val payload: ByteArray) {
    fun encode(): ByteArray {
        require(code in 0..65535 && transaction in 0..UINT_MAX && validLength(kind, payload.size))
        return le(HEADER + payload.size).putInt(HEADER + payload.size).putShort(kind.wire.toShort())
            .putShort(code.toShort()).putInt(transaction.toInt()).put(payload).array()
    }

    companion object {
        private fun validLength(kind: PtpKind, length: Int) = if (kind == PtpKind.DATA)
            length in 0..PTP_MAX_DATA else length in 0..20 && length % 4 == 0

        fun read(readFully: (ByteArray) -> Unit): PtpContainer {
            val header = ByteArray(HEADER).also(readFully)
            val length = header.u32(0) - HEADER
            val kind = PtpKind.entries.firstOrNull { it.wire == header.u16(4) }
            if (kind == null || length !in 0..PTP_MAX_DATA.toLong() || !validLength(kind, length.toInt())) {
                throw IOException("PTP 容器长度或类型无效")
            }
            return PtpContainer(kind, header.u16(6), header.u32(8), ByteArray(length.toInt()).also(readFully))
        }
    }
}

internal class PtpResponseError(val code: Int, stage: String = "PTP") :
    IOException("%s：相机返回 0x%04X".format(stage, code))

internal interface PtpPipe : AutoCloseable {
    fun stage(label: String) = Unit
    fun write(bytes: ByteArray)
    fun readFully(bytes: ByteArray)
}

internal const val PTP_BULK_BLOCK = 16 * 1024

/** A short packet ends a USB transfer, while the PTP container may span several transfers. */
internal class ChunkedPtpPipe(
    private val receive: (ByteArray, Int, Int, Int) -> Int,
    private val send: (ByteArray, Int, Int, Int) -> Int,
    private val release: () -> Unit,
    private val clockNanos: () -> Long = System::nanoTime,
    private val recoverFirstOpen: (() -> Unit)? = null
) : PtpPipe {
    private val buffer = ByteArray(PTP_BULK_BLOCK)
    private var position = 0
    private var received = 0
    private var cleanup = false
    private var context = "endpoint"
    private var openRecoveryUsed = false

    override fun stage(label: String) { context = label }
    fun startCleanup() { cleanup = true }
    private fun timeout() = when {
        cleanup -> 550
        context.startsWith("open ") -> 5000
        else -> 2500
    }

    override fun write(bytes: ByteArray) {
        var at = 0
        while (at < bytes.size) {
            val requested = minOf(PTP_BULK_BLOCK, bytes.size - at)
            val sent = send(bytes, at, requested, timeout())
            if (sent < 0 && at == 0 && context.startsWith("open ") && !openRecoveryUsed && recoverFirstOpen != null) {
                openRecoveryUsed = true
                recoverFirstOpen.invoke()
                continue
            }
            if (sent !in 1..requested) throw error("OUT", sent, at, requested)
            at += sent
        }
    }

    override fun readFully(bytes: ByteArray) {
        var at = 0
        var emptyPackets = 0
        var emptyDeadline = 0L
        while (at < bytes.size) {
            if (position == received) {
                val next = receive(buffer, 0, buffer.size, timeout())
                if (next == 0) {
                    val now = clockNanos()
                    if (++emptyPackets == 1) emptyDeadline = now + timeout() * 1_000_000L
                    if (emptyPackets >= 8 || now >= emptyDeadline) {
                        throw error("IN", 0, at, buffer.size, " · ZLP ×$emptyPackets")
                    }
                    continue
                }
                if (next !in 1..buffer.size) throw error("IN", next, at, buffer.size)
                emptyPackets = 0
                position = 0
                received = next
            }
            val size = minOf(received - position, bytes.size - at)
            buffer.copyInto(bytes, at, position, position + size)
            position += size
            at += size
        }
    }

    private fun error(direction: String, result: Int, offset: Int, requested: Int, detail: String = "") =
        IOException("$context：Bulk $direction 返回 $result（偏移 $offset，申请 $requested B）$detail")

    override fun close() = release()
}

/** All wire traffic passes through this allowlist, including the session lifecycle. */
internal data class PtpRecipe(val code: Int, val args: List<Long> = emptyList(), val data: ByteArray? = null) {
    fun allowed(): Boolean {
        val tag = args.firstOrNull()
        fun plain(vararg expected: Long) = data == null && args == expected.toList()
        fun tlvSize(size: Int): Boolean {
            val value = data ?: return false
            return args.size == 1 && value.size == 8 + size && value.u32(0) == tag && value.u32(4) == size.toLong()
        }
        return when (code) {
            0x1001, 0x1003, 0x1004, 0x9103, 0x9706 -> plain()
            0x1002 -> plain(1)
            0x9102 -> plain(0x00010001)
            0x9705 -> plain(0x800500f0) || plain(0x800500f1)
            0x9412 -> plain(0x0d000010) || plain(0x0d000011)
            0x9402 -> data == null && args.size == 1 && tag in groups
            0x9107, 0x9108 -> args.size == 3 && data == null && args.drop(1) == listOf(0L, 0L) &&
                (tag in groups || tag == 0x06000010L || tag == 0x06000030L)
            0x9408 -> plain(0x06000010) || plain(0x06000030)
            0x9414 -> data == null && args.size == 1 &&
                tag in setOf(0x12000010L, 0x12010040L, 0x16000010L, 0x0d800011L, 0x0d800012L)
            0x9415 -> tag == 0x0d800011L && tlvSize(8)
            0x9403 -> Parameter.entries.firstOrNull { it.id == tag }?.let { tlvSize(if (it.wide) 4 else 2) } == true
            0x9409 -> when (tag) {
                0x06000013L, 0x06000014L -> tlvSize(2)
                0x06000031L -> tlvSize(4)
                else -> false
            }
            0x9416 -> when (tag) {
                0x09000021L, 0x09000022L, 0x030000a4L -> tlvSize(0)
                0x09000023L, 0x09000024L, 0x030000a1L -> tlvSize(4) &&
                    data!!.u16(8) <= 999 && data.u16(10) <= 999
                0x03000026L -> tlvSize(6) && data!!.u16(8) <= 999 && data.u16(10) <= 999 && data.u16(12) == 0
                0x03010011L -> tlvSize(2) && data!!.u16(8) <= 4
                else -> false
            }
            0x9404 -> plain(0x03000011)
            0x9405 -> plain(0x03000024)
            0x940c -> plain(0x07000011) || plain(0x07000012, 1)
            else -> false
        }
    }

    companion object {
        val groups = setOf(0x02000020L, 0x02000030L, 0x02000040L, 0x02000050L)
        val open = PtpRecipe(0x1002, listOf(1))
        val deviceInfo = PtpRecipe(0x1001)
        val storageIds = PtpRecipe(0x1004)
        val vendorOpen = PtpRecipe(0x9102, listOf(0x00010001))
        val stopView = PtpRecipe(0x9412, listOf(0x0d000011))
        val monitorOff = PtpRecipe(0x9705, listOf(0x800500f1))
        val monitorOn = PtpRecipe(0x9705, listOf(0x800500f0))
        val vendorClose = PtpRecipe(0x9103)
        val close = PtpRecipe(0x1003)
        val startView = PtpRecipe(0x9412, listOf(0x0d000010))
        val frame = PtpRecipe(0x9706)
        val shutdown = listOf("stopView" to stopView, "monitorOff" to monitorOff,
            "vendorClose" to vendorClose, "closeSession" to close)
        fun read(op: Int, vararg args: Long) = PtpRecipe(op, args.toList())
        fun setting(op: Int, tag: Long, data: ByteArray) = PtpRecipe(op, listOf(tag),
            le(8 + data.size).putInt(tag.toInt()).putInt(data.size).put(data).array())
        fun touchUp(command: Command.Touch) = setting(0x9416, 0x09000024, word(command.x) + word(command.y))
        val afEnd = setting(0x9416, 0x030000a4, byteArrayOf())
        fun afArea(command: Command.TouchAF) = setting(0x9416, 0x030000a1, word(command.x) + word(command.y))
        fun control(command: Command): PtpRecipe? = when (command) {
            Command.Refresh -> null
            is Command.Write -> setting(0x9403, command.parameter.id,
                if (command.parameter.wide) dword(command.value) else word(command.value.toInt()))
            is Command.Menu -> setting(0x9416, if (command.open) 0x09000021 else 0x09000022, byteArrayOf())
            is Command.Touch -> setting(0x9416, 0x09000023, word(command.x) + word(command.y))
            is Command.TouchAF -> setting(0x9416, 0x03000026, word(command.x) + word(command.y) + word(0))
            Command.AFOneshot -> read(0x9405, 0x03000024)
            is Command.Focus -> setting(0x9416, 0x03010011, word(command.drive))
            is Command.SetRecordingFormat -> setting(0x9409, 0x06000014, word(command.code))
            is Command.SetRecordingQuality -> setting(0x9409, 0x06000013, word(command.id))
            is Command.SetRecordingFrameRateFilter -> setting(0x9409, 0x06000031, dword(command.raw))
            is Command.Record -> if (command.active) read(0x940c, 0x07000011) else read(0x940c, 0x07000012, 1)
            Command.CapturePhoto -> read(0x9404, 0x03000011)
        }
    }
}

internal class PtpSession(
    private val pipe: PtpPipe,
    private val report: (String) -> Unit = {}
) : AutoCloseable {
    private var transaction = 0L
    private var opened = false
    private var vendorAttempted = false
    private var closed = false

    fun begin(): CameraIdentity {
        check(!opened && !closed)
        opened = true
        step("open", PtpRecipe.open, allowAlreadyOpen = true)
        val identity = try {
            cameraIdentity(step("deviceInfo", PtpRecipe.deviceInfo))
        } catch (malformed: IllegalArgumentException) {
            throw IOException("deviceInfo：PTP 身份数据格式无效", malformed)
        }
        if (identity.model.trim() != "DC-GH7") throw IOException("deviceInfo：USB 设备未通过 DC-GH7 身份校验")
        report("deviceInfo: verified model=DC-GH7 firmware=${identity.firmware}")
        optionalStep("storageIds", PtpRecipe.storageIds)
        vendorAttempted = true
        step("vendorOpen", PtpRecipe.vendorOpen, allowAlreadyOpen = true)
        optionalStep("preflight.stopView", PtpRecipe.stopView)
        optionalStep("preflight.monitorOff", PtpRecipe.monitorOff)
        return identity
    }

    fun startPreview() {
        step("startView", PtpRecipe.startView)
        optionalStep("monitorOn", PtpRecipe.monitorOn)
    }

    fun exchange(recipe: PtpRecipe): ByteArray = transact(
        recipe, if (recipe == PtpRecipe.frame) "frame" else "command"
    ).payload

    private fun step(label: String, recipe: PtpRecipe, allowAlreadyOpen: Boolean = false): ByteArray {
        val result = transact(recipe, label, allowAlreadyOpen)
        report("$label: response=0x%04X bytes=%d".format(result.code, result.payload.size))
        return result.payload
    }

    private fun optionalStep(label: String, recipe: PtpRecipe) {
        try { step(label, recipe) }
        catch (e: IOException) { report("$label: ${e.message}") }
    }

    private data class Exchange(val code: Int, val payload: ByteArray)

    private fun transact(recipe: PtpRecipe, label: String, allowAlreadyOpen: Boolean = false): Exchange {
        require(recipe.allowed())
        check(!closed && opened && transaction < UINT_MAX)
        val id = transaction++
        val stage = "$label opcode=0x%04X tid=%d".format(recipe.code, id)
        pipe.stage(stage)
        val args = le(recipe.args.size * 4).apply { recipe.args.forEach { putInt(it.toInt()) } }.array()
        pipe.write(PtpContainer(PtpKind.COMMAND, recipe.code, id, args).encode())
        recipe.data?.let { pipe.write(PtpContainer(PtpKind.DATA, recipe.code, id, it).encode()) }
        var reply = readContainer(stage)
        val payload = if (reply.kind == PtpKind.DATA) {
            if (reply.code != recipe.code || reply.transaction != id) {
                throw IOException("$stage：PTP 数据阶段不匹配（opcode=0x%04X tid=%d）".format(reply.code, reply.transaction))
            }
            reply.payload.also { reply = readContainer(stage) }
        } else byteArrayOf()
        if (reply.kind != PtpKind.RESPONSE || reply.transaction != id) {
            throw IOException("$stage：PTP 响应不匹配（type=${reply.kind} tid=${reply.transaction}）")
        }
        if (reply.code != 0x2001 && !(allowAlreadyOpen && reply.code == 0x201e)) {
            throw PtpResponseError(reply.code, stage)
        }
        return Exchange(reply.code, payload)
    }

    private fun readContainer(stage: String) = try {
        PtpContainer.read(pipe::readFully)
    } catch (e: IOException) {
        if (e.message?.startsWith(stage) == true) throw e
        throw IOException("$stage：${e.message}", e)
    }

    override fun close() {
        if (closed) return
        try {
            val steps = if (vendorAttempted) PtpRecipe.shutdown
                else if (opened) PtpRecipe.shutdown.takeLast(1)
                else emptyList()
            for ((label, recipe) in steps) optionalStep(label, recipe)
        } finally {
            closed = true
            pipe.close()
        }
    }
}

internal data class CameraIdentity(val model: String, val firmware: String)
internal fun cameraIdentity(bytes: ByteArray): CameraIdentity {
    var cursor = 8
    fun string(): String {
        require(cursor in bytes.indices)
        val units = bytes[cursor++].toInt() and 255
        if (units == 0) return ""
        val end = cursor + units * 2
        require(end <= bytes.size && bytes.u16(end - 2) == 0)
        return bytes.copyOfRange(cursor, end - 2).toString(Charsets.UTF_16LE).also { cursor = end }
    }
    string() // vendor extension description
    cursor += 2 // functional mode
    repeat(5) {
        val count = bytes.u32(cursor)
        cursor += 4
        require(count <= (bytes.size - cursor) / 2)
        cursor += count.toInt() * 2
    }
    string() // manufacturer
    return CameraIdentity(string(), string())
}
