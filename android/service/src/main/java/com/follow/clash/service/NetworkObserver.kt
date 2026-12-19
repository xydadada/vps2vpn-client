package com.follow.clash.service

import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkCapabilities.TRANSPORT_SATELLITE
import android.net.NetworkCapabilities.TRANSPORT_USB
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import androidx.core.content.getSystemService
import com.follow.clash.common.GlobalState
import com.follow.clash.core.Core
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress

// Outlives every service run: the Core also tests delays and updates providers
// while stopped, and a system nameserver has no upstream until DNS arrives here.
object NetworkObserver {
    private val selection = NetworkSelection<Network>()
    private val connectivity by lazy {
        GlobalState.application.getSystemService<ConnectivityManager>()
    }
    private val handler by lazy {
        Handler(HandlerThread("NetworkObserve").apply { start() }.looper)
    }
    private var started = false
    private var updatePending = false

    private val request = NetworkRequest.Builder().apply {
        addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
        addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            addCapability(NetworkCapabilities.NET_CAPABILITY_FOREGROUND)
        }
        addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
    }.build()

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            observe {
                selection.available(network)
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                    selection.fillMissing(
                        network,
                        { connectivity?.getNetworkCapabilities(network)?.quality() },
                        { connectivity?.getLinkProperties(network)?.snapshot() },
                    )
                }
            }
        }

        override fun onLosing(network: Network, maxMsToLive: Int) {
            val until = SystemClock.elapsedRealtime() + maxMsToLive
            observe {
                selection.losing(network, until)
                if (maxMsToLive > 0) {
                    // Re-evaluate the latest state, even if another callback
                    // or a second losing notification has arrived since.
                    handler.postDelayed({
                        if (selection.contains(network)) updateDns()
                    }, maxMsToLive.toLong() + 50)
                }
            }
        }

        override fun onLost(network: Network) {
            observe { selection.lost(network) }
        }

        override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
            val properties = linkProperties.snapshot()
            observe { selection.properties(network, properties) }
        }

        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
            val quality = capabilities.quality()
            observe { selection.quality(network, quality) }
        }

        override fun onBlockedStatusChanged(network: Network, blocked: Boolean) {
            observe { selection.blocked(network, blocked) }
        }
    }

    // Confine all state and Core calls to this worker. Coalesce bursts without
    // letting frequent capability changes postpone a handover indefinitely.
    private fun observe(change: () -> Unit) {
        handler.post {
            change()
            if (!updatePending) {
                updatePending = true
                handler.postDelayed({
                    updatePending = false
                    updateDns()
                }, DNS_UPDATE_DELAY_MILLIS)
            }
        }
    }

    @Synchronized
    fun start() {
        if (started) return
        runCatching { requireNotNull(connectivity).registerNetworkCallback(request, callback) }
            .onSuccess { started = true }
            .onFailure { error -> GlobalState.log("Unable to observe networks: $error") }
    }

    private fun updateDns() {
        val change = selection.select(SystemClock.elapsedRealtime())
        change.dns?.let { Core.updateDNS(it.joinToString(",")) }
        if (change.reset) Core.resetNetwork()
    }
}

private fun NetworkCapabilities.quality() = NetworkQuality(
    transportPriority = when {
        hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> 0
        hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> 1
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && hasTransport(TRANSPORT_USB) -> 2
        hasTransport(NetworkCapabilities.TRANSPORT_BLUETOOTH) -> 3
        hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> 4
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM &&
            hasTransport(TRANSPORT_SATELLITE) -> 5

        else -> 20
    },
    validated = hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
    captive = hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL),
    vpn = hasTransport(NetworkCapabilities.TRANSPORT_VPN),
    suspended = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
        !hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_SUSPENDED),
)

private const val DNS_PORT = 53
private const val DNS_UPDATE_DELAY_MILLIS = 200L

private fun LinkProperties.snapshot() = NetworkProperties(
    dnsServers.map { it.asSocketAddressText(DNS_PORT) },
    linkAddresses.map { it.address },
)

private fun InetAddress.asSocketAddressText(port: Int): String = when (this) {
    is Inet6Address -> "[$hostAddress]:$port"
    is Inet4Address -> "$hostAddress:$port"
    else -> error("Unsupported address type: ${javaClass.name}")
}
