package com.seven.gh7tether.android

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.DataInputStream
import java.io.IOException

class StageA2Test {
    private fun resource(path: String): ByteArray =
        checkNotNull(javaClass.getResourceAsStream(path)).use { it.readBytes() }

    @Test fun ptpCommandHeaderAndDataStageAreLittleEndian() {
        val command = PtpContainer(PtpKind.COMMAND, 0x9412, 0x00112233, le(4).putInt(0x0d000010).array())
        assertArrayEquals(byteArrayOf(16, 0, 0, 0, 1, 0, 0x12, 0x94.toByte(), 0x33, 0x22, 0x11, 0, 0x10, 0, 0, 0x0d),
            command.encode())
        val input = DataInputStream(ByteArrayInputStream(command.encode()))
        val decoded = PtpContainer.read(input::readFully)
        assertEquals(command.kind, decoded.kind)
        assertEquals(command.code, decoded.code)
        assertEquals(command.transaction, decoded.transaction)
        assertArrayEquals(command.payload, decoded.payload)
    }

    @Test fun ptpRejectsMalformedLengthAndUnexpectedResponseId() {
        val oversized = le(12).putInt(PTP_MAX_DATA + 13).putShort(2).putShort(0x1001).putInt(1).array()
        assertThrows(IOException::class.java) {
            PtpContainer.read(DataInputStream(ByteArrayInputStream(oversized))::readFully)
        }
        val pipe = CameraPipe(wrongId = true)
        assertThrows(IOException::class.java) { PtpSession(pipe).use { it.begin() } }
        assertTrue(pipe.closed)
    }

    @Test fun ptpExitsInOrderAndReopensWithNewTransactionSequence() {
        repeat(2) {
            val pipe = CameraPipe()
            PtpSession(pipe).use { session ->
                assertEquals("DC-GH7", session.begin().model)
                session.startPreview()
                session.exchange(PtpRecipe.frame)
            }
            assertEquals(listOf(0x1002, 0x1001, 0x1004, 0x9102, 0x9412, 0x9705, 0x9412, 0x9705, 0x9706,
                0x9412, 0x9705, 0x9103, 0x1003),
                pipe.commands.map { it.code })
            assertEquals(pipe.commands.indices.map(Int::toLong), pipe.commands.map { it.transaction })
            assertEquals(0x0d000011L, pipe.commands[pipe.commands.lastIndex - 3].payload.u32(0))
            assertTrue(pipe.closed)
        }
    }

    @Test fun ptpAttemptsRemainingCleanupAfterCameraRejectsStop() {
        val pipe = CameraPipe(refuseStop = true)
        PtpSession(pipe).use { it.begin(); it.startPreview() }
        assertEquals(listOf(0x9412, 0x9705, 0x9103, 0x1003), pipe.commands.takeLast(4).map { it.code })
        assertTrue(pipe.closed)
    }

    @Test fun ptpValidatesModelPriorToVendorCommand() {
        val pipe = CameraPipe(camera = "DC-XXX")
        assertThrows(IOException::class.java) { PtpSession(pipe).use { it.begin() } }
        assertEquals(listOf(0x1002, 0x1001, 0x1003), pipe.commands.map { it.code })
    }

    @Test fun recipesAllowOnlyKnownOperationsAndValidSelectors() {
        val pipe = CameraPipe()
        PtpSession(pipe).use { session ->
            session.begin()
            val before = pipe.commands.size
            for (op in listOf(4107, 37901, 37894)) {
                assertThrows(IllegalArgumentException::class.java) { session.exchange(PtpRecipe(op)) }
            }
            for (selector in listOf(117440545L, 117440546L)) {
                assertThrows(IllegalArgumentException::class.java) { session.exchange(PtpRecipe.read(0x940c, selector)) }
            }
            assertEquals(before, pipe.commands.size)
        }
        assertFalse(PtpRecipe.read(0x940c, 0x07000012, 2).allowed())
        assertFalse(PtpRecipe.setting(0x9416, 0x09000023, le(4).putShort(1000).putShort(0).array()).allowed())
        assertFalse(PtpRecipe.setting(0x9403, Parameter.ISO.id, byteArrayOf(1)).allowed())
        assertTrue(PtpRecipe.control(Command.TouchAF(999, 0))!!.allowed())
        assertTrue(PtpRecipe.control(Command.Write(Parameter.ISO, UINT_MAX))!!.allowed())
    }

