package cl.gournet.kiosk

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction

/** BCI Form1.cs, Crc16Arc / CRC-ETX / CRC-STX diagnostics (supplier kit).
 * CRC covers UTF-8 JSON + ETX, excludes STX, and is sent low byte first.
 * Keep this protocol independent of Getnet.
 */
internal object BciSerialProtocol {
    const val STX = 0x02
    const val ETX = 0x03
    const val ACK = 0x06
    const val NAK = 0x15
    const val MAX_PAYLOAD = 200_000

    fun crc16(bytes: ByteArray): Int {
        var crc = 0
        for (byte in bytes) {
            crc = crc xor (byte.toInt() and 0xff)
            repeat(8) { crc = if (crc and 1 != 0) (crc ushr 1) xor 0xa001 else crc ushr 1 }
        }
        return crc and 0xffff
    }

    fun frame(json: String): ByteArray {
        val payload = json.toByteArray(Charsets.UTF_8)
        require(payload.isNotEmpty() && payload.size <= MAX_PAYLOAD) { "Tamaño de mensaje BCI inválido" }
        require(payload.none { (it.toInt() and 0xff) < 0x20 }) { "El JSON BCI debe estar serializado sin controles literales" }
        val core = payload + byteArrayOf(ETX.toByte())
        val crc = crc16(core)
        return byteArrayOf(STX.toByte()) + core + byteArrayOf(crc.toByte(), (crc ushr 8).toByte())
    }

    sealed class Event {
        data object Acknowledged : Event()
        data object Rejected : Event()
        data object BadChecksum : Event()
        data class Response(val json: String) : Event()
    }

    class Parser {
        private var state = 0
        private var low = 0
        private val payload = ByteArrayOutputStream()

        fun append(bytes: ByteArray, count: Int = bytes.size): List<Event> {
            require(count in 0..bytes.size)
            val events = mutableListOf<Event>()
            for (i in 0 until count) {
                val value = bytes[i].toInt() and 0xff
                when (state) {
                    0 -> when (value) {
                        STX -> { payload.reset(); state = 1 }
                        ACK -> events.add(Event.Acknowledged)
                        NAK -> events.add(Event.Rejected)
                    }
                    1 -> when (value) {
                        STX -> payload.reset() // resynchronize a truncated frame
                        ETX -> state = 2
                        else -> {
                            if (payload.size() >= MAX_PAYLOAD) throw IOException("Respuesta BCI demasiado grande")
                            payload.write(value)
                        }
                    }
                    2 -> { low = value; state = 3 }
                    3 -> {
                        // CRC bytes can themselves be STX, ETX, ACK or NAK.
                        state = 0
                        val data = payload.toByteArray()
                        val expected = crc16(data + byteArrayOf(ETX.toByte()))
                        if ((low or (value shl 8)) != expected) {
                            events.add(Event.BadChecksum)
                        } else {
                            val decoder = Charsets.UTF_8.newDecoder()
                                .onMalformedInput(CodingErrorAction.REPORT)
                                .onUnmappableCharacter(CodingErrorAction.REPORT)
                            events.add(Event.Response(decoder.decode(ByteBuffer.wrap(data)).toString()))
                        }
                        payload.reset()
                    }
                }
            }
            return events
        }
    }
}

internal interface BciSerialIo {
    fun write(bytes: ByteArray)
    fun read(buffer: ByteArray, timeoutMs: Int): Int
}

internal data class BciTransportResult(
    val code: Int,
    val delivered: Boolean,
    val message: String,
    val response: String = "",
    val port: String = "",
) {
    fun asMap(): Map<String, Any> = mapOf(
        "code" to code, "delivered" to delivered, "message" to message,
        "response" to response, "port" to port,
    )
}

/** Exactly one request write. Missing ACK, NAK and timeouts never resend it. */
internal class BciSerialExchange(
    private val nowMs: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    fun exchange(io: BciSerialIo, request: String, timeoutMs: Long, beforeWrite: () -> Unit = {}): BciTransportResult {
        var attempted = false
        return try {
            val frame = BciSerialProtocol.frame(request)
            val deadline = nowMs() + timeoutMs
            val parser = BciSerialProtocol.Parser()
            val buffer = ByteArray(8192)
            attempted = true // a throwing write may have partially reached the POS
            beforeWrite()
            io.write(frame)
            var invalidFrames = 0
            while (nowMs() < deadline) {
                if (Thread.currentThread().isInterrupted) throw IOException("Comunicación BCI interrumpida")
                val timeout = (deadline - nowMs()).coerceIn(1, 250).toInt()
                val count = io.read(buffer, timeout)
                if (count < 0) throw IOException("POS BCI desconectado")
                for (event in parser.append(buffer, count)) {
                    when (event) {
                        BciSerialProtocol.Event.Acknowledged -> Unit
                        BciSerialProtocol.Event.Rejected -> return BciTransportResult(7, true, "El POS BCI rechazó la trama. No se reenvió la solicitud.")
                        BciSerialProtocol.Event.BadChecksum -> {
                            io.write(byteArrayOf(BciSerialProtocol.NAK.toByte()))
                            if (++invalidFrames >= 3) throw IOException("El POS BCI devolvió tramas con CRC inválido")
                        }
                        is BciSerialProtocol.Event.Response -> {
                            io.write(byteArrayOf(BciSerialProtocol.ACK.toByte()))
                            return BciTransportResult(0, true, "Respuesta BCI con CRC verificado", event.json)
                        }
                    }
                }
            }
            BciTransportResult(6, true, "El POS BCI no respondió a tiempo. No se reenvió la solicitud.")
        } catch (_: Exception) {
            // Do not expose raw payloads or driver errors containing customer data.
            BciTransportResult(4, attempted, "Falló la comunicación USB BCI. No se reenvió la solicitud.")
        }
    }
}
