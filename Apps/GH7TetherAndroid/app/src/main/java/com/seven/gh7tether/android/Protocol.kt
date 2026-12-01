package com.seven.gh7tether.android

import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.text.BreakIterator
import java.util.Locale

enum class PacketKind(val id: Int, val limit: Int) {
    HELLO(1, 4096), JPEG(2, 4 * 1024 * 1024), SNAPSHOT(3, 512 * 1024),
    COMMAND(4, 4096), PERMISSION(5, 32), PING(6, 8), PONG(7, 8);

    fun accepts(size: Int) = if (this == PING || this == PONG) size == 8 else size in 1..limit
}

data class Packet(val kind: PacketKind, val payload: ByteArray) {
    fun write(output: DataOutputStream) {
        require(kind.accepts(payload.size))
        output.writeInt(payload.size + 1)
        output.writeByte(kind.id)
        output.write(payload)
    }

    companion object {
        fun read(input: DataInputStream): Packet {
            val length = input.readInt()
            if (length !in 2..PacketKind.JPEG.limit + 1) throw IOException("无线帧长度无效")
            val id = input.readUnsignedByte()
            val kind = PacketKind.entries.getOrNull(id - 1) ?: throw IOException("无线帧类型无效")
            if (!kind.accepts(length - 1)) throw IOException("无线载荷超出限制")
            return Packet(kind, ByteArray(length - 1).also { input.readFully(it) })
        }

        fun json(kind: PacketKind, value: JSONObject) = Packet(kind, value.toString().encodeToByteArray())
    }
}

enum class Permission(val wire: String, val label: String) {
    MONITOR("monitor", "监看"), MASTER("master", "主控");

    companion object {
        fun decode(bytes: ByteArray): Permission {
            val json = JSONTokener(bytes.decodeToString())
            val value = json.nextValue()
            return entries.firstOrNull { it.wire == value && json.nextClean().code == 0 }
                ?: throw IOException("无线权限无效")
        }
    }
}

data class Hello(val role: String, val name: String, val kind: String, val cameraModel: String? = null,
                 val format: String? = null) {
    fun packet() = Packet.json(PacketKind.HELLO, JSONObject().put("version", 1).put("role", role)
        .put("name", name).put("kind", kind).put("cameraModel", cameraModel).put("format", format))

    companion object {
        fun receiver(model: String, tablet: Boolean) =
            Hello("receiver", prefix(model.trim().ifEmpty { "GH7 Tether" }, 63), if (tablet) "ipad" else "iphone")

        fun decode(packet: Packet, expectedRole: String): Hello {
            require(packet.kind == PacketKind.HELLO)
            val json = JSONObject(packet.payload.decodeToString())
            val name = json.getString("name")
            val kind = json.getString("kind")
            val camera = json.stringOrNull("cameraModel")
            val format = json.stringOrNull("format")
            require(json.getInt("version") == 1 && json.getString("role") == expectedRole)
            require(name.isNotBlank() && prefix(name, 63) == name && kind in setOf("mac", "iphone", "ipad"))
            require(camera == null || prefix(camera, 63) == camera)
            require(format == null || prefix(format, 160) == format)
            return Hello(expectedRole, name, kind, camera, format)
        }

        private fun prefix(value: String, count: Int): String {
            val iterator = BreakIterator.getCharacterInstance(Locale.ROOT).apply { setText(value) }
            repeat(count) { if (iterator.next() == BreakIterator.DONE) return value }
            return value.substring(0, iterator.current())
        }
    }
}

enum class Parameter(val id: Long, val title: String, val wide: Boolean = false) {
    ISO(0x02000021, "感光度", true), SPEED(0x02000031, "快门速度", true),
    ANGLE(0x02000034, "快门角度"), APERTURE(0x02000041, "光圈"),
    WB(0x02000051, "白平衡"), KELVIN(0x02000052, "白平衡色温");