    @Test fun alreadyOpenIsAcceptedOnlyAtOpenStagesAndPreflightIsOptional() {
        val pipe = CameraPipe(respond = { command, count ->
            when (command.code) {
                0x1002, 0x9102, 0x9706 -> 0x201e
                0x1004 -> 0x2005
                0x9412, 0x9705 -> if (count <= 6) 0x2019 else 0x2001
                else -> 0x2001
            }
        })
        val trace = mutableListOf<String>()
        PtpSession(pipe, trace::add).use {
            assertEquals("DC-GH7", it.begin().model)
            it.startPreview()
            assertEquals(0x201e, assertThrows(PtpResponseError::class.java) { it.exchange(PtpRecipe.frame) }.code)
        }
        assertTrue(trace.any { it.startsWith("open: response=0x201E") })
        assertTrue(trace.any { it.startsWith("vendorOpen: response=0x201E") })
        assertTrue(trace.any { it.startsWith("monitorOn: response=0x2001") })
    }

    @Test fun bulkChunksOutAndInAtSixteenKiBAndSkipsZlpsBetweenContainers() {
        val bytes = ByteArray(40_000) { (it % 251).toByte() }
        val sent = java.io.ByteArrayOutputStream()
        val outSizes = mutableListOf<Int>()
        val inSizes = mutableListOf<Int>()
        val chunks = ArrayDeque(listOf(bytes.copyOfRange(0, 16_384), byteArrayOf(),
            bytes.copyOfRange(16_384, 32_768), byteArrayOf(), bytes.copyOfRange(32_768, bytes.size)))
        ChunkedPtpPipe(receive = { dest, offset, length, _ ->
            inSizes.add(length)
            chunks.removeFirst().also { it.copyInto(dest, offset) }.size
        }, send = { data, offset, length, _ ->
            outSizes.add(length)
            sent.write(data, offset, length)
            length
        }, release = {}).use { pipe ->
            pipe.write(bytes)
            val head = ByteArray(12).also(pipe::readFully)
            val body = ByteArray(bytes.size - head.size).also(pipe::readFully)
            assertArrayEquals(bytes, head + body)
        }
        assertEquals(listOf(16_384, 16_384, 7_232), outSizes)
        assertEquals(List(5) { 16_384 }, inSizes)
        assertArrayEquals(bytes, sent.toByteArray())
    }

    @Test fun bulkLimitsRepeatedZlpsAndPreservesNegativeErrorAndStage() {
        var reads = 0
        var code = 0
        ChunkedPtpPipe(receive = { _, _, _, _ -> ++reads; code }, send = { _, _, size, _ -> size },
            release = {}).use { pipe ->
            pipe.stage("frame opcode=0x9706 tid=13")
            val zlp = assertThrows(IOException::class.java) { pipe.readFully(ByteArray(12)) }
            assertEquals(8, reads)
            assertTrue(zlp.message!!.contains("ZLP ×8"))
            code = -1
            val failed = assertThrows(IOException::class.java) { pipe.readFully(ByteArray(12)) }
            assertTrue(failed.message!!.contains("tid=13：Bulk IN 返回 -1"))
        }
    }

    @Test fun bulkRetriesOnlyTheInitialOpenWriteAfterEndpointRecovery() {
        var writes = 0
        var clears = 0
        ChunkedPtpPipe(receive = { _, _, _, _ -> -1 },
            send = { _, _, size, _ -> if (++writes == 1 || writes > 2) -1 else size },
            release = {}, recoverFirstOpen = { ++clears }).use { pipe ->
            pipe.stage("open opcode=0x1002 tid=0")
            pipe.write(ByteArray(16))
            pipe.stage("deviceInfo opcode=0x1001 tid=1")
            assertThrows(IOException::class.java) { pipe.write(ByteArray(12)) }
        }
        assertEquals(3, writes)
        assertEquals(1, clears)
    }

