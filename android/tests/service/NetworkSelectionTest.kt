package com.follow.clash.service

import org.junit.Assert.assertEquals
import org.junit.Test
import java.net.InetAddress

class NetworkSelectionTest {
    private val links = NetworkSelection<String>()
    private val wifi = NetworkQuality(0, validated = true, captive = false, vpn = false)
    private val mobile = wifi.copy(transportPriority = 4)
    private val mobileDns = listOf("192.0.2.1:53")
    private val wifiDns = listOf("192.0.2.2:53", "[2001:db8::2]:53")
    private val unchanged = NetworkChange(null, reset = false)

    private fun join(name: String, quality: NetworkQuality, dns: List<String>) {
        links.available(name)
        links.quality(name, quality)
        links.properties(name, NetworkProperties(dns))
    }

    private fun addresses(vararg ips: String) = NetworkProperties(wifiDns, ips.map(InetAddress::getByName))

    @Test
    fun `replacing the only usable address with unchanged DNS resets once`() {
        links.available("wifi")
        links.fillMissing("wifi", { wifi }, { addresses("192.0.2.90", "fe80::1") })
        assertEquals(NetworkChange(wifiDns, reset = false), links.select(0))
        links.properties("wifi", addresses("fe80::1"))
        assertEquals(unchanged, links.select(1))
        links.properties("wifi", addresses("192.0.2.91", "fe80::1"))
        assertEquals(NetworkChange(null, reset = true), links.select(2))
        links.properties("wifi", addresses("192.0.2.91", "fe80::1"))
        assertEquals(unchanged, links.select(3))
    }

    @Test
    fun `privacy rotation and overlapping addresses preserve sockets until the last source changes`() {
        join("wifi", wifi, wifiDns)
        links.properties("wifi", addresses("2001:db8::1"))
        assertEquals(NetworkChange(wifiDns, reset = false), links.select(0))
        links.properties("wifi", addresses("2001:db8::2"))
        assertEquals(unchanged, links.select(1))
        links.properties("wifi", addresses("192.0.2.91", "2001:db8::2"))
        assertEquals(unchanged, links.select(2))
        links.properties("wifi", addresses("192.0.2.91", "2001:db8:1::1"))
        assertEquals(unchanged, links.select(3))
        links.properties("wifi", addresses("2001:db8:2::1"))
        assertEquals(NetworkChange(null, reset = true), links.select(4))
    }

    @Test
    fun `standby and coalesced address changes do not disrupt the current network`() {
        join("wifi", wifi, wifiDns)
        links.properties("wifi", addresses("192.0.2.90"))
        assertEquals(NetworkChange(wifiDns, reset = false), links.select(0))
        join("cell", mobile, mobileDns)
        links.properties("cell", addresses("192.0.2.91"))
        links.properties("wifi", addresses("192.0.2.92"))
        links.properties("wifi", addresses("192.0.2.90"))
        assertEquals(unchanged, links.select(1))
        links.lost("wifi")
        assertEquals(NetworkChange(null, reset = true), links.select(2))
        assertEquals(unchanged, links.select(3))
    }

    @Test
    fun `staged address replacement resets once after the last original source leaves`() {
        join("wifi", wifi, wifiDns)
        links.properties("wifi", addresses("192.0.2.90"))
        assertEquals(NetworkChange(wifiDns, reset = false), links.select(0))
        links.properties("wifi", addresses("192.0.2.90", "192.0.2.91"))
        assertEquals(unchanged, links.select(1))
        links.properties("wifi", addresses("192.0.2.91", "192.0.2.90"))
        assertEquals(unchanged, links.select(2))
        links.properties("wifi", addresses("192.0.2.91"))
        assertEquals(NetworkChange(null, reset = true), links.select(3))
        assertEquals(unchanged, links.select(4))
        links.properties("wifi", addresses("192.0.2.91", "192.0.2.92"))
        assertEquals(unchanged, links.select(5))
        links.properties("wifi", addresses("192.0.2.91"))
        assertEquals(unchanged, links.select(6))
    }

    @Test
    fun `overlapping IPv6 prefixes keep the original prefix through privacy rotation`() {
        join("wifi", wifi, wifiDns)
        links.properties("wifi", addresses("2001:db8:1::1"))
        assertEquals(NetworkChange(wifiDns, reset = false), links.select(0))
        links.properties("wifi", addresses("2001:db8:1::2", "2001:db8:2::1"))
        assertEquals(unchanged, links.select(1))
        links.properties("wifi", addresses("2001:db8:1::3", "2001:db8:2::2"))
        assertEquals(unchanged, links.select(2))
        links.properties("wifi", addresses("2001:db8:2::3"))
        assertEquals(NetworkChange(null, reset = true), links.select(3))
        assertEquals(unchanged, links.select(4))
    }