    fun label(raw: Long): String = when (this) {
        ISO -> if (raw == UINT_MAX) "AUTO" else "$raw"
        SPEED -> if (raw == 0L || raw >= UINT_MAX - 1) "—" else {
            val value = decimal((raw and 0x7fff_ffff) / 1000.0, 3)
            if (raw and 0x8000_0000 == 0L) "1/$value" else "$value″"
        }
        ANGLE -> if (raw in 1..36000) String.format(Locale.US, if (raw % 10 == 0L) "%.1f°" else "%.2f°", raw / 100.0) else "—"
        APERTURE -> if (raw in 1..65533) String.format(Locale.US, "f/%.1f", raw / 10.0) else "—"
        KELVIN -> "${raw}K"
        WB -> wbLabels[raw] ?: String.format(Locale.US, "0x%04X", raw)
    }

    companion object {
        private val wbLabels = mapOf(
            0x0002L to "AWB", 0x8014L to "AWBc", 0x8015L to "AWBw", 0x0004L to "日光",
            0x8008L to "阴天", 0x800fL to "阴影", 0x0006L to "白炽灯", 0x800bL to "白平衡1",
            0x800cL to "白平衡2", 0x800dL to "白平衡3", 0x800eL to "白平衡4",
            0x8010L to "K1", 0x8011L to "K2", 0x8012L to "K3", 0x8013L to "K4"
        )
    }
}

const val UINT_MAX = 0xffff_ffffL
private fun decimal(value: Double, places: Int) = String.format(Locale.US, "%.${places}f", value)
    .trimEnd('0').trimEnd('.')

sealed class Command(private val key: String, private vararg val fields: Pair<String, Any>) {
    fun packet() = Packet.json(PacketKind.COMMAND, JSONObject().put(key, JSONObject(fields.toMap())))

    data object Refresh : Command("refresh")
    data class Write(val parameter: Parameter, val value: Long) :
        Command("write", "parameter" to parameter.id, "value" to value) {
        init { require(value in 0..if (parameter.wide) UINT_MAX else 65535L) }
    }
    data class Menu(val open: Boolean) : Command("menu", "_0" to open)
    data class Touch(val x: Int, val y: Int) : Command("touch", "x" to x, "y" to y) {
        init { require(x in 0..999 && y in 0..999) }
    }
    data class TouchAF(val x: Int, val y: Int) : Command("touchAF", "x" to x, "y" to y) {
        init { require(x in 0..999 && y in 0..999) }
    }
    data object AFOneshot : Command("afOneshot")
    data class Focus(val drive: Int) : Command("focus", "_0" to drive) {
        init { require(drive in 0..4) }
    }
    data class SetRecordingFormat(val code: Int) : Command("setRecordingFormat", "_0" to code) {
        init { require(code in 0..65535) }
    }
    data class SetRecordingQuality(val id: Int) : Command("setRecordingQuality", "_0" to id) {
        init { require(id in 0..65535) }
    }
    data class SetRecordingFrameRateFilter(val raw: Long) : Command("setRecordingFrameRateFilter", "_0" to raw) {
        init { require(raw in 0..UINT_MAX) }
    }
    data class Record(val active: Boolean) : Command("record", "_0" to active)
    data object CapturePhoto : Command("capturePhoto")
}

data class Capability(val current: Long, val choices: List<Long>)
data class CameraBody(val remainingRaw: Long?, val stateRaw: Int?, val elapsedRaw: Long?, val focusBar: Int?,
                      val batteryPercent: Int?)