    @Test fun recordedPtpDeviceInfoAndCapabilityAreParsed() {
        val identity = cameraIdentity(resource("/ptp/device_info.bin"))
        assertEquals("DC-G9M2", identity.model)
        assertTrue(identity.firmware.isNotBlank())
        val raw = resource("/ptp/cap_iso.bin")
        val declared = raw.copyOf(28 + raw.u32(24).toInt())
        assertThrows(IllegalArgumentException::class.java) { capabilityTable(raw, 0x02000020, mapOf(Parameter.ISO.id to 4)) }
        val capability = capabilityTable(declared, 0x02000020, mapOf(Parameter.ISO.id to 4)).getValue(Parameter.ISO.id)
        assertTrue(capability.choices.size > 8)
        assertTrue(capability.choices.contains(640L))
    }

    @Test fun ptpPreviewUsesDeclaredBoundsAndAudioMetadata() {
        val jpeg = byteArrayOf(0xff.toByte(), 0xd8.toByte(), 79, 81, 0xff.toByte(), 0xd9.toByte())
        fun tlv(tag: Int, payload: ByteArray) = le(8 + payload.size).putInt(tag).putInt(payload.size).put(payload).array()
        val bytes = tlv(0x17000001, le(8).putInt(0).putInt(48).array()) +
            tlv(0x17000002, le(8).putInt(0).putInt(jpeg.size + 12).array()) +
            tlv(0x17000006, le(8).putShort(19).putShort(17).putShort(23).putShort(22).array()) + jpeg
        val preview = requireNotNull(cameraJpeg(bytes))
        assertArrayEquals(jpeg, preview.jpeg)
        assertEquals(AudioLevel(18, 16, 22, 21), preview.audio)
        assertNull(cameraJpeg(bytes.copyOf(bytes.size - 1)))
    }

    @Test fun reverseWirelessHandshakeGrantsAndRevokesMasterAgainstSwiftFixture() {
        val swift = JSONObject(resource("/swift-wire.json").decodeToString())
        val input = TransmitterInput()
        assertNull(input.grant(Permission.MASTER))
        val grant = input.identify(Packet.json(PacketKind.HELLO, swift.getJSONObject("helloRx")))
        assertEquals(Permission.MONITOR, Permission.decode(grant.payload))
        assertEquals("PMW110", input.hello?.name)
        val commands = swift.getJSONArray("commands")
        for (i in 0 until commands.length()) assertNull(input.command(Packet.json(PacketKind.COMMAND, commands.getJSONObject(i))))
        assertEquals(Permission.MASTER, Permission.decode(requireNotNull(input.grant(Permission.MASTER)).payload))
        for (i in 0 until commands.length()) {
            val packet = Packet.json(PacketKind.COMMAND, commands.getJSONObject(i))
            val decoded = requireNotNull(input.command(packet))
            assertEquals(decoded, decodeCommand(decoded.packet()))
        }
        val invalid = Packet(PacketKind.COMMAND, """{"touchAF":{"x":-1,"y":50}}""".encodeToByteArray())
        assertNull(input.command(invalid))
        assertEquals(Permission.MONITOR, Permission.decode(requireNotNull(input.grant(Permission.MONITOR)).payload))
        assertNull(input.command(Command.Record(true).packet()))
    }

    @Test fun reverseSnapshotMatchesSwiftUnsignedDictionaryAndDate() {
        val swift = JSONObject(resource("/swift-wire.json").decodeToString()).getJSONObject("snapshot")
        val expected = requireNotNull(Snapshot.decode(swift.toString().encodeToByteArray()))
        val packet = expected.wirePacket()
        assertTrue(PacketKind.SNAPSHOT.accepts(packet.payload.size))
        assertEquals(expected, Snapshot.decode(packet.payload))
        val json = JSONObject(packet.payload.decodeToString())
        assertEquals(expected.recordingStartMillis!!.minus(978307200000L) / 1000.0, json.getDouble("recordingStart"), 0.0)
        val iso = json.getJSONArray("capabilities")
        assertEquals(expected.capabilities.size * 2, iso.length())
    }

