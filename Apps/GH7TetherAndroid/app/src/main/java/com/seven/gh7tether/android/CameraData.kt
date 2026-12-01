package com.seven.gh7tether.android

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs

internal fun ByteArray.tlvs(): Map<Long, ByteArray> = buildMap {
    var at = 0
    while (at < size) {
        require(size - at >= 8)
        val tag = u32(at)
        val length = u32(at + 4)
        at += 8
        require(length <= size - at && !containsKey(tag))
        val end = at + length.toInt()
        put(tag, copyOfRange(at, end))
        at = end
    }
}

internal data class CameraJpeg(val jpeg: ByteArray, val audio: AudioLevel?)
internal fun cameraJpeg(bytes: ByteArray): CameraJpeg? = runCatching {
    require(bytes.size in 1..PTP_MAX_DATA)
    var at = 0
    var jpegOffset: Int? = null
    var jpegLength: Int? = null
    var audio: AudioLevel? = null
    val seen = HashSet<Long>()
    while (bytes.size - at >= 8 && at < (jpegOffset ?: bytes.size)) {
        val tag = bytes.u32(at)
        if (tag !in 0x17000000L..0x17000006L) break
        require(seen.add(tag))
        val length = bytes.u32(at + 4)
        at += 8
        val limit = minOf(jpegOffset ?: bytes.size, bytes.size)
        require(length in 1..(limit - at).toLong())
        when (tag) {
            0x17000001L -> {
                require(length >= 8)
                jpegOffset = bytes.u32(at + 4).also { require(it in (at + length)..bytes.size.toLong()) }.toInt()
            }
            0x17000002L -> {
                require(length >= 8)
                jpegLength = bytes.u32(at + 4).also { require(it in 13..bytes.size.toLong() + 12) }.toInt() - 12
            }
            0x17000006L -> if (length >= 8) {
                fun level(index: Int) = (bytes.u16(at + index) - 1).coerceIn(0, 24)
                audio = AudioLevel(level(0), level(2), level(4), level(6))
            }
        }
        at += length.toInt()
    }
    val offset = checkNotNull(jpegOffset)
    val length = checkNotNull(jpegLength)
    require(offset >= at && length in 3..bytes.size - offset && bytes.u16(offset) == 0xd8ff)
    CameraJpeg(bytes.copyOfRange(offset, offset + length), audio)
}.getOrNull()

internal fun readExposure(data: ByteArray): Map<Long, Long> {
    val tlvs = data.tlvs()
    return Parameter.entries.mapNotNull { p ->
        tlvs[p.id]?.let { value ->
            require(value.size == if (p.wide) 4 else 2)
            p.id to if (p.wide) value.u32(0) else value.u16(0).toLong()
        }
    }.toMap()
}

internal fun parseBody(data: ByteArray, previous: CameraBody): CameraBody {
    val tlvs = data.tlvs()
    fun read16(tag: Long) = tlvs[tag]?.also { require(it.size == 2) }?.u16(0)
    fun read32(tag: Long) = tlvs[tag]?.also { require(it.size == 4) }?.u32(0)
    return CameraBody(read32(0x12000012) ?: previous.remainingRaw, read16(0x12000013) ?: previous.stateRaw,
        read32(0x12000014) ?: previous.elapsedRaw, read16(0x12010041) ?: previous.focusBar,
        previous.batteryPercent)
}

internal fun parseBattery(data: ByteArray): Int? = data.tlvs()[0x16000011]?.takeIf { it.size >= 8 }
    ?.let { it.u16(if (it.u16(2) == 0) 4 else 6) }?.takeIf { it <= 100 }