data class AudioLevel(val leftLevel: Int, val rightLevel: Int, val leftPeak: Int, val rightPeak: Int) {
    init { require(listOf(leftLevel, rightLevel, leftPeak, rightPeak).all { it in 0..24 }) }
}
data class RecordingFormat(val width: Int, val height: Int, val fpsLabel: String, val resolutionBadge: String,
                           val aspectBadge: String, val bitrateMbps: Int?, val isHLG: Boolean, val summary: String) {
    val isRaw get() = summary.contains("ProRes RAW", ignoreCase = true)
}
data class Resolution(val width: Int, val height: Int, val unknownCode: Int?) {
    val label get() = unknownCode?.let { "像素码 $it" } ?: "$width×$height"
}
data class FormatEntry(val id: Int, val rateRaw: Long, val pixelsCode: Int, val compressionBits: Int,
                       val bitrateMbps: Int, val vfr: Boolean, val hlg: Boolean, val slowAndQuick: Boolean,
                       val cfexpress: Boolean, val sd: Boolean, val ssd: Boolean, val resolution: Resolution) {
    val codec get() = codecs[compressionBits] ?: String.format(Locale.US, "编码 0x%04X", compressionBits)
    val rate get() = rateLabel(rateRaw)
    companion object {
        private val codecs = mapOf(0x0010 to "4:2:0 8-bit LongGOP", 0x0110 to "4:2:0 10-bit LongGOP",
            0x1100 to "4:2:2 10-bit ALL-I", 0x1110 to "4:2:2 10-bit LongGOP", 0x1140 to "ProRes 422 HQ",
            0x1150 to "ProRes 422", 0x2220 to "ProRes RAW HQ", 0x2230 to "ProRes RAW")
    }
}
fun rateLabel(raw: Long): String {
    if (raw == UINT_MAX) return "不限"
    val fps = (raw and 0x7fff_ffff) / 100.0
    val number = if (fps % 1.0 == 0.0) fps.toInt().toString() else String.format(Locale.US, "%.2f", fps)
    return number + if (raw and 0x8000_0000 != 0L) "p" else "i"
}
fun formatLabel(code: Int) = when (code) {
    2 -> "MP4"
    3 -> "MOV"
    6 -> "Apple ProRes"
    7 -> "MP4 Lite"
    else -> "格式 $code"
}
data class FormatCatalog(val currentFormatCode: Int?, val currentQualityID: Int, val availableFormatCodes: List<Int>,
                         val allowedQualityIDs: List<Int>, val entries: List<FormatEntry>) {
    val current get() = entries.firstOrNull { it.id == currentQualityID }
}
data class FormatFilter(val currentFrameRateRaw: Long?, val allowedFrameRateRaws: List<Long>)

