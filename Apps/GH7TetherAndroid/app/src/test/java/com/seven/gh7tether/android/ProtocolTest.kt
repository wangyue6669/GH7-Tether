package com.seven.gh7tether.android

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.FilterInputStream
import java.io.IOException

class ProtocolTest {
    private val swift by lazy {
        JSONObject(checkNotNull(javaClass.getResourceAsStream("/swift-wire.json")).bufferedReader().use { it.readText() })
    }

    @Test fun packetHeaderMatchesSwiftIncludingBigEndianLength() {
        val expected = byteArrayOf(0, 0, 0, 4, 2, 0xff.toByte(), 0xd8.toByte(), 0x03)
        val frame = Packet(PacketKind.JPEG, expected.copyOfRange(5, 8))
        assertArrayEquals(expected, encode(frame))
        val decoded = Packet.read(DataInputStream(ByteArrayInputStream(expected)))
        assertEquals(frame.kind, decoded.kind)
        assertArrayEquals(frame.payload, decoded.payload)
        val larger = encode(Packet(PacketKind.JPEG, ByteArray(1024)))
        assertArrayEquals(byteArrayOf(0, 0, 4, 1, 2), larger.copyOf(5))
    }

    @Test fun fragmentedAndCoalescedFramesPreserveAllSevenTypes() {
        val packets = PacketKind.entries.map { Packet(it, if (it == PacketKind.PING || it == PacketKind.PONG)
            byteArrayOf(0, 0, 0, 0, 0, 0, 0, 31) else byteArrayOf(13, 15)) }
        val bytes = ByteArrayOutputStream()
        packets.forEach { it.write(DataOutputStream(bytes)) }
        val fragmented = object : FilterInputStream(ByteArrayInputStream(bytes.toByteArray())) {
            override fun read(b: ByteArray, off: Int, len: Int) = super.read(b, off, minOf(1, len))
        }
        val stream = DataInputStream(fragmented)
        for (packet in packets) {
            val decoded = Packet.read(stream)
            assertEquals(packet.kind, decoded.kind)
            assertArrayEquals(packet.payload, decoded.payload)
        }
        assertThrows(EOFException::class.java) { Packet.read(stream) }
    }

    @Test fun rejectsInvalidLengthsKindsAndTruncatedPayloads() {
        fun read(length: Int, kind: Int) = Packet.read(DataInputStream(ByteArrayInputStream(
            ByteArrayOutputStream().apply { DataOutputStream(this).apply { writeInt(length); writeByte(kind) } }
                .toByteArray())))
        for (length in listOf(0, 1, Int.MAX_VALUE, Int.MIN_VALUE, PacketKind.JPEG.limit + 2)) {
            assertThrows(IOException::class.java) { read(length, 2) }
        }
        assertThrows(IOException::class.java) { read(3, 0) }
        assertThrows(IOException::class.java) { read(3, 8) }
        assertThrows(EOFException::class.java) { read(3, 2) }
        assertThrows(IOException::class.java) { read(8, PacketKind.PING.id) }
        assertThrows(IOException::class.java) { read(10, PacketKind.PONG.id) }
        for (kind in PacketKind.entries) {
            assertTrue(kind.accepts(kind.limit))
            assertFalse(kind.accepts(0))
            assertFalse(kind.accepts(kind.limit + 1))
            assertThrows(IllegalArgumentException::class.java) { encode(Packet(kind, byteArrayOf())) }
            if (kind != PacketKind.JPEG) {
                val error = assertThrows(IOException::class.java) { read(kind.limit + 2, kind.id) }
                assertEquals("无线载荷超出限制", error.message)
            }
        }
    }

