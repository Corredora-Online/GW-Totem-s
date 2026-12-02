package cl.gournet.kiosk

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.hoho.android.usbserial.driver.UsbSerialPort
import com.hoho.android.usbserial.driver.UsbSerialProber
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** Android USB Host BCI transport. No Getnet messages or signing are used. */
internal class BciUsbChannel(
    private val activity: Activity,
    private val salesEnabled: Boolean,
    private val certificationEnabled: Boolean,
    private val certificationSerial: String,
    private val otherPaymentActive: () -> Boolean,
) : MethodChannel.MethodCallHandler {
    private val usb = activity.getSystemService(Context.USB_SERVICE) as UsbManager
    private val main = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor()
    private val busy = AtomicBoolean(false)
    private val disposed = AtomicBoolean(false)
    private val wroteRequest = AtomicBoolean(false)
    private val permissionAction = "${activity.packageName}.USB_BCI_PERMISSION"
    @Volatile private var pendingPermission: PermissionWait? = null
    @Volatile private var activePort: UsbSerialPort? = null

    val isBusy: Boolean get() = busy.get()

    private data class PermissionWait(val deviceId: Int) {
        val latch = CountDownLatch(1)
        @Volatile var granted = false
    }
    private data class Candidate(val id: String, val device: UsbDevice, val serial: UsbSerialPort)

    private val receiver = object : BroadcastReceiver() {
        @Suppress("DEPRECATION")
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != permissionAction) return
            val device = intent.getParcelableExtra<UsbDevice>(UsbManager.EXTRA_DEVICE) ?: return
            val wait = pendingPermission ?: return
            if (device.deviceId != wait.deviceId) return
            wait.granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)
            wait.latch.countDown()
        }
    }

    init {
        val filter = IntentFilter(permissionAction)
        if (Build.VERSION.SDK_INT >= 33) activity.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        else @Suppress("DEPRECATION") activity.registerReceiver(receiver, filter)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed.get()) { result.success(failure("El transporte BCI está cerrado.").asMap()); return }
        if (call.method == "listPorts") {
            result.success(candidates().map { it.id })
            return
        }
        if (call.method !in setOf("probe", "sale", "certification")) { result.notImplemented(); return }
        val raw = call.argument<String>("request") ?: ""
        val problem = BciRequestPolicy.validate(call.method, raw, salesEnabled, certificationEnabled)
        if (problem != null) { result.success(failure(problem).asMap()); return }
        if (otherPaymentActive() || !busy.compareAndSet(false, true)) {
            result.success(failure("Hay una operación POS en curso. Espera su resultado.").asMap()); return
        }
        wroteRequest.set(false)
        val requestedPort = call.argument<String>("port")?.trim().orEmpty()
        // Canonicalize parsed JSON: duplicate keys/whitespace cannot change
        // the transactionType after the policy has checked the parsed object.
        val parsed = JSONObject(raw)
        val request = parsed.toString()
        val requiresCertificationPos = call.method == "certification" || parsed.optInt("sharesNumber") == 3
        executor.execute {
            val outcome = try {
                val found = findBciPort(requestedPort, parsed.optString("mid"))
                val candidate = found.first
                if (candidate == null) found.second.copy(delivered = call.method == "probe" && found.second.delivered)
                else if (call.method == "probe") found.second
                else if (requiresCertificationPos && (!matchesCertificationPos(candidate.device) ||
                    (parsed.has("inputSerie") && parsed.optString("inputSerie") != certificationSerial))) {
                    failure("El POS conectado no coincide con el terminal de certificación configurado.")
                } else exchange(candidate, request, 60_000)
            } catch (_: InterruptedException) {
                BciTransportResult(4, wroteRequest.get(), "La comunicación BCI se interrumpió.")
            } catch (_: Exception) {
                BciTransportResult(4, wroteRequest.get(), "No se pudo completar la comunicación USB BCI.")
            }
            main.post {
                busy.set(false)
                result.success(outcome.asMap())
            }
        }
    }

    /** Probe only: scan serial ports before choosing where a future sale goes.
     * Never scan by sending SALE, and never retry SALE on a different port.
     */
    private fun findBciPort(preferred: String, mid: String): Pair<Candidate?, BciTransportResult> {
        val ports = candidates().sortedBy { if (it.id == preferred) 0 else 1 }
        if (ports.isEmpty()) return null to failure("No se detectó un POS serial USB. Conecta el BCI al USB host del tótem.")
        val diagnostic = JSONObject().put("transactionType", "CONNTEST")
        if (mid.isNotBlank()) diagnostic.put("mid", mid)
        var last = failure("Ningún puerto respondió a CONNTEST. Revisa el modo integrado por cable del POS.")
        for (candidate in ports.take(8)) {
            if (disposed.get()) throw InterruptedException()
            val response = exchange(candidate, diagnostic.toString(), 3_000)
            if (response.code == 0 && BciRequestPolicy.isConnectionResponse(response.response)) {
                Log.i("GournetBci", "CONNTEST verificado port=${candidate.id}")
                return candidate to response.copy(message = "Conexión BCI verificada sin cobro (${candidate.id}).", port = candidate.id)
            }
            // An absent USB grant should prompt once per device, not per port.
            if (!usb.hasPermission(candidate.device)) return null to response
            last = response.copy(message = "Ningún puerto confirmó CONNTEST. Revisa el modo integrado por cable y vuelve a probar.")
        }
        return null to last.copy(code = if (last.code == 0) 7 else last.code, response = "")
    }

    private fun matchesCertificationPos(device: UsbDevice): Boolean =
        certificationSerial.isNotEmpty() && device.vendorId == 0x2fb8 && device.productId == 0x224e &&
            runCatching { device.serialNumber }.getOrNull() == certificationSerial

    private fun candidates(): List<Candidate> {
        val drivers = UsbSerialProber.getDefaultProber().findAllDrivers(usb)
        return drivers.flatMap { driver ->
            driver.ports.map { port ->
                // Device path distinguishes equal VID/PID devices. It is only a
                // preference: every operation rediscovers with CONNTEST.
                val id = "usb:${driver.device.vendorId.toString(16)}:${driver.device.productId.toString(16)}:${driver.device.deviceName}#${port.portNumber}"
                Candidate(id, driver.device, port)
            }
        }.sortedBy { it.id }
    }

    private fun requirePermission(device: UsbDevice): Boolean {
        if (usb.hasPermission(device)) return true
        val wait = PermissionWait(device.deviceId)
        pendingPermission = wait
        main.post {
            if (disposed.get()) { wait.latch.countDown(); return@post }
            try {
                val pending = PendingIntent.getBroadcast(activity, 31,
                    Intent(permissionAction).setPackage(activity.packageName),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                usb.requestPermission(device, pending)
            } catch (_: Exception) { wait.latch.countDown() }
        }
        try {
            return wait.latch.await(20, TimeUnit.SECONDS) && wait.granted && usb.hasPermission(device)
        } finally { if (pendingPermission === wait) pendingPermission = null }
    }

    private fun exchange(candidate: Candidate, request: String, timeoutMs: Long): BciTransportResult {
        if (!requirePermission(candidate.device)) return failure("Autoriza el acceso USB al POS BCI y vuelve a probar.")
        val port = candidate.serial
        var sent = false
        try {
            val connection = usb.openDevice(candidate.device) ?: return failure("No se pudo abrir el POS BCI por USB.")
            activePort = port
            try { port.open(connection) } catch (error: Exception) { connection.close(); throw error }
            // Supplier simulator Form1.cs and manual: 9600 baud, 8N1, no flow control.
            port.setParameters(9600, 8, UsbSerialPort.STOPBITS_1, UsbSerialPort.PARITY_NONE)
            port.setFlowControl(UsbSerialPort.FlowControl.NONE)
            port.dtr = true
            port.rts = true
            // Clear stale input, using bounded reads even on CDC drivers with
            // no hardware purge support. Never interpret old bytes as a reply.
            val drain = ByteArray(8192)
            val drainDeadline = System.nanoTime() + 200_000_000
            while (System.nanoTime() < drainDeadline && port.read(drain, 30) > 0) Unit
            if (disposed.get()) throw InterruptedException()
            val io = object : BciSerialIo {
                override fun write(bytes: ByteArray) = port.write(bytes, 2_000)
                override fun read(buffer: ByteArray, timeoutMs: Int): Int = port.read(buffer, timeoutMs)
            }
            val outcome = BciSerialExchange().exchange(io, request, timeoutMs) {
                sent = true
                if (JSONObject(request).optString("transactionType") != "CONNTEST") wroteRequest.set(true)
            }
            return outcome.copy(port = candidate.id)
        } catch (_: Exception) {
            return BciTransportResult(4, sent, "No se pudo comunicar con el puerto USB BCI.", port = candidate.id)
        } finally {
            runCatching { port.close() }
            if (activePort === port) activePort = null
        }
    }

    fun close() {
        if (!disposed.compareAndSet(false, true)) return
        pendingPermission?.latch?.countDown()
        runCatching { activePort?.close() }
        executor.shutdownNow()
        runCatching { activity.unregisterReceiver(receiver) }
    }

    private fun failure(message: String) = BciTransportResult(1, false, message)
}