    @Test
    fun `a surviving family protects connections while the other family is replaced`() {
        join("wifi", wifi, wifiDns)
        links.properties("wifi", addresses("192.0.2.90", "2001:db8:1::1"))
        assertEquals(NetworkChange(wifiDns, reset = false), links.select(0))
        links.properties("wifi", addresses("192.0.2.90", "192.0.2.91", "2001:db8:1::1"))
        assertEquals(unchanged, links.select(1))
        links.properties("wifi", addresses("192.0.2.91", "2001:db8:1::1"))
        assertEquals(unchanged, links.select(2))
        links.properties("wifi", addresses("192.0.2.91"))
        assertEquals(unchanged, links.select(3))
    }

    private fun startMobile() {
        join("cell", mobile, mobileDns)
        assertEquals(NetworkChange(mobileDns, reset = false), links.select(0))
    }

    @Test
    fun `wifi waits for DNS and validation before replacing working cellular DNS`() {
        startMobile()
        links.available("wifi")
        assertEquals(unchanged, links.select(1))
        links.quality("wifi", wifi)
        assertEquals(unchanged, links.select(2))
        links.quality("wifi", wifi.copy(validated = false))
        links.properties("wifi", NetworkProperties(wifiDns))
        assertEquals(unchanged, links.select(3))
        links.quality("wifi", wifi)
        assertEquals(NetworkChange(wifiDns, reset = true), links.select(4))
        links.quality("wifi", wifi.copy(validated = false))
        assertEquals(NetworkChange(mobileDns, reset = true), links.select(5))
    }

    @Test
    fun `only unvalidated link is usable but a portal loses to another unvalidated link`() {
        join("wifi", wifi.copy(validated = false), wifiDns)
        assertEquals(NetworkChange(wifiDns, reset = false), links.select(0))
        join("cell", mobile.copy(validated = false), mobileDns)
        links.quality("wifi", wifi.copy(validated = false, captive = true))
        assertEquals(NetworkChange(mobileDns, reset = true), links.select(1))
    }

    @Test
    fun `blocked status survives capability changes and a VPN never provides system DNS`() {
        startMobile()
        join("vpn", wifi.copy(vpn = true), wifiDns)
        join("wifi", wifi, wifiDns)
        links.blocked("wifi", true)
        links.quality("wifi", wifi)
        assertEquals(unchanged, links.select(1))
        links.blocked("wifi", false)
        assertEquals(NetworkChange(wifiDns, reset = true), links.select(2))
        links.lost("cell")
        links.blocked("wifi", true)
        assertEquals(NetworkChange(emptyList(), reset = false), links.select(3))
        links.blocked("wifi", false)
        assertEquals(NetworkChange(wifiDns, reset = true), links.select(4))
    }

    @Test
    fun `lost callbacks cannot resurrect a network and same handle recovery resets once`() {
        startMobile()
        links.lost("cell")
        links.properties("cell", NetworkProperties(mobileDns))
        links.quality("cell", mobile)
        assertEquals(NetworkChange(emptyList(), reset = false), links.select(1))
        assertEquals(unchanged, links.select(2))
        join("cell", mobile, mobileDns)
        assertEquals(NetworkChange(mobileDns, reset = true), links.select(3))
        assertEquals(unchanged, links.select(4))
    }

    @Test
    fun `loss and reuse inside one coalesced burst still reset old sockets`() {
        startMobile()
        links.lost("cell")
        join("cell", mobile, mobileDns)
        assertEquals(NetworkChange(null, reset = true), links.select(1))
    }

    @Test
    fun `changed DNS on the same link does not close app sockets`() {
        startMobile()
        links.properties("cell", NetworkProperties(wifiDns + wifiDns))
        assertEquals(NetworkChange(wifiDns, reset = false), links.select(1))
        links.properties("cell", NetworkProperties(wifiDns))
        assertEquals(unchanged, links.select(2))
    }

    @Test
    fun `different network with same DNS resets exactly once and ties keep the current network`() {
        startMobile()
        join("other", mobile, mobileDns)
        assertEquals(unchanged, links.select(1))
        links.losing("cell", 10)
        assertEquals(NetworkChange(null, reset = true), links.select(2))
        assertEquals(unchanged, links.select(11))
    }