    @Test fun matchesAllTwelveSwiftCommands() {
        val commands = listOf(Command.Refresh, Command.Write(Parameter.ISO, UINT_MAX), Command.Menu(true),
            Command.Touch(0, 999), Command.TouchAF(555, 123), Command.AFOneshot, Command.Focus(4),
            Command.SetRecordingFormat(6), Command.SetRecordingQuality(140), Command.SetRecordingFrameRateFilter(UINT_MAX),
            Command.Record(false), Command.CapturePhoto)
        val golden = swift.getJSONArray("commands")
        assertEquals(12, commands.size)
        commands.forEachIndexed { i, command ->
            val packet = command.packet()
            assertEquals(PacketKind.COMMAND, packet.kind)
            val expect = golden.getJSONObject(i)
            val actual = JSONObject(packet.payload.decodeToString())
            assertEquals(expect.keys().asSequence().toList(), actual.keys().asSequence().toList())
            val tag = expect.keys().next()
            val expectedFields = expect.getJSONObject(tag)
            val actualFields = actual.getJSONObject(tag)
            assertEquals(expectedFields.keys().asSequence().toSet(), actualFields.keys().asSequence().toSet())
            expectedFields.keys().forEach { key -> assertEquals(expectedFields.get(key).toString(), actualFields.get(key).toString()) }
        }
    }

    @Test fun checksCommandArgumentBounds() {
        assertThrows(IllegalArgumentException::class.java) { Command.Write(Parameter.ISO, UINT_MAX + 1) }
        assertThrows(IllegalArgumentException::class.java) { Command.Write(Parameter.APERTURE, 65536) }
        assertThrows(IllegalArgumentException::class.java) { Command.Touch(-1, 0) }
        assertThrows(IllegalArgumentException::class.java) { Command.TouchAF(0, 1000) }
        assertThrows(IllegalArgumentException::class.java) { Command.Focus(5) }
        assertThrows(IllegalArgumentException::class.java) { Command.SetRecordingFormat(-1) }
        assertThrows(IllegalArgumentException::class.java) { Command.SetRecordingQuality(65536) }
        assertThrows(IllegalArgumentException::class.java) { Command.SetRecordingFrameRateFilter(-1) }
    }

    @Test fun helloAndPermissionsMatchSwift() {
        val receiver = Hello.receiver("PMW110", false)
        val expected = swift.getJSONObject("helloRx")
        val actual = JSONObject(receiver.packet().payload.decodeToString())
        assertEquals(expected.keys().asSequence().toSet(), actual.keys().asSequence().toSet())
        expected.keys().forEach { assertEquals(expected.get(it), actual.get(it)) }
        assertEquals("ipad", Hello.receiver("Tablet", true).kind)
        val transmitter = Hello.decode(Packet.json(PacketKind.HELLO, swift.getJSONObject("helloTx")), "transmitter")
        assertEquals("摄影棚 · GH7", transmitter.name)
        assertEquals("mac", transmitter.kind)
        assertEquals("DC-GH7", transmitter.cameraModel)
        assertEquals("4K · 29.97p", transmitter.format)
        assertThrows(IllegalArgumentException::class.java) { Hello.decode(receiver.packet(), "transmitter") }
        assertThrows(IllegalArgumentException::class.java) {
            Hello.decode(Packet.json(PacketKind.HELLO, JSONObject(actual.toString()).put("version", 2)), "receiver")
        }
        assertEquals(63, Hello.receiver("底".repeat(70), false).name.length)
        swift.getJSONArray("permissions").let { permissions ->
            assertEquals(Permission.MONITOR, Permission.decode(JSONObject.quote(permissions.getString(0)).encodeToByteArray()))
            assertEquals(Permission.MASTER, Permission.decode(JSONObject.quote(permissions.getString(1)).encodeToByteArray()))
        }
        assertThrows(IOException::class.java) { Permission.decode("\"admin\"".encodeToByteArray()) }
        assertThrows(IOException::class.java) { Permission.decode("\"master\" []".encodeToByteArray()) }
    }