    @Test fun coldAndOfflineModesNeverAuthorizeDiscoveryOrUsbEnumeration() {
        for (offline in listOf(false, true)) for (fg in listOf(false, true)) for (stream in listOf(false, true)) {
            assertFalse(canExploreConnections(false, offline, fg, stream))
        }
        assertFalse(canExploreConnections(true, true, true, false))
        assertFalse(canExploreConnections(true, false, false, false))
        assertFalse(canExploreConnections(true, false, true, true))
        assertTrue(canExploreConnections(true, false, true, false))
    }

    @Test fun genieReachesRectAndBendsTowardsMenuOutletMidflight() {
        val rect = Rect(100f, 70f, 660f, 430f)
        val outlet = Offset(790f, 535f)
        val settled = genieSection(rect.right, 1f, outlet, rect)
        assertEquals(GenieSection(100f, 660f, 70f, 430f), settled)
        val closed = genieSection(outlet.x, 0f, outlet, rect)
        assertEquals(10f, closed.right - closed.left, 0.01f)
        val near = genieSection(300f, GENIE_MIDFLIGHT, outlet, rect)
        val end = genieSection(790f, GENIE_MIDFLIGHT, outlet, rect)
        assertTrue(near.bottom - near.top > end.bottom - end.top)
        assertTrue((near.bottom + near.top) < (end.bottom + end.top))
        assertEquals(480, GENIE_OPEN_MS)
        assertEquals(420, GENIE_CLOSE_MS)
    }

    @Test fun springAndBarrelMotionUseReferenceParameters() {
        assertEquals(.81f, HeroSpring.dampingRatio, 0.0f)
        assertEquals(170f, HeroSpring.stiffness, 0.0f)
        assertEquals(3.8f, BOOT_SECONDS, 0.0f)
        assertEquals(.18f, BOOT_SKIP_SECONDS, 0.0f)
        assertEquals(4f, dialGlide(4f, 5f, 0f), 0.0f)
        assertEquals(9f, dialGlide(4f, 5f, 1f), .03f)
        assertEquals(4f, elasticDial(4f, 6f), 0.0f)
        assertTrue(elasticDial(-4f, 6f) in -.66f..0f)
        assertTrue(elasticDial(12f, 6f) in 6f..6.66f)
    }

    private class CameraPipe(private val wrongId: Boolean = false, private val refuseStop: Boolean = false,
                             private val camera: String = "DC-GH7",
                             private val respond: (PtpContainer, Int) -> Int = { _, _ -> 0x2001 }) : PtpPipe {
        val commands = mutableListOf<PtpContainer>()
        var closed = false
        private var reader = DataInputStream(ByteArrayInputStream(byteArrayOf()))

        override fun write(bytes: ByteArray) {
            val request = PtpContainer.read(DataInputStream(ByteArrayInputStream(bytes))::readFully)
            if (request.kind != PtpKind.COMMAND) return
            commands += request
            val id = request.transaction + if (wrongId) 1 else 0
            val info = if (request.code == 0x1001) {
                val payload = le(120).apply {
                    putLong(0); put(0); putShort(0)
                    repeat(5) { putInt(0) }
                    fun ptp(text: String) { put((text.length + 1).toByte()); put(text.toByteArray(Charsets.UTF_16LE)); putShort(0) }
                    ptp("Panasonic")
                    ptp(camera)
                    ptp("1.8")
                }
                PtpContainer(PtpKind.DATA, request.code, id, payload.array().copyOf(payload.position())).encode()
            } else byteArrayOf()
            val reject = refuseStop && request.code == 0x9412 && request.payload.u32(0) == 0x0d000011L && commands.size > 5
            reader = DataInputStream(ByteArrayInputStream(info +
                PtpContainer(PtpKind.RESPONSE, if (reject) 0x2019 else respond(request, commands.size), id, byteArrayOf()).encode()))
        }

        override fun readFully(bytes: ByteArray) = reader.readFully(bytes)
        override fun close() { closed = true }
    }
}