    @Test
    fun `a delayed losing check uses the latest deadline after sleep`() {
        startMobile()
        join("wifi", wifi, wifiDns)
        links.losing("wifi", 10)
        links.losing("wifi", 20)
        assertEquals(unchanged, links.select(11))
        assertEquals(NetworkChange(wifiDns, reset = true), links.select(21))
    }

    @Test
    fun `a network without DNS can still recover custom resolver connections`() {
        join("wifi", wifi, emptyList())
        assertEquals(unchanged, links.select(0))
        links.lost("wifi")
        assertEquals(unchanged, links.select(1))
        join("cell", mobile, emptyList())
        assertEquals(NetworkChange(null, reset = true), links.select(2))
    }

    @Test
    fun `recovery waits for link properties before starting new probes`() {
        startMobile()
        links.lost("cell")
        links.available("wifi")
        links.quality("wifi", wifi)
        assertEquals(NetworkChange(emptyList(), reset = false), links.select(1))
        links.properties("wifi", NetworkProperties(wifiDns))
        assertEquals(NetworkChange(wifiDns, reset = true), links.select(2))
    }

    @Test
    fun `paused mobile yields to working unvalidated wifi and resumes once`() {
        startMobile()
        join("wifi", wifi.copy(validated = false), wifiDns)
        assertEquals(unchanged, links.select(1))
        links.quality("cell", mobile.copy(suspended = true))
        assertEquals(NetworkChange(wifiDns, reset = true), links.select(2))
        links.quality("cell", mobile.copy(suspended = true))
        assertEquals(unchanged, links.select(3))
        links.quality("cell", mobile)
        assertEquals(NetworkChange(mobileDns, reset = true), links.select(4))
        assertEquals(unchanged, links.select(5))
    }

    @Test
    fun `empty standby DNS cannot clear a paused link before the standby is ready`() {
        startMobile()
        links.quality("cell", mobile.copy(suspended = true))
        join("wifi", wifi.copy(validated = false, captive = true), emptyList())
        assertEquals(unchanged, links.select(1))
        links.quality("wifi", wifi)
        assertEquals(unchanged, links.select(2))
        join("wifi", wifi, wifiDns)
        assertEquals(NetworkChange(wifiDns, reset = true), links.select(3))
        assertEquals(unchanged, links.select(4))
    }

    @Test
    fun `a blocked paused link still yields to the only network without DNS`() {
        startMobile()
        links.quality("cell", mobile.copy(suspended = true))
        join("wifi", wifi, emptyList())
        links.blocked("cell", true)
        assertEquals(NetworkChange(emptyList(), reset = true), links.select(1))
        assertEquals(unchanged, links.select(2))
    }

    @Test
    fun `a suspended link without DNS yields to an active link without DNS`() {
        join("cell", mobile, emptyList())
        assertEquals(unchanged, links.select(0))
        links.quality("cell", mobile.copy(suspended = true))
        join("wifi", wifi, emptyList())
        assertEquals(NetworkChange(null, reset = true), links.select(1))
        assertEquals(unchanged, links.select(2))
    }

    @Test
    fun `brief suspension alone preserves connections but does not override a block`() {
        startMobile()
        links.quality("cell", mobile.copy(suspended = true))
        join("wifi", wifi.copy(suspended = true), wifiDns)
        assertEquals(unchanged, links.select(1))
        links.quality("cell", mobile)
        assertEquals(unchanged, links.select(2))
        links.quality("cell", mobile.copy(suspended = true))
        links.blocked("cell", true)
        assertEquals(NetworkChange(emptyList(), reset = false), links.select(3))
        links.blocked("cell", false)
        assertEquals(unchanged, links.select(4))
        links.quality("cell", mobile)
        assertEquals(NetworkChange(mobileDns, reset = true), links.select(5))
    }

    @Test
    fun `a newly announced suspended network must resume before supplying DNS`() {
        join("wifi", wifi.copy(suspended = true), wifiDns)
        assertEquals(unchanged, links.select(0))
        startMobile()
        links.quality("wifi", wifi)
        assertEquals(NetworkChange(wifiDns, reset = true), links.select(1))
        links.quality("wifi", wifi.copy(suspended = true))
        assertEquals(NetworkChange(mobileDns, reset = true), links.select(2))
    }

    @Test
    fun `older Android can seed state without overwriting callbacks`() {
        links.available("wifi")
        links.fillMissing("wifi", { wifi }, { NetworkProperties(wifiDns) })
        assertEquals(NetworkChange(wifiDns, reset = false), links.select(0))
        links.fillMissing("wifi", { error("quality already received") }, { error("DNS already received") })
        assertEquals(unchanged, links.select(1))
    }
}
