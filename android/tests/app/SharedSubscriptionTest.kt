package com.follow.clash.plugins

import java.net.URLDecoder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SharedSubscriptionTest {
    @Test
    fun `a shared address retains query escapes and certificate pin`() {
        val link = "https://example.test/s/a?token=a+b%2Fc&format=clash#vps2vpn-pin=sample"
        val wrapped = requireNotNull(sharedSubscription("  $link\n"))
        assertEquals("vps2vpn://install-config", wrapped.substringBefore('?'))
        assertEquals(link, URLDecoder.decode(wrapped.substringAfter("?url="), "UTF-8"))
    }

    @Test
    fun `install links keep their original parameters`() {
        for (scheme in listOf("vps2vpn", "clash", "clashmeta", "flclash")) {
            val link = "$scheme://install-config?url=https%3A%2F%2Fexample.test%2Fs&name=test"
            assertEquals(link, sharedSubscription(link))
        }
    }

    @Test
    fun `arbitrary shares never become import requests`() {
        for (text in listOf(
            null, "", "file:///tmp/sub", "content://example.test/config", "https:///bad",
            "https://example.test/a\nhttps://example.test/b", "https://example.test/%zz",
            "https://a@example.test", "clash://other?url=x", "https://example.test:99999/",
            "https://example.test/" + "a".repeat(16384),
        )) {
            assertNull(sharedSubscription(text))
        }
    }
}