    @Test fun readsFullSnapshotAndSwiftReferenceDate() {
        val snapshot = requireNotNull(snapshot())
        assertEquals("DC-GH7", snapshot.model)
        assertEquals("1.8", snapshot.firmware)
        assertEquals(30.0, snapshot.fps, 0.0)
        assertEquals("fixture", snapshot.error)
        assertEquals(172832, snapshot.jpegBytes)
        assertEquals(1795824000125L, snapshot.recordingStartMillis)
        assertTrue(snapshot.menu)
        assertTrue(snapshot.videoShutterMode)
        assertEquals(Parameter.ANGLE, snapshot.shutter)
        assertEquals(640L, snapshot.value(Parameter.ISO))
        assertEquals(18000L, snapshot.value(Parameter.ANGLE))
        assertEquals(5600L, snapshot.value(Parameter.KELVIN))
        assertEquals(UINT_MAX, snapshot.capabilities.getValue(Parameter.ISO.id).choices.first())
        assertEquals(CameraBody(4963, 3, 83, 42, 88), snapshot.body)
        assertEquals(AudioLevel(18, 16, 22, 21), snapshot.audioLevel)
        assertTrue(snapshot.canChangeRecordingFormat)
        assertFalse(snapshot.switchingRecordingFormat)
        assertEquals("格式已更新", snapshot.recordingFormatNotice)
        val format = requireNotNull(snapshot.recordingFormat)
        assertEquals("4K", format.resolutionBadge)
        assertEquals("16:9", format.aspectBadge)
        assertTrue(format.isHLG)
        assertEquals(200, format.bitrateMbps)
        val catalog = requireNotNull(snapshot.recordingCatalog)
        assertEquals(listOf(3, 2, 6, 7), catalog.availableFormatCodes)
        assertEquals(7, catalog.allowedQualityIDs.size)
        assertEquals("4:2:2 10-bit LongGOP", catalog.current?.codec)
        assertEquals(Resolution(3840, 2160, null), catalog.current?.resolution)
        assertEquals("29.97p", catalog.current?.rate)
        assertEquals(UINT_MAX, snapshot.recordingFilter?.allowedFrameRateRaws?.last())
    }

    @Test fun acceptsSparseSnapshotAndRejectsOutOfRangeInput() {
        val sparse = """{"fps":0,"switchingRecordingFormat":false,"canChangeRecordingFormat":false,
            "parameters":[],"capabilities":[],"body":{},"menu":false,"videoShutterMode":false}"""
        assertNull(Snapshot.decode(sparse.encodeToByteArray())?.recordingStartMillis)
        assertNotNull(Snapshot.decode(sparse.encodeToByteArray()))
        assertNull(snapshot { put("fps", 121) })
        assertNull(snapshot { getJSONObject("audioLevel").put("leftPeak", 25) })
        assertNull(snapshot { getJSONObject("body").put("batteryPercent", 101) })
        assertNull(snapshot { put("capabilities", JSONArray().put(4)) })
        assertNull(snapshot { getJSONObject("recordingCatalog").getJSONArray("entries").getJSONObject(0)
            .getJSONObject("resolution").put("width", 8193) })
        assertNull(Snapshot.decode(ByteArray(PacketKind.SNAPSHOT.limit + 1)))
    }

    @Test fun parsesManualAddressWithoutOpeningNetwork() {
        assertEquals(Route("192.168.5.53", 43025), Route.parse(" 192.168.5.53:43025 "))
        assertEquals(Route("fe80::1%wlan0", 42), Route.parse("[fe80::1%wlan0]:42"))
        listOf("192.168.1.256:4200", "192.168.5.5:0", "192.168.5.5:65536", "host:42", "fe80::1:42")
            .forEach { assertNull(Route.parse(it)) }
    }

    private fun snapshot(change: JSONObject.() -> Unit = {}): Snapshot? {
        val payload = JSONObject(swift.getJSONObject("snapshot").toString()).apply(change)
        return Snapshot.decode(payload.toString().encodeToByteArray())
    }

    private fun encode(packet: Packet) =
        ByteArrayOutputStream().apply { packet.write(DataOutputStream(this)) }.toByteArray()
}
