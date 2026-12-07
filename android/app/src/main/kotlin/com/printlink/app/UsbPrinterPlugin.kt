package com.printlink.app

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
 * Method channel "printlink/usb", event channel "printlink/usb_events".
 */
class UsbPrinterPlugin(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val TAG = "PrintLinkUsb"
        private const val ACTION_USB_PERMISSION = "com.printlink.app.USB_PERMISSION"
        private const val USB_CLASS_PRINTER = 7
        private const val USB_CLASS_MASS_STORAGE = 8
        private const val USB_CLASS_VENDOR = 0xff
        private const val CHUNK = 16384
    }

    private val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
    private val main = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val methodChannel = MethodChannel(messenger, "printlink/usb")
    private val eventChannel = EventChannel(messenger, "printlink/usb_events")
    private var events: EventChannel.EventSink? = null

    private var device: UsbDevice? = null
    private var connection: UsbDeviceConnection? = null
    private var printerIf: UsbInterface? = null
    private var outEp: UsbEndpoint? = null
    private var inEp: UsbEndpoint? = null
    private var readerThread: Thread? = null
    private var ippMode = false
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
                "open" -> result.success(open(call.argument<String>("name")!!, call.argument<String>("mode") ?: "raw"))
                "readHttpResponse" -> readHttpResponse(call.argument<Int>("timeoutMs") ?: 60000, result)
                "scannerOpen" -> result.success(scannerOpen(call.argument<String>("name")!!))
                "scannerClose" -> { closeScanner(); result.success(true) }
                "scannerWrite" -> scannerWrite(
                    call.argument<ByteArray>("data")!!, call.argument<Int>("timeoutMs") ?: 2000, result
                )
                "scannerRead" -> scannerRead(
                    call.argument<Int>("max") ?: 512, call.argument<Int>("timeoutMs") ?: 1000,
                    call.argument<Boolean>("interrupt") ?: false, result
                )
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

    private fun hasBulkPair(itf: UsbInterface): Boolean {
        var o = false
        var i = false
        for (e in 0 until itf.endpointCount) {
            val ep = itf.getEndpoint(e)
            if (ep.type != UsbConstants.USB_ENDPOINT_XFER_BULK) continue
            if (ep.direction == UsbConstants.USB_DIR_OUT) o = true else i = true
        }
        return o && i
    }

    private fun describe(d: UsbDevice): Map<String, Any?> {
        var printer = false
        var storage = false
        var ippUsb = false
        var rawPrinter = false
        var scanner = false
        val itfs = mutableListOf<Map<String, Int>>()
        for (i in 0 until d.interfaceCount) {
            val itf = d.getInterface(i)
            itfs.add(mapOf(
                "id" to itf.id, "alt" to itf.alternateSetting,
                "cls" to itf.interfaceClass, "sub" to itf.interfaceSubclass, "proto" to itf.interfaceProtocol,
            ))
            when (itf.interfaceClass) {
                USB_CLASS_PRINTER -> {
                    printer = true
                    if (itf.interfaceProtocol == 4) ippUsb = true else rawPrinter = true
                }
                USB_CLASS_MASS_STORAGE -> storage = true
                // Canon PIXMA (and most MFP) scanners: vendor specific class with bulk in/out
                USB_CLASS_VENDOR -> if (hasBulkPair(itf)) scanner = true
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
            "hasIppUsb" to ippUsb,
            "hasRawPrinter" to rawPrinter,
            "hasScanner" to scanner,
            "interfaces" to itfs,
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

    /**
     * Opens the printer. [mode] "raw" uses a classic printer interface
     * (protocol 2 preferred, then 1; IPP-USB only when nothing else exists),
     * "ipp" uses an IPP-over-USB interface (protocol 4).
     */
    private fun open(name: String, mode: String = "raw"): Map<String, Any?> {
        closeInternal()
        val dev = findDevice(name)
        if (!usbManager.hasPermission(dev)) throw IllegalStateException("No permission for USB device")

        var chosen: UsbInterface? = null
        fun score(itf: UsbInterface): Int = when {
            mode == "ipp" -> if (itf.interfaceProtocol == 4) 3 else 0
            itf.interfaceProtocol == 2 -> 3
            itf.interfaceProtocol == 1 -> 2
            itf.interfaceProtocol == 4 -> 1
            else -> 2
        }
        for (i in 0 until dev.interfaceCount) {
            val itf = dev.getInterface(i)
            if (itf.interfaceClass != USB_CLASS_PRINTER || !hasBulkPairOrOut(itf)) continue
            val s = score(itf)
            if (s == 0) continue
            if (chosen == null || s > score(chosen)) chosen = itf
        }
        ippMode = chosen?.interfaceProtocol == 4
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
        // The IPP channel carries HTTP responses on its IN endpoint, so no
        // background status reader there.
        if (!ippMode) startReader()
        return mapOf(
            "device" to describe(dev),
            "interface" to itf.id,
            "alternate" to itf.alternateSetting,
            "protocol" to itf.interfaceProtocol,
            "ipp" to ippMode,
            "bidirectional" to (i != null),
            "deviceId" to readDeviceId(),
        )
    }

    private fun hasBulkPairOrOut(itf: UsbInterface): Boolean {
        for (e in 0 until itf.endpointCount) {
            val ep = itf.getEndpoint(e)
            if (ep.type == UsbConstants.USB_ENDPOINT_XFER_BULK && ep.direction == UsbConstants.USB_DIR_OUT) return true
        }
        return false
    }

    private fun closeInternal() {
        readerRunning.set(false)
        cancelWrite.set(true)
        readerThread?.let { try { it.join(800) } catch (_: Exception) {} }
        readerThread = null
        closeScanner()
        val c = connection
        val itf = printerIf
        if (c != null) {
            try { if (itf != null) c.releaseInterface(itf) } catch (_: Exception) {}
            try { c.close() } catch (_: Exception) {}
        }
        connection = null; printerIf = null; outEp = null; inEp = null; device = null; ippMode = false
    }

    // ------------------------------------------------------------ IPP-USB

    /**
     * Reads one HTTP/1.1 response from the IPP-USB IN endpoint (after the
     * request was written with "write"). Returns {status, body}.
     */
    private fun readHttpResponse(timeoutMs: Int, result: MethodChannel.Result) {
        val c = requireOpen()
        val ep = inEp ?: throw IllegalStateException("IPP interface has no IN endpoint")
        ioExecutor.execute {
            try {
                val deadline = System.currentTimeMillis() + timeoutMs
                val acc = java.io.ByteArrayOutputStream()
                val buf = ByteArray(16384)
                fun fill(): Boolean {
                    while (System.currentTimeMillis() < deadline) {
                        val n = c.bulkTransfer(ep, buf, buf.size, 1000)
                        if (n > 0) { acc.write(buf, 0, n); return true }
                    }
                    return false
                }
                var headerEnd = -1
                while (headerEnd < 0) {
                    if (!fill()) throw IllegalStateException("Printer did not answer (HTTP)")
                    headerEnd = indexOf(acc.toByteArray(), "\r\n\r\n".toByteArray())
                }
                val all0 = acc.toByteArray()
                val head = String(all0, 0, headerEnd, Charsets.ISO_8859_1)
                val status = Regex("^HTTP/1\\.[01] (\\d{3})").find(head)?.groupValues?.get(1)?.toInt() ?: 0
                val lenMatch = Regex("(?im)^content-length:\\s*(\\d+)").find(head)
                val chunked = Regex("(?im)^transfer-encoding:\\s*chunked").containsMatchIn(head)
                val bodyStart = headerEnd + 4
                val body: ByteArray
                if (lenMatch != null) {
                    val len = lenMatch.groupValues[1].toInt()
                    while (acc.size() - bodyStart < len) {
                        if (!fill()) throw IllegalStateException("HTTP body incomplete")
                    }
                    body = acc.toByteArray().copyOfRange(bodyStart, bodyStart + len)
                } else if (chunked) {
                    val out = java.io.ByteArrayOutputStream()
                    var pos = bodyStart
                    while (true) {
                        var data = acc.toByteArray()
                        var lineEnd = indexOf(data, "\r\n".toByteArray(), pos)
                        while (lineEnd < 0) { if (!fill()) throw IllegalStateException("HTTP chunk incomplete"); data = acc.toByteArray(); lineEnd = indexOf(data, "\r\n".toByteArray(), pos) }
                        val size = String(data, pos, lineEnd - pos, Charsets.ISO_8859_1).trim().split(";")[0].toInt(16)
                        pos = lineEnd + 2
                        if (size == 0) break
                        while (acc.size() < pos + size + 2) { if (!fill()) throw IllegalStateException("HTTP chunk incomplete") }
                        data = acc.toByteArray()
                        out.write(data, pos, size)
                        pos += size + 2
                    }
                    body = out.toByteArray()
                } else {
                    body = ByteArray(0)
                }
                main.post { result.success(mapOf("status" to status, "body" to body, "head" to head)) }
            } catch (e: Exception) {
                main.post { result.error("IPP_ERROR", e.message ?: e.toString(), null) }
            }
        }
    }

    private fun indexOf(data: ByteArray, pat: ByteArray, from: Int = 0): Int {
        outer@ for (i in from..data.size - pat.size) {
            for (j in pat.indices) if (data[i + j] != pat[j]) continue@outer
            return i
        }
        return -1
    }

    // ------------------------------------------------------------ scanner

    private var scanConn: UsbDeviceConnection? = null
    private var scanOwnConn = false
    private var scanIf: UsbInterface? = null
    private var scanOut: UsbEndpoint? = null
    private var scanIn: UsbEndpoint? = null
    private var scanInt: UsbEndpoint? = null

    /** Claims the vendor-specific scanner interface of an MFP (Canon PIXMA). */
    private fun scannerOpen(name: String): Map<String, Any?> {
        closeScanner()
        val dev = findDevice(name)
        if (!usbManager.hasPermission(dev)) throw IllegalStateException("No permission for USB device")
        var itf: UsbInterface? = null
        for (i in 0 until dev.interfaceCount) {
            val x = dev.getInterface(i)
            if (x.interfaceClass == USB_CLASS_VENDOR && hasBulkPair(x)) { itf = x; break }
        }
        val sItf = itf ?: throw IllegalStateException("This device has no scanner interface")
        val shared = connection != null && device?.deviceName == dev.deviceName
        val conn = if (shared) connection!! else (usbManager.openDevice(dev)
            ?: throw IllegalStateException("Could not open USB device"))
        if (!conn.claimInterface(sItf, true)) {
            if (!shared) conn.close()
            throw IllegalStateException("Could not claim the scanner interface")
        }
        for (e in 0 until sItf.endpointCount) {
            val ep = sItf.getEndpoint(e)
            when {
                ep.type == UsbConstants.USB_ENDPOINT_XFER_BULK && ep.direction == UsbConstants.USB_DIR_OUT && scanOut == null -> scanOut = ep
                ep.type == UsbConstants.USB_ENDPOINT_XFER_BULK && ep.direction == UsbConstants.USB_DIR_IN && scanIn == null -> scanIn = ep
                ep.type == UsbConstants.USB_ENDPOINT_XFER_INT && ep.direction == UsbConstants.USB_DIR_IN && scanInt == null -> scanInt = ep
            }
        }
        scanConn = conn; scanOwnConn = !shared; scanIf = sItf
        return mapOf("interface" to sItf.id, "hasInterrupt" to (scanInt != null),
            "maxPacket" to (scanIn?.maxPacketSize ?: 512))
    }

    private fun closeScanner() {
        val c = scanConn ?: return
        try { scanIf?.let { c.releaseInterface(it) } } catch (_: Exception) {}
        if (scanOwnConn) try { c.close() } catch (_: Exception) {}
        scanConn = null; scanIf = null; scanOut = null; scanIn = null; scanInt = null; scanOwnConn = false
    }

    private fun scannerWrite(data: ByteArray, timeoutMs: Int, result: MethodChannel.Result) {
        val c = scanConn ?: throw IllegalStateException("Scanner is not open")
        val ep = scanOut ?: throw IllegalStateException("No scanner OUT endpoint")
        ioExecutor.execute {
            var off = 0
            var err: String? = null
            while (off < data.size) {
                val n = c.bulkTransfer(ep, data, off, minOf(CHUNK, data.size - off), timeoutMs)
                if (n <= 0) { err = "TIMEOUT"; break }
                off += n
            }
            val w = off
            val e = err
            main.post { if (e == null) result.success(w) else result.error(e, "Scanner write failed", w) }
        }
    }

    /** One bulk IN read of up to [max] bytes; returns an empty array on timeout. */
    private fun scannerRead(max: Int, timeoutMs: Int, interrupt: Boolean, result: MethodChannel.Result) {
        val c = scanConn ?: throw IllegalStateException("Scanner is not open")
        val ep = (if (interrupt) scanInt else scanIn) ?: run { result.success(ByteArray(0)); return }
        ioExecutor.execute {
            val buf = ByteArray(max)
            var total = 0
            // Read until a short packet ends the transfer or the buffer is full.
            val deadline = System.currentTimeMillis() + timeoutMs
            while (total < max) {
                val left = (deadline - System.currentTimeMillis()).toInt()
                if (left <= 0 && total == 0) break
                val n = c.bulkTransfer(ep, buf, total, minOf(CHUNK, max - total), maxOf(left, 50))
                if (n <= 0) break
                total += n
                if (n % ep.maxPacketSize != 0 || interrupt) break
            }
            val out = buf.copyOf(total)
            main.post { result.success(out) }
        }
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