data class Snapshot(
    val model: String?, val firmware: String?, val fps: Double, val recordingFormat: RecordingFormat?,
    val recordingCatalog: FormatCatalog?, val recordingFilter: FormatFilter?, val switchingRecordingFormat: Boolean,
    val recordingFormatNotice: String?, val canChangeRecordingFormat: Boolean, val jpegBytes: Int?,
    val audioLevel: AudioLevel?, val parameters: Map<Long, Long>, val capabilities: Map<Long, Capability>,
    val body: CameraBody, val menu: Boolean, val recordingStartMillis: Long?, val videoShutterMode: Boolean,
    val error: String?
) {
    fun value(parameter: Parameter) = parameters[parameter.id] ?: capabilities[parameter.id]?.current
    val shutter get() = if (videoShutterMode || (value(Parameter.SPEED) == null &&
        capabilities[Parameter.SPEED.id]?.choices.isNullOrEmpty())) Parameter.ANGLE else Parameter.SPEED

    companion object {
        fun decode(bytes: ByteArray): Snapshot? {
            if (!PacketKind.SNAPSHOT.accepts(bytes.size)) return null
            return runCatching {
                val j = JSONObject(bytes.decodeToString())
                val body = j.getJSONObject("body")
                val battery = body.intOrNull("batteryPercent")
                val fps = j.getDouble("fps")
                require(fps in 0.0..120.0 && (battery == null || battery in 0..100))
                Snapshot(j.stringOrNull("model"), j.stringOrNull("firmware"), fps,
                    j.optJSONObject("recordingFormat")?.let {
                        RecordingFormat(it.getInt("width"), it.getInt("height"), it.getString("fpsLabel"),
                            it.getString("resolutionBadge"), it.getString("aspectBadge"), it.intOrNull("bitrateMbps"),
                            it.getBoolean("isHLG"), it.getString("summary"))
                    }, j.optJSONObject("recordingCatalog")?.let(::catalog),
                    j.optJSONObject("recordingFilter")?.let {
                        FormatFilter(it.uintOrNull("currentFrameRateRaw"), it.getJSONArray("allowedFrameRateRaws").uints())
                    }, j.getBoolean("switchingRecordingFormat"), j.stringOrNull("recordingFormatNotice"),
                    j.getBoolean("canChangeRecordingFormat"), j.intOrNull("jpegBytes"),
                    j.optJSONObject("audioLevel")?.let {
                        AudioLevel(it.getInt("leftLevel"), it.getInt("rightLevel"), it.getInt("leftPeak"), it.getInt("rightPeak"))
                    }, swiftMap(j.get("parameters"), ::uint),
                    swiftMap(j.get("capabilities")) { value ->
                        val cap = value as JSONObject
                        Capability(uint(cap.get("current")), cap.getJSONArray("choices").also {
                            require(it.length() <= 1024)
                        }.uints())
                    }, CameraBody(body.uintOrNull("remainingRaw"), body.u16OrNull("stateRaw"),
                        body.uintOrNull("elapsedRaw"), body.u16OrNull("focusBar"), battery), j.getBoolean("menu"),
                    if (j.isNull("recordingStart")) null else {
                        val seconds = j.getDouble("recordingStart")
                        require(seconds.isFinite())
                        ((seconds + 978307200.0) * 1000).toLong()
                    }, j.getBoolean("videoShutterMode"), j.stringOrNull("error"))
            }.getOrNull()
        }

        private fun catalog(j: JSONObject): FormatCatalog {
            val entries = j.getJSONArray("entries")
            require(entries.length() <= 512)
            return FormatCatalog(j.u16OrNull("currentFormatCode"), u16(j.get("currentQualityID")),
                j.getJSONArray("availableFormatCodes").u16s(), j.getJSONArray("allowedQualityIDs").u16s(),
                List(entries.length()) { index ->
                    val row = entries.getJSONObject(index)
                    val r = row.getJSONObject("resolution")
                    val res = Resolution(r.getInt("width"), r.getInt("height"), r.u16OrNull("unknownCode"))
                    val rate = uint(row.get("rateRaw"))
                    require(res.width in 0..8192 && res.height in 0..8192 && (rate and 0x7fff_ffff) in 1..120000)
                    FormatEntry(u16(row.get("id")), rate, u16(row.get("pixelsCode")), u16(row.get("compressionBits")),
                        row.getInt("bitrateMbps"), row.getBoolean("vfr"), row.getBoolean("hlg"),
                        row.getBoolean("slowAndQuick"), row.getBoolean("cfexpress"),
                        row.getBoolean("sd"), row.getBoolean("ssd"), res)
                })
        }
    }
}

private fun JSONObject.stringOrNull(key: String) = if (isNull(key)) null else getString(key)
private fun JSONObject.intOrNull(key: String) = if (isNull(key)) null else getInt(key)
private fun JSONObject.uintOrNull(key: String) = if (isNull(key)) null else uint(get(key))
private fun JSONObject.u16OrNull(key: String) = if (isNull(key)) null else u16(get(key))
private fun JSONArray.uints() = List(length()) { uint(get(it)) }
private fun JSONArray.u16s() = List(length()) { u16(get(it)) }
private fun uint(value: Any): Long {
    require(value is Number)
    val n = value.toLong()
    require(n in 0..UINT_MAX && value.toDouble() == n.toDouble())
    return n
}
private fun u16(value: Any) = uint(value).also { require(it <= 65535) }.toInt()

// Swift Codable emits [UInt32: Value] as alternating key/value elements.
private fun <T> swiftMap(value: Any, decode: (Any) -> T): Map<Long, T> = when (value) {
    is JSONArray -> {
        require(value.length() % 2 == 0)
        buildMap { for (i in 0 until value.length() step 2) put(uint(value.get(i)), decode(value.get(i + 1))) }
    }
    is JSONObject -> value.keys().asSequence().associate { uint(it.toLong()) to decode(value.get(it)) }
    else -> error("无线字典无效")
}
