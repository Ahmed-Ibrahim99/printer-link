package com.laserlink.laserlink

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * USB host access to printers (USB printer class 7) for the Flutter side.
 *
 * Method channel "laserlink/usb", event channel "laserlink/usb_events".
 */
class UsbPrinterPlugin(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val TAG = "LaserLinkUsb"
        private const val ACTION_USB_PERMISSION = "com.laserlink.laserlink.USB_PERMISSION"
        private const val USB_CLASS_PRINTER = 7
        private const val USB_CLASS_MASS_STORAGE = 8
        private const val CHUNK = 16384
    }

    private val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
    private val main = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val methodChannel = MethodChannel(messenger, "laserlink/usb")
    private val eventChannel = EventChannel(messenger, "laserlink/usb_events")
    private var events: EventChannel.EventSink? = null

    private var device: UsbDevice? = null
    private var connection: UsbDeviceConnection? = null
    private var printerIf: UsbInterface? = null
    private var outEp: UsbEndpoint? = null
    private var inEp: UsbEndpoint? = null
    private var readerThread: Thread? = null
    private val readerRunning = AtomicBoolean(false)
    private val cancelWrite = AtomicBoolean(false)
    private val pendingPermission = mutableMapOf<String, MutableList<MethodChannel.Result>>()

    private val permissionReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context, intent: Intent) {
            if (intent.action != ACTION_USB_PERMISSION) return
            val dev = intent.usbDevice() ?: return
            val granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false) ||
                usbManager.hasPermission(dev)
            pendingPermission.remove(dev.deviceName)?.forEach { it.success(granted) }
            emit(mapOf("type" to "permission", "name" to dev.deviceName, "granted" to granted))
        }
    }

    private val attachReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context, intent: Intent) {
            val dev = intent.usbDevice() ?: return
            when (intent.action) {
                UsbManager.ACTION_USB_DEVICE_ATTACHED ->
                    emit(mapOf("type" to "attached", "device" to describe(dev)))
                UsbManager.ACTION_USB_DEVICE_DETACHED -> {
                    if (device?.deviceName == dev.deviceName) closeInternal()
                    emit(mapOf("type" to "detached", "name" to dev.deviceName))
                }
            }
        }
    }

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
        registerReceiverCompat(permissionReceiver, IntentFilter(ACTION_USB_PERMISSION), exported = false)
        val f = IntentFilter().apply {
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        registerReceiverCompat(attachReceiver, f, exported = true)
    }

    private fun registerReceiverCompat(r: BroadcastReceiver, f: IntentFilter, exported: Boolean) {
        if (Build.VERSION.SDK_INT >= 33) {
            context.registerReceiver(
                r, f,
                if (exported) Context.RECEIVER_EXPORTED else Context.RECEIVER_NOT_EXPORTED
            )
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(r, f)
        }
    }

    fun dispose() {
        closeInternal()
        try { context.unregisterReceiver(permissionReceiver) } catch (_: Exception) {}
        try { context.unregisterReceiver(attachReceiver) } catch (_: Exception) {}
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        ioExecutor.shutdownNow()
    }

    /** Called by the activity when it was started/resumed by a USB attach intent. */
    fun onUsbIntent(intent: Intent?) {
        if (intent?.action != UsbManager.ACTION_USB_DEVICE_ATTACHED) return
        val dev = intent.usbDevice() ?: return
        emit(mapOf("type" to "attached", "device" to describe(dev)))
    }

    // ---------------------------------------------------------------- events

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) { events = sink }
    override fun onCancel(arguments: Any?) { events = null }

    private fun emit(event: Map<String, Any?>) {
        main.post { events?.success(event) }
    }

    // --------------------------------------------------------------- methods

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "listDevices" -> result.success(usbManager.deviceList.values.map { describe(it) })
                "requestPermission" -> requestPermission(call.argument<String>("name")!!, result)
                "open" -> result.success(open(call.argument<String>("name")!!))
                "close" -> { closeInternal(); result.success(true) }
                "getDeviceId" -> result.success(readDeviceId())
                "getPortStatus" -> result.success(readPortStatus())
                "softReset" -> result.success(softReset())
                "write" -> write(
                    call.argument<ByteArray>("data")!!,
                    call.argument<Int>("timeoutMs") ?: 120000,
                    result
                )
                "cancelWrite" -> { cancelWrite.set(true); result.success(true) }
                "ejectSmartInstall" -> ejectSmartInstall(call.argument<String>("name")!!, result)
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            Log.e(TAG, "${call.method} failed", e)
            result.error("USB_ERROR", e.message ?: e.toString(), null)
        }
    }

    private fun Intent.usbDevice(): UsbDevice? =
        if (Build.VERSION.SDK_INT >= 33) getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
        else @Suppress("DEPRECATION") getParcelableExtra(UsbManager.EXTRA_DEVICE)

    private fun describe(d: UsbDevice): Map<String, Any?> {
        var printer = false
        var storage = false
        for (i in 0 until d.interfaceCount) {
            when (d.getInterface(i).interfaceClass) {
                USB_CLASS_PRINTER -> printer = true
                USB_CLASS_MASS_STORAGE -> storage = true
            }
        }
        val hasPerm = usbManager.hasPermission(d)
        return mapOf(
            "name" to d.deviceName,
            "vendorId" to d.vendorId,
            "productId" to d.productId,
            "manufacturer" to safe { d.manufacturerName },
            "product" to safe { d.productName },
            "serial" to if (hasPerm) safe { d.serialNumber } else null,
            "hasPermission" to hasPerm,
            "isPrinter" to (printer || d.deviceClass == USB_CLASS_PRINTER),
            "hasMassStorage" to storage,
            "interfaceCount" to d.interfaceCount,
        )
    }

    private fun <T> safe(block: () -> T): T? = try { block() } catch (_: Exception) { null }

    private fun findDevice(name: String): UsbDevice =
        usbManager.deviceList[name] ?: throw IllegalStateException("Printer is not connected")

    private fun requestPermission(name: String, result: MethodChannel.Result) {
        val dev = findDevice(name)
        if (usbManager.hasPermission(dev)) { result.success(true); return }
        val waiting = pendingPermission.getOrPut(name) { mutableListOf() }
        waiting.add(result)
        if (waiting.size > 1) return // a dialog is already showing
        val flags = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
        val intent = Intent(ACTION_USB_PERMISSION).setPackage(context.packageName)
        val pi = PendingIntent.getBroadcast(context, 0, intent, flags or PendingIntent.FLAG_UPDATE_CURRENT)
        usbManager.requestPermission(dev, pi)
    }

    private fun open(name: String): Map<String, Any?> {
        closeInternal()
        val dev = findDevice(name)
        if (!usbManager.hasPermission(dev)) throw IllegalStateException("No permission for USB device")

        // Prefer a bidirectional (protocol 2) printer interface, else any class 7 one.
        var chosen: UsbInterface? = null
        for (i in 0 until dev.interfaceCount) {
            val itf = dev.getInterface(i)
            if (itf.interfaceClass != USB_CLASS_PRINTER) continue
            if (chosen == null || (itf.interfaceProtocol == 2 && chosen.interfaceProtocol != 2)) chosen = itf
        }
        val itf = chosen ?: throw IllegalStateException(
            "This USB device has no printer interface (HP Smart Install mode?)"
        )
        val conn = usbManager.openDevice(dev) ?: throw IllegalStateException("Could not open USB device")
        if (!conn.claimInterface(itf, true)) {
            conn.close()
            throw IllegalStateException("Could not claim the printer interface")
        }
        if (itf.alternateSetting != 0 || dev.interfaceCount > 1) {
            try { conn.setInterface(itf) } catch (_: Exception) {}
        }
        var o: UsbEndpoint? = null
        var i: UsbEndpoint? = null
        for (e in 0 until itf.endpointCount) {
            val ep = itf.getEndpoint(e)
            if (ep.type != UsbConstants.USB_ENDPOINT_XFER_BULK) continue
            if (ep.direction == UsbConstants.USB_DIR_OUT && o == null) o = ep
            if (ep.direction == UsbConstants.USB_DIR_IN && i == null) i = ep
        }
        if (o == null) {
            conn.releaseInterface(itf); conn.close()
            throw IllegalStateException("Printer interface has no bulk OUT endpoint")
        }
        device = dev; connection = conn; printerIf = itf; outEp = o; inEp = i
        startReader()
        return mapOf(
            "device" to describe(dev),
            "interface" to itf.id,
            "alternate" to itf.alternateSetting,
            "protocol" to itf.interfaceProtocol,
            "bidirectional" to (i != null),
            "deviceId" to readDeviceId(),
        )
    }

    private fun closeInternal() {
        readerRunning.set(false)
        cancelWrite.set(true)
        readerThread?.let { try { it.join(800) } catch (_: Exception) {} }
        readerThread = null
        val c = connection
        val itf = printerIf
        if (c != null) {
            try { if (itf != null) c.releaseInterface(itf) } catch (_: Exception) {}
            try { c.close() } catch (_: Exception) {}
        }
        connection = null; printerIf = null; outEp = null; inEp = null; device = null
    }

    private fun requireOpen(): UsbDeviceConnection =
        connection ?: throw IllegalStateException("Printer is not open")

    /** IEEE 1284 device id via the printer class GET_DEVICE_ID request. */
    private fun readDeviceId(): String? {
        val c = requireOpen()
        val itf = printerIf ?: return null
        val buf = ByteArray(1024)
        val wIndex = (itf.id shl 8) or itf.alternateSetting
        val n = c.controlTransfer(0xA1, 0, 0, wIndex, buf, buf.size, 3000)
        if (n < 2) return null
        var len = ((buf[0].toInt() and 0xff) shl 8) or (buf[1].toInt() and 0xff)
        if (len > n || len < 2) len = n // some devices report little endian / bogus length
        return String(buf, 2, len - 2, Charsets.ISO_8859_1).trim('\u0000', ' ')
    }

    /** GET_PORT_STATUS: bit3 = not error, bit4 = selected, bit5 = paper empty. */
    private fun readPortStatus(): Int? {
        val c = requireOpen()
        val itf = printerIf ?: return null
        val buf = ByteArray(1)
        val n = c.controlTransfer(0xA1, 1, 0, itf.id, buf, 1, 2000)
        return if (n == 1) buf[0].toInt() and 0xff else null
    }

    private fun softReset(): Boolean {
        val c = requireOpen()
        val itf = printerIf ?: return false
        var n = c.controlTransfer(0x21, 2, 0, itf.id, null, 0, 3000)
        if (n < 0) n = c.controlTransfer(0x23, 2, 0, itf.id, null, 0, 3000)
        return n >= 0
    }

    private fun write(data: ByteArray, timeoutMs: Int, result: MethodChannel.Result) {
        val c = requireOpen()
        val ep = outEp ?: throw IllegalStateException("No OUT endpoint")
        cancelWrite.set(false)
        ioExecutor.execute {
            var off = 0
            var lastProgress = System.currentTimeMillis()
            var error: String? = null
            while (off < data.size) {
                if (cancelWrite.get()) { error = "CANCELLED"; break }
                if (connection !== c) { error = "DISCONNECTED"; break }
                val len = minOf(CHUNK, data.size - off)
                val n = c.bulkTransfer(ep, data, off, len, 2000)
                if (n > 0) {
                    off += n
                    lastProgress = System.currentTimeMillis()
                } else if (System.currentTimeMillis() - lastProgress > timeoutMs) {
                    error = "TIMEOUT"; break
                } else {
                    // printer busy (warming up / buffer full): keep trying
                    try { Thread.sleep(50) } catch (_: InterruptedException) {}
                }
            }
            val written = off
            val err = error
            main.post {
                if (err == null) result.success(written)
                else result.error(err, "Wrote $written of ${data.size} bytes", written)
            }
        }
    }

    private fun startReader() {
        val c = connection ?: return
        val ep = inEp ?: return
        readerRunning.set(true)
        readerThread = Thread {
            val buf = ByteArray(maxOf(ep.maxPacketSize, 512))
            val acc = StringBuilder()
            while (readerRunning.get() && connection === c) {
                val n = try { c.bulkTransfer(ep, buf, buf.size, 400) } catch (_: Exception) { -1 }
                if (n > 0) {
                    acc.append(String(buf, 0, n, Charsets.ISO_8859_1))
                    // PJL status messages end with a form feed
                    var idx = acc.indexOf("\u000c")
                    while (idx >= 0) {
                        val msg = acc.substring(0, idx)
                        acc.delete(0, idx + 1)
                        if (msg.isNotBlank()) emit(mapOf("type" to "status", "text" to msg))
                        idx = acc.indexOf("\u000c")
                    }
                    if (acc.length > 8192) acc.setLength(0)
                } else {
                    try { Thread.sleep(100) } catch (_: InterruptedException) { break }
                }
            }
        }.apply { name = "usb-printer-reader"; isDaemon = true; start() }
    }

    /**
     * Some HP LaserJets (Smart Install) first show up as a virtual CD-ROM.
     * Send a SCSI START STOP UNIT (eject) over Bulk-Only Transport so the
     * printer re-enumerates as a printer.
     */
    private fun ejectSmartInstall(name: String, result: MethodChannel.Result) {
        val dev = findDevice(name)
        if (!usbManager.hasPermission(dev)) throw IllegalStateException("No permission for USB device")
        var itf: UsbInterface? = null
        for (i in 0 until dev.interfaceCount) {
            val x = dev.getInterface(i)
            if (x.interfaceClass == USB_CLASS_MASS_STORAGE) { itf = x; break }
        }
        val msc = itf ?: throw IllegalStateException("No mass storage interface")
        ioExecutor.execute {
            var ok = false
            var conn: UsbDeviceConnection? = null
            try {
                conn = usbManager.openDevice(dev)
                if (conn != null && conn.claimInterface(msc, true)) {
                    var o: UsbEndpoint? = null
                    var inp: UsbEndpoint? = null
                    for (e in 0 until msc.endpointCount) {
                        val ep = msc.getEndpoint(e)
                        if (ep.type != UsbConstants.USB_ENDPOINT_XFER_BULK) continue
                        if (ep.direction == UsbConstants.USB_DIR_OUT) o = ep else inp = ep
                    }
                    if (o != null) {
                        val cbw = ByteBuffer.allocate(31).order(ByteOrder.LITTLE_ENDIAN)
                        cbw.putInt(0x43425355) // 'USBC'
                        cbw.putInt(0x4C4C0001) // tag
                        cbw.putInt(0) // no data phase
                        cbw.put(0) // flags
                        cbw.put(0) // LUN
                        cbw.put(6) // CB length
                        cbw.put(byteArrayOf(0x1B, 0, 0, 0, 0x02, 0)) // START STOP UNIT, LoEj
                        val bytes = cbw.array()
                        ok = conn.bulkTransfer(o, bytes, bytes.size, 3000) == bytes.size
                        if (inp != null) {
                            val csw = ByteArray(13)
                            conn.bulkTransfer(inp, csw, csw.size, 3000)
                        }
                    }
                    conn.releaseInterface(msc)
                }
            } catch (e: Exception) {
                Log.w(TAG, "eject failed", e)
            } finally {
                try { conn?.close() } catch (_: Exception) {}
            }
            val r = ok
            main.post { result.success(r) }
        }
    }
}
