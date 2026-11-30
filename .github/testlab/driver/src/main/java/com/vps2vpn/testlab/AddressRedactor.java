package com.vps2vpn.testlab;

import java.net.InetAddress;
import java.net.UnknownHostException;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

final class AddressRedactor {
    private static final Pattern IPV6 = Pattern.compile(
            "(?<![0-9A-Za-z_])[0-9A-Fa-f:.]+(?:%[0-9A-Za-z_.~-]+)?(?![0-9A-Za-z_:])");

    private AddressRedactor() {}

    static String redact(String text) {
        Matcher matcher = IPV6.matcher(text);
        StringBuffer result = new StringBuffer();
        while (matcher.find()) {
            String candidate = matcher.group();
            String literal = candidate.replaceFirst("\\.+$", "");
            String bare = literal.split("%", 2)[0];
            String replacement = candidate;
            try {
                if (bare.indexOf(':') != bare.lastIndexOf(':')) {
                    // Brackets force numeric IPv6 parsing, with no hostname lookup.
                    InetAddress.getByName("[" + bare + "]");
                    replacement = "REDACTED" + candidate.substring(literal.length());
                }
            } catch (UnknownHostException invalid) {
            }
            matcher.appendReplacement(result, Matcher.quoteReplacement(replacement));
        }
        matcher.appendTail(result);
        return result.toString().replaceAll("\\b\\d{1,3}(\\.\\d{1,3}){3}\\b", "REDACTED");
    }
}
