package cl.gournet.kiosk

import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.util.ArrayDeque

class BciSerialProtocolTest {
    private val request = "{\"transactionType\":\"CONNTEST\"}"
    private val response = "{\"responseCode\":0}"
    private fun hex(s: String) = s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()

    @Test fun standardArcCheckVector() {
        assertEquals(0xbb3d, BciSerialProtocol.crc16("123456789".toByteArray()))
    }

    @Test fun supplierJsonEtxCoverageAndLittleEndian() {
        // Independent reference calculation of supplier Form1.cs: CRC 0x45d2.
        assertArrayEquals(hex("027b227472616e73616374696f6e54797065223a22434f4e4e54455354227d03d245"), BciSerialProtocol.frame(request))
    }

    @Test fun fragmentedUtf8AndAck() {
        val raw = "{\"responseCode\":0,\"message\":\"Conexión\"}"
        val parser = BciSerialProtocol.Parser()
        val events = (byteArrayOf(6) + BciSerialProtocol.frame(raw)).flatMap { parser.append(byteArrayOf(it)) }
        assertEquals(listOf(BciSerialProtocol.Event.Acknowledged, BciSerialProtocol.Event.Response(raw)), events)
    }

    @Test fun controlBytesInsideCrcAreData() {
        // Supplier's CRC-STX / CRC-ETX bug cases, with diagnostic fixtures.
        for ((metadata, crc) in listOf(8 to 0x02f3, 1068 to 0x5003, 40 to 0x8f06, 89 to 0x1215)) {
            val raw = "{\"responseCode\":0,\"metadata\":\"$metadata\"}"
            val frame = BciSerialProtocol.frame(raw)
            assertEquals(crc and 0xff, frame[frame.size - 2].toInt() and 0xff)
            assertEquals(crc ushr 8, frame.last().toInt() and 0xff)
            assertEquals(listOf(BciSerialProtocol.Event.Response(raw)), BciSerialProtocol.Parser().append(frame))
        }
    }

    @Test fun corruptCrcIsNotAResponse() {
        val frame = BciSerialProtocol.frame(response)
        frame[frame.lastIndex] = (frame.last().toInt() xor 1).toByte()
        assertEquals(listOf(BciSerialProtocol.Event.BadChecksum), BciSerialProtocol.Parser().append(frame))
    }

    @Test fun partialChecksumWaitsForBothBytes() {
        val frame = BciSerialProtocol.frame(response)
        val parser = BciSerialProtocol.Parser()
        assertTrue(parser.append(frame.copyOfRange(0, frame.size - 1)).isEmpty())
        assertEquals(listOf(BciSerialProtocol.Event.Response(response)), parser.append(byteArrayOf(frame.last())))
    }

    @Test fun coalescedResponsesKeepBoundaries() {
        assertEquals(2, BciSerialProtocol.Parser().append(BciSerialProtocol.frame(response) + BciSerialProtocol.frame(response)).size)
    }

    @Test fun oversizedFrameFailsBoundedly() {
        val parser = BciSerialProtocol.Parser()
        try {
            parser.append(byteArrayOf(2) + ByteArray(BciSerialProtocol.MAX_PAYLOAD + 1) { 65 })
            fail("Expected bounded frame rejection")
        } catch (_: IOException) { }
    }

    private class Serial(val incoming: ArrayDeque<ByteArray> = ArrayDeque(), val failWrite: Boolean = false) : BciSerialIo {
        var clock = 0L
        val writes = mutableListOf<ByteArray>()
        override fun write(bytes: ByteArray) {
            writes.add(bytes.copyOf())
            if (failWrite) throw IOException("partially written")
        }
        override fun read(buffer: ByteArray, timeoutMs: Int): Int {
            clock += timeoutMs
            if (incoming.isEmpty()) return 0
            val bytes = incoming.removeFirst()
            bytes.copyInto(buffer)
            return bytes.size
        }
    }

    @Test fun validFrameGetsAckAndNoRequestRetry() {
        val serial = Serial(ArrayDeque(listOf(byteArrayOf(6) + BciSerialProtocol.frame(response))))
        val result = BciSerialExchange { serial.clock }.exchange(serial, request, 5000)
        assertEquals(0, result.code)
        assertEquals(response, result.response)
        assertTrue(result.delivered)
        assertEquals(2, serial.writes.size)
        assertArrayEquals(byteArrayOf(6), serial.writes.last())
    }

    @Test fun ackAloneIsNotFinancialOrDiagnosticSuccess() {
        val serial = Serial(ArrayDeque(listOf(byteArrayOf(6))))
        val result = BciSerialExchange { serial.clock }.exchange(serial, request, 1000)
        assertNotEquals(0, result.code)
        assertTrue(result.delivered)
        assertEquals(1, serial.writes.size)
    }

    @Test fun nakStopsWithoutResending() {
        val serial = Serial(ArrayDeque(listOf(byteArrayOf(0x15))))
        val result = BciSerialExchange { serial.clock }.exchange(serial, request, 1000)
        assertEquals(7, result.code)
        assertEquals(1, serial.writes.size)
    }

    @Test fun writeFailureIsUncertainEvenWithoutAck() {
        val serial = Serial(failWrite = true)
        val result = BciSerialExchange { serial.clock }.exchange(serial, request, 1000)
        assertTrue(result.delivered)
        assertNotEquals(0, result.code)
        assertEquals(1, serial.writes.size)
    }

    @Test fun badResponseRequestsOnlyResponseRetransmission() {
        val bad = BciSerialProtocol.frame(response).also { it[it.lastIndex] = 0 }
        val serial = Serial(ArrayDeque(listOf(bad, BciSerialProtocol.frame(response))))
        val result = BciSerialExchange { serial.clock }.exchange(serial, request, 1000)
        assertEquals(0, result.code)
        assertEquals(1, serial.writes.count { it.first() == 2.toByte() })
        assertArrayEquals(byteArrayOf(0x15), serial.writes[1])
        assertArrayEquals(byteArrayOf(6), serial.writes[2])
    }
}
