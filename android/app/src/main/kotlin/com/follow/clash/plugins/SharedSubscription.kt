package com.follow.clash.plugins

import java.net.URI
import java.net.URLEncoder

internal fun sharedSubscription(text: String?): String? {
    val link = text?.trim()?.takeIf { it.length in 1..16384 } ?: return null
    val uri = try {
        URI(link)
    } catch (_: java.net.URISyntaxException) {
        return null
    }
    if (uri.host.isNullOrEmpty() || uri.rawUserInfo != null || uri.port > 65535) return null
    return when (uri.scheme?.lowercase()) {
        "http", "https" -> "vps2vpn://install-config?url=" + URLEncoder.encode(link, "UTF-8")
        "vps2vpn", "clash", "clashmeta", "flclash" ->
            link.takeIf { uri.host == "install-config" && !uri.rawQuery.isNullOrEmpty() }
        else -> null
    }
}