internal fun capabilityTable(bytes: ByteArray, rootTag: Long, widths: Map<Long, Int>): Map<Long, Capability> {
    data class Header(val tag: Long, val entries: Int, val end: Int)
    fun header(at: Int, limit: Int): Header {
        require(limit - at >= 28 && bytes.u32(at + 4) == 20L && bytes.u32(at + 8) == 20L &&
            bytes.u32(at + 16) == 0L)
        val length = bytes.u32(at + 24)
        val count = bytes.u32(at + 20)
        require(length <= limit - at - 28 && count <= length / 28)
        return Header(bytes.u32(at), count.toInt(), at + 28 + length.toInt())
    }
    require(bytes.size <= PTP_MAX_DATA)
    val root = header(0, bytes.size)
    require(root.tag == rootTag && root.end == bytes.size)
    val out = mutableMapOf<Long, Capability>()
    var at = 28
    repeat(root.entries) {
        val block = header(at, root.end)
        require(block.tag and 0xfffffff0 == rootTag)
        at += 28
        repeat(block.entries) {
            require(block.end - at >= 32)
            val length = bytes.u32(at + 4)
            require(length in 24..(block.end - at - 8).toLong())
            val end = at + 8 + length.toInt()
            val width = widths[block.tag]
            if (width != null && bytes.u32(at + 28) == 2L) {
                val start = at + 32
                require(end - start >= width + 4 && bytes.u32(at + 24) == if (width == 4) 6L else 4L)
                fun read(offset: Int) = if (width == 4) bytes.u32(offset) else bytes.u16(offset).toLong()
                val count = bytes.u32(start + width)
                val first = start + width + 4
                require(count <= 1024 && count * width == (end - first).toLong())
                val choices = List(count.toInt()) { read(first + it * width) }.distinct()
                val existing = out[block.tag]
                out[block.tag] = Capability(read(start),
                    if (existing != null) existing.choices.filter(choices.toSet()::contains) else choices)
            }
            at = end
        }
        require(at == block.end)
    }
    require(at == root.end)
    return out
}

private val pixelSizes = listOf(
    5952 to 3968,5376 to 3584,5888 to 3312,4096 to 2160,3840 to 2160,4992 to 3744,3328 to 2496,
    3840 to 2160,1920 to 1080,1280 to 720,800 to 480,640 to 480,320 to 240,4992 to 3744,5760 to 4320,
    5728 to 3024,4352 to 3264,4096 to 2160,3680 to 2760,3536 to 2656,5888 to 3312,4128 to 2176,
    5760 to 4320,5728 to 3024,4352 to 3264,5952 to 3136,3328 to 2496,4128 to 2176,5776 to 3056,
    3840 to 2560,6000 to 4000,5952 to 2512,4096 to 1728,8064 to 5376,8128 to 4288,7680 to 4320,
    7200 to 4800,4736 to 3552,5760 to 3040,3840 to 2880,4800 to 3600,8128 to 5418,8128 to 4302,
    7232 to 4820,4752 to 3568,5088 to 3392,4800 to 3600,6432 to 4288
)

internal fun recordingCatalog(data: ByteArray, capabilities: ByteArray?): FormatCatalog? {
    val records = data.tlvs()
    val quality = records[0x06000013]?.also { require(it.size == 2) }?.u16(0) ?: return null
    val code = records[0x06000014]?.also { require(it.size == 2) }?.u16(0)
    val table = records[0x0600001a] ?: return null
    val base = listOf(0, 90).firstOrNull { offset ->
        table.size >= offset + 6 && table.u16(offset) in 1..512 && table.u16(offset + 2) in 24..512 &&
            table.size == offset + 6 + table.u16(offset) * table.u16(offset + 2)
    } ?: error("录像详情表长度无效")
    val entries = List(table.u16(base)) { index ->
        val at = base + 6 + index * table.u16(base + 2)
        val rate = table.u32(at + 2)
        val pixels = table.u16(at + 6)
        require((rate and 0x7fff_ffff) in 1..120000)
        val resolution = pixelSizes.getOrNull(pixels)?.let { Resolution(it.first, it.second, null) }
            ?: Resolution(0, 0, pixels)
        FormatEntry(table.u16(at), rate, pixels, table.u16(at + 8), table.u16(at + 10),
            table.u16(at + 12) == 1, table.u16(at + 14) == 1, table.u16(at + 16) == 1,
            table.u16(at + 18) == 1, table.u16(at + 20) == 1, table.u16(at + 22) == 1, resolution)
    }
    val ids = entries.map(FormatEntry::id).toSet()
    require(ids.size == entries.size)
    val options = runCatching {
        capabilities?.let { capabilityTable(it, 0x06000010, mapOf(0x06000013L to 2, 0x06000014L to 2)) }
    }.getOrNull().orEmpty()
    return FormatCatalog(code, quality, options[0x06000014]?.choices.orEmpty().map(Long::toInt),
        options[0x06000013]?.choices.orEmpty().map(Long::toInt).filter(ids::contains), entries)
}

