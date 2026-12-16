package com.follow.clash.service

import java.net.Inet6Address
import java.net.InetAddress

internal class NetworkProperties(servers: List<String>, addresses: List<InetAddress> = emptyList()) {
    val dns = servers.distinct()

    // Keep IPv6 privacy address rotations on one /64 from interrupting active streams.
    val sources = addresses.asSequence()
        .filterNot { it.isLinkLocalAddress || it.isLoopbackAddress || it.isAnyLocalAddress || it.isMulticastAddress }
        .map { if (it is Inet6Address) InetAddress.getByAddress(it.address.apply { fill(0, 8) }) else it }
        .toSet()
    val dualStack = sources.any { it is Inet6Address } && sources.any { it !is Inet6Address }
}

internal data class NetworkQuality(
    val transportPriority: Int,
    val validated: Boolean,
    val captive: Boolean,
    val vpn: Boolean,
    val suspended: Boolean = false,
)

internal data class NetworkChange(val dns: List<String>?, val reset: Boolean)

// One instance per observer looper. Network callbacks can arrive before DNS is
// ready, and validation can change without a change to the link properties.
internal class NetworkSelection<N : Any> {
    private class Link {
        var quality: NetworkQuality? = null
        var properties: NetworkProperties? = null
        var blocked = false
        var losingUntil = 0L
    }

    private val links = linkedMapOf<N, Link>()
    private var current: N? = null
    private var currentDns = emptyList<String>()
    private var sourceBaseline = emptySet<InetAddress>()
    private var disconnected = false

    fun available(network: N) {
        links.getOrPut(network) { Link() }
    }

    fun contains(network: N) = network in links

    fun lost(network: N) {
        links.remove(network)
        if (network == current) disconnected = true
    }

    fun quality(network: N, value: NetworkQuality) {
        links[network]?.quality = value
    }

    fun properties(network: N, value: NetworkProperties) {
        links[network]?.properties = value
    }

    fun blocked(network: N, value: Boolean) {
        links[network]?.blocked = value
    }

    fun losing(network: N, until: Long) {
        links[network]?.losingUntil = until
    }

    // Before API 26 availability did not guarantee both initial callbacks.
    fun fillMissing(network: N, quality: () -> NetworkQuality?, properties: () -> NetworkProperties?) {
        val link = links[network] ?: return
        if (link.quality == null) link.quality = quality()
        if (link.properties == null) link.properties = properties()
    }

    fun select(now: Long): NetworkChange {
        // A usable DNS source beats a newly announced link. Keep the only
        // unvalidated link (validation checks may be unreachable) and still
        // track handovers on networks without DNS for custom resolvers.
        val preferred = links.entries
            .filter { (network, link) ->
                val quality = link.quality ?: return@filter false
                !link.blocked && !quality.vpn && link.properties != null &&
                    (!quality.suspended || network == current)
            }
            .minWithOrNull(
                compareBy<Map.Entry<N, Link>> { it.value.quality!!.suspended }
                    .thenBy { it.value.properties!!.dns.isEmpty() }
                    .thenBy { it.value.quality!!.captive }
                    .thenBy { !it.value.quality!!.validated }
                    .thenBy { it.value.losingUntil > now }
                    .thenBy { it.value.quality!!.transportPriority }
                    .thenBy { it.key != current },
            )
        val properties = preferred?.value?.properties
        val dns = properties?.dns.orEmpty()
        val changedDns = dns.takeIf { it != currentDns }
        currentDns = dns

        val next = preferred?.key
        if (next == null) {
            if (current != null) disconnected = true
            current = null
            return NetworkChange(changedDns, reset = false)
        }
        // Recheck on recovery, even when the OS reuses the same network or
        // DNS addresses. A first registration has no stale sockets to close.
        val sources = properties?.sources.orEmpty()
        val replaced = sourceBaseline.isNotEmpty() && sources.isNotEmpty() && sources.none { it in sourceBaseline }
        val reset = disconnected || (current != null && current != next) || replaced
        // On A → A+B → B, adding B must not erase the evidence that sockets used A.
        sourceBaseline = when {
            reset || sourceBaseline.isEmpty() -> sources
            sources.isEmpty() -> sourceBaseline
            properties?.dualStack == true || sources.size == 1 -> sources
            sources.containsAll(sourceBaseline) -> sourceBaseline
            else -> sourceBaseline.intersect(sources)
        }
        disconnected = false
        current = next
        return NetworkChange(changedDns, reset)
    }
}
