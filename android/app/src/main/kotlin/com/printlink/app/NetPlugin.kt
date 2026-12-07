package com.printlink.app

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.util.ArrayDeque

/**
 * Network printer discovery (DNS-SD via NsdManager) and Wi-Fi helpers.
 *
 * Method channel "printlink/net", event channel "printlink/net_events"
 * (listen with {types: [...]} to browse; cancel to stop).
 */
class NetPlugin(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val TAG = "PrintLinkNet"
        private const val RESOLVE_TIMEOUT_MS = 8000L
    }

    private val nsd = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val main = Handler(Looper.getMainLooper())
    private val methodChannel = MethodChannel(messenger, "printlink/net")
    private val eventChannel = EventChannel(messenger, "printlink/net_events")

    private var sink: EventChannel.EventSink? = null
    private val listeners = mutableListOf<NsdManager.DiscoveryListener>()
    private val queue = ArrayDeque<NsdServiceInfo>()
    private val seen = mutableSetOf<String>()
    private var resolving: NsdServiceInfo? = null
    private var generation = 0

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
    }

    fun dispose() {
        stopAll()
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
    }

    // ----------------------------------------------------------- methods

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "wifiState" -> result.success(wifiState())
                "preferWifi" -> result.success(preferWifi(call.argument<Boolean>("on") ?: true))
                "openWifiSettings" -> {
                    val i = if (Build.VERSION.SDK_INT >= 29) Intent(Settings.Panel.ACTION_WIFI)
                    else Intent(Settings.ACTION_WIFI_SETTINGS)
                    i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(i)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            Log.e(TAG, "${call.method} failed", e)
            result.error("NET_ERROR", e.message ?: e.toString(), null)
        }
    }

    private fun wifiNetwork(): Network? {
        @Suppress("DEPRECATION")
        for (n in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(n) ?: continue
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return n
        }
        return null
    }

    private fun wifiState(): Map<String, Any?> {
        val n = wifiNetwork() ?: return mapOf("connected" to false)
        val caps = cm.getNetworkCapabilities(n)
        val lp = cm.getLinkProperties(n)
        val v4 = lp?.linkAddresses?.firstOrNull { it.address is Inet4Address }
        return mapOf(
            "connected" to true,
            "ip" to v4?.address?.hostAddress,
            "prefix" to (v4?.prefixLength ?: 24),
            "internet" to (caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true),
        )
    }

    /**
     * When Wi-Fi has no internet (a printer's Wi-Fi Direct network) Android
     * keeps mobile data as the default route; bind this app to Wi-Fi so
     * local printer addresses are reachable.
     */
    private fun preferWifi(on: Boolean): Boolean {
        if (!on) {
            cm.bindProcessToNetwork(null)
            return true
        }
        val wifi = wifiNetwork() ?: run { cm.bindProcessToNetwork(null); return false }
        val active = cm.activeNetwork
        return if (active != null && active != wifi) cm.bindProcessToNetwork(wifi)
        else { cm.bindProcessToNetwork(null); true }
    }

    // ------------------------------------------------------------ browse

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        stopAll()
        sink = events
        val gen = ++generation
        @Suppress("UNCHECKED_CAST")
        val types = ((arguments as? Map<String, Any?>)?.get("types") as? List<String>)
            ?: listOf("_ipp._tcp")
        for (t in types) {
            val l = object : NsdManager.DiscoveryListener {
                override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                    Log.w(TAG, "discovery $serviceType failed: $errorCode")
                }
                override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
                override fun onDiscoveryStarted(serviceType: String) {}
                override fun onDiscoveryStopped(serviceType: String) {}
                override fun onServiceLost(info: NsdServiceInfo) {}
                override fun onServiceFound(info: NsdServiceInfo) {
                    main.post {
                        if (gen != generation) return@post
                        val key = "${info.serviceType}|${info.serviceName}"
                        if (!seen.add(key)) return@post
                        queue.add(info)
                        pump(gen)
                    }
                }
            }
            try {
                nsd.discoverServices(t, NsdManager.PROTOCOL_DNS_SD, l)
                listeners.add(l)
            } catch (e: Exception) {
                Log.w(TAG, "discoverServices $t", e)
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        stopAll()
        sink = null
    }

    private fun stopAll() {
        generation++
        for (l in listeners) try { nsd.stopServiceDiscovery(l) } catch (_: Exception) {}
        listeners.clear()
        queue.clear()
        seen.clear()
        resolving = null
    }

    /** NsdManager resolves one service at a time (before Android 14). */
    private fun pump(gen: Int) {
        if (resolving != null || gen != generation) return
        val info = queue.poll() ?: return
        resolving = info
        var done = false
        val timeout = Runnable {
            if (!done && resolving === info) { done = true; resolving = null; pump(gen) }
        }
        main.postDelayed(timeout, RESOLVE_TIMEOUT_MS)
        @Suppress("DEPRECATION")
        nsd.resolveService(info, object : NsdManager.ResolveListener {
            override fun onResolveFailed(si: NsdServiceInfo, errorCode: Int) {
                main.post {
                    if (done) return@post
                    done = true
                    main.removeCallbacks(timeout)
                    resolving = null
                    if (errorCode == NsdManager.FAILURE_ALREADY_ACTIVE && gen == generation) {
                        main.postDelayed({ queue.add(info); pump(gen) }, 300)
                    } else pump(gen)
                }
            }

            override fun onServiceResolved(si: NsdServiceInfo) {
                main.post {
                    if (done) return@post
                    done = true
                    main.removeCallbacks(timeout)
                    resolving = null
                    if (gen == generation) emit(si)
                    pump(gen)
                }
            }
        })
    }

    private fun emit(si: NsdServiceInfo) {
        val addrs = if (Build.VERSION.SDK_INT >= 34) si.hostAddresses else listOfNotNull(@Suppress("DEPRECATION") si.host)
        val addr = addrs.firstOrNull { it is Inet4Address } ?: addrs.firstOrNull() ?: return
        val txt = mutableMapOf<String, String>()
        for ((k, v) in si.attributes) txt[k] = v?.toString(Charsets.UTF_8) ?: ""
        sink?.success(mapOf(
            "serviceType" to si.serviceType.trim('.'),
            "name" to si.serviceName,
            "host" to (addr.hostAddress ?: return).substringBefore('%'),
            "port" to si.port,
            "txt" to txt,
        ))
    }
}