internal fun FormatEntry.displayFormat(): RecordingFormat? {
    val (w, h) = resolution
    if (w <= 0 || h <= 0) return null
    val badge = when (w) {
        5760 -> if (h == 4320) "5.8K" else "5.7K"
        4096 -> "C4K"
        else -> when {
            w >= 7600 -> "8K"
            w >= 5880 -> "6K"
            w >= 5700 -> "5.7K"
            w >= 4900 -> "5K"
            w >= 3800 -> "4K"
            else -> "${h}P"
        }
    }
    val aspect = listOf(16 to 9, 17 to 9, 3 to 2, 4 to 3, 12 to 5)
        .minBy { abs(w.toDouble() / h - it.first.toDouble() / it.second) }
        .let { "${it.first}:${it.second}" }
    val bitrate = bitrateMbps.takeIf { it in 1..65534 }
    return RecordingFormat(w, h, rate.dropLast(1), badge, aspect, bitrate, hlg,
        listOfNotNull(badge, rate, codec, bitrate?.let { "$it Mbps" }, "HLG".takeIf { hlg }).joinToString(" · "))
}

internal fun blankSnapshot(model: String? = null, firmware: String? = null) = Snapshot(model, firmware, 0.0,
    null, null, null, false, null, false, null, null, emptyMap(), emptyMap(),
    CameraBody(null, null, null, null, null), false, null, false, null)

// Swift Codable dictionaries keyed by UInt32 are flat arrays, and Dates are seconds from 2001.
internal fun Snapshot.wirePacket(): Packet {
    fun fields(vararg values: Pair<String, Any?>) = JSONObject().apply { values.forEach { (k, v) -> put(k, v) } }
    fun <T> flat(values: Map<Long, T>, value: (T) -> Any) = JSONArray().apply {
        values.forEach { (k, v) -> put(k); put(value(v)) }
    }
    val format = recordingFormat?.let {
        fields("width" to it.width, "height" to it.height, "fpsLabel" to it.fpsLabel, "resolutionBadge" to it.resolutionBadge,
            "aspectBadge" to it.aspectBadge, "bitrateMbps" to it.bitrateMbps, "isHLG" to it.isHLG, "summary" to it.summary)
    }
    val catalog = recordingCatalog?.let { c ->
        fields("currentFormatCode" to c.currentFormatCode, "currentQualityID" to c.currentQualityID,
            "availableFormatCodes" to JSONArray(c.availableFormatCodes), "allowedQualityIDs" to JSONArray(c.allowedQualityIDs),
            "entries" to JSONArray(c.entries.map { row ->
                fields("id" to row.id, "rateRaw" to row.rateRaw, "pixelsCode" to row.pixelsCode,
                    "compressionBits" to row.compressionBits, "bitrateMbps" to row.bitrateMbps, "vfr" to row.vfr,
                    "hlg" to row.hlg, "slowAndQuick" to row.slowAndQuick, "cfexpress" to row.cfexpress,
                    "sd" to row.sd, "ssd" to row.ssd, "resolution" to fields("width" to row.resolution.width,
                        "height" to row.resolution.height, "unknownCode" to row.resolution.unknownCode))
            }))
    }
    return Packet.json(PacketKind.SNAPSHOT, fields("model" to model, "firmware" to firmware, "fps" to fps,
        "recordingFormat" to format, "recordingCatalog" to catalog,
        "recordingFilter" to recordingFilter?.let { fields("currentFrameRateRaw" to it.currentFrameRateRaw,
            "allowedFrameRateRaws" to JSONArray(it.allowedFrameRateRaws)) },
        "switchingRecordingFormat" to switchingRecordingFormat, "recordingFormatNotice" to recordingFormatNotice,
        "canChangeRecordingFormat" to canChangeRecordingFormat, "jpegBytes" to jpegBytes,
        "audioLevel" to audioLevel?.let { fields("leftLevel" to it.leftLevel, "rightLevel" to it.rightLevel,
            "leftPeak" to it.leftPeak, "rightPeak" to it.rightPeak) },
        "parameters" to flat(parameters) { it }, "capabilities" to flat(capabilities) {
            fields("current" to it.current, "choices" to JSONArray(it.choices))
        }, "body" to fields("remainingRaw" to body.remainingRaw, "stateRaw" to body.stateRaw,
            "elapsedRaw" to body.elapsedRaw, "focusBar" to body.focusBar, "batteryPercent" to body.batteryPercent),
        "menu" to menu, "recordingStart" to recordingStartMillis?.let { (it - 978307200000L) / 1000.0 },
        "videoShutterMode" to videoShutterMode, "error" to error))
}
