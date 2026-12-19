package com.follow.clash.service.models

import com.follow.clash.common.AccessControlMode
import com.google.gson.JsonParser
import java.net.Inet4Address
import java.net.Inet6Address
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

private fun optionsWithRoutes(routeAddress: List<String>) = VpnOptions(
    enable = true,
    port = 7890,
    ipv6 = true,
    dnsHijacking = false,
    accessControlProps = AccessControlProps(
        enable = false,
        mode = AccessControlMode.ACCEPT_SELECTED,
        acceptList = emptyList(),
        rejectList = emptyList(),
    ),
    allowBypass = false,
    systemProxy = true,
    bypassDomain = emptyList(),
    stack = "gvisor",
    routeAddress = routeAddress,
)

class ToCIDRTest {
    @Test
    fun `parses an IPv4 network`() {
        val cidr = "192.168.1.0/24".toCIDR()

        assertTrue(cidr.address is Inet4Address)
        assertEquals("192.168.1.0", cidr.address.hostAddress)
        assertEquals(24, cidr.prefixLength)
    }

    @Test
    fun `parses an IPv6 network`() {
        val cidr = "fd00::/8".toCIDR()

        assertTrue(cidr.address is Inet6Address)
        assertEquals(8, cidr.prefixLength)
    }

    @Test
    fun `accepts the boundary prefix lengths`() {
        assertEquals(0, "0.0.0.0/0".toCIDR().prefixLength)
        assertEquals(32, "10.0.0.1/32".toCIDR().prefixLength)
        assertEquals(0, "::/0".toCIDR().prefixLength)
        assertEquals(128, "fd00::1/128".toCIDR().prefixLength)
    }

    @Test
    fun `rejects an address without a prefix`() {
        val error = assertThrows(IllegalArgumentException::class.java) {
            "192.168.1.0".toCIDR()
        }
        assertTrue(error.message!!.contains("Invalid CIDR format"))
    }

    @Test
    fun `rejects an address with too many segments`() {
        assertThrows(IllegalArgumentException::class.java) {
            "192.168.1.0/24/8".toCIDR()
        }
    }

    @Test
    fun `rejects a non-numeric prefix`() {
        val error = assertThrows(IllegalArgumentException::class.java) {
            "192.168.1.0/abc".toCIDR()
        }
        assertTrue(error.message!!.contains("Invalid prefix length"))
    }

    @Test
    fun `rejects an IPv4 prefix above 32`() {
        assertThrows(IllegalArgumentException::class.java) {
            "192.168.1.0/33".toCIDR()
        }
    }

    @Test
    fun `rejects an IPv6 prefix above 128`() {
        assertThrows(IllegalArgumentException::class.java) {
            "fd00::/129".toCIDR()
        }
    }

    @Test
    fun `rejects a negative prefix`() {
        assertThrows(IllegalArgumentException::class.java) {
            "192.168.1.0/-1".toCIDR()
        }
    }
}

class RouteAddressTest {
    @Test
    fun `only an unconfigured plan installs defaults for both families`() {
        val installed = mutableListOf<Pair<Int, Int>>()
        optionsWithRoutes(emptyList()).installRoutes(true) { address, prefix ->
            installed.add(address.address.size to prefix)
        }
        assertEquals(listOf(4 to 0, 16 to 0), installed)
        installed.clear()
        optionsWithRoutes(emptyList()).installRoutes(false) { address, prefix ->
            installed.add(address.address.size to prefix)
        }
        assertEquals(listOf(4 to 0), installed)
    }

    @Test
    fun `IPv6-only routes require a working IPv6 address and never add IPv4`() {
        val options = optionsWithRoutes(listOf("2001:db8::/32"))
        for (enabled in listOf(false, true)) {
            assertThrows(IllegalArgumentException::class.java) {
                options.copy(ipv6 = enabled).installRoutes(false) { _, _ -> error("unexpected fallback") }
            }
        }
        val installed = mutableListOf<Pair<Int, Int>>()
        options.installRoutes(true) { address, prefix -> installed.add(address.address.size to prefix) }
        assertEquals(listOf(16 to 32), installed)
    }

    @Test
    fun `a dual stack plan keeps its IPv4 routes when IPv6 is unavailable`() {
        val installed = mutableListOf<Pair<Int, Int>>()
        optionsWithRoutes(listOf("192.0.2.0/24", "2001:db8::/32")).installRoutes(false) { address, prefix ->
            installed.add(address.address.size to prefix)
        }
        assertEquals(listOf(4 to 24), installed)
    }

    @Test
    fun `a rejected explicit route never retries with a wider prefix`() {
        val attempted = mutableListOf<Int>()
        assertThrows(IllegalArgumentException::class.java) {
            optionsWithRoutes(listOf("192.0.2.0/24")).installRoutes(false) { _, prefix ->
                attempted.add(prefix)
                throw IllegalArgumentException("route refused")
            }
        }
        assertEquals(listOf(24), attempted)
        assertThrows(IllegalArgumentException::class.java) {
            optionsWithRoutes(listOf("bad")).installRoutes(false) { _, _ -> error("unexpected route") }
        }
    }

    @Test
    fun `only includes IPv6 routes with a working IPv6 address`() {
        val options = optionsWithRoutes(
            listOf("192.168.1.0/24", "fd00::/8", "10.0.0.0/8", "2000::/3"),
        )

        val ipv4 = options.routesForTunnel(false)
        val both = options.routesForTunnel(true)

        assertEquals(2, ipv4.size)
        assertEquals(4, both.size)
        assertTrue(ipv4.all { it.address is Inet4Address })
        assertEquals(2, both.count { it.address is Inet6Address })
    }

    @Test
    fun `returns empty lists for an empty route list`() {
        val options = optionsWithRoutes(emptyList())

        assertTrue(options.routesForTunnel(false).isEmpty())
        assertTrue(options.routesForTunnel(true).isEmpty())
    }

    @Test
    fun `preserves the configured order within a family`() {
        val options = optionsWithRoutes(
            listOf("10.0.0.0/8", "fd00::/8", "192.168.0.0/16"),
        )

        assertEquals(
            listOf(8, 16),
            options.routesForTunnel(false).map { it.prefixLength },
        )
    }

    @Test
    fun `propagates a malformed entry instead of silently dropping it`() {
        val options = optionsWithRoutes(listOf("192.168.1.0/24", "not-a-cidr"))

        assertThrows(IllegalArgumentException::class.java) {
            options.routesForTunnel(false)
        }
    }
}

class TunOptionsTest {
    @Test
    fun `an unset mtu falls back to the core default`() {
        assertEquals(9000, optionsWithRoutes(emptyList()).tunMtu)
        assertEquals(1400, optionsWithRoutes(emptyList()).copy(mtu = 1400).tunMtu)
    }

    @Test
    fun `hands the core the mtu the builder was given`() {
        val options = optionsWithRoutes(emptyList()).copy(congestionController = "bbr")

        val json = JsonParser.parseString(options.tunOptions).asJsonObject

        assertEquals(9000, json["mtu"].asInt)
        assertEquals("bbr", json["congestion-controller"].asString)
    }

    @Test
    fun `a state saved before the options existed still encodes`() {
        val options = optionsWithRoutes(emptyList()).copy(congestionController = null)

        val json = JsonParser.parseString(options.tunOptions).asJsonObject

        assertEquals("", json["congestion-controller"].asString)
    }
}
