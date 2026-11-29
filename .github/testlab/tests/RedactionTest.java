package com.vps2vpn.testlab;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.List;

public final class RedactionTest {
    public static void main(String[] args) throws Exception {
        String subscription = "https://example.com/s/REDACTED?format=clash&client=fixture";
        List<String> secrets = Arrays.asList(subscription, "example.com");
        for (String input : Arrays.asList(
                subscription,
                subscription.replace("&", "&amp;"),
                subscription.replace("&", "&#38;"),
                subscription.replace("&", "&#x26;"),
                subscription.replace("s", "&#115;"))) {
            String actual = Redaction.scrub("NOTE  " + input, secrets);
            if (!actual.equals("NOTE  <hidden>")) {
                throw new AssertionError("subscription must be hidden after XML entity decoding");
            }
        }
        String label = Redaction.scrub("Connected &amp; ready", secrets);
        if (!label.equals("Connected & ready")) {
            throw new AssertionError("ordinary labels should remain readable");
        }
        String malformed = "literal &#not-a-number; &#x110000; &#999999999999;";
        if (!Redaction.scrub(malformed, secrets).equals(malformed)) {
            throw new AssertionError("invalid entities should remain literal");
        }
        String literal = subscription + "&note=&amp;";
        for (String input : Arrays.asList(literal, literal.replace("&", "&amp;"))) {
            if (!Redaction.scrub(input, Arrays.asList(literal)).equals("<hidden>")) {
                throw new AssertionError("subscriptions containing literal entities must remain hidden");
            }
        }
        int cases = 9;
        for (String line : Files.readAllLines(Path.of(args[0]), StandardCharsets.UTF_8)) {
            String[] parts = line.split("\t", -1);
            if (parts.length != 2) throw new AssertionError("invalid fixture");
            for (String input : Arrays.asList(parts[0], parts[0].replace(":", "&#58;"))) {
                if (!Redaction.scrub(input, secrets).equals(parts[1])) {
                    throw new AssertionError("address redaction must follow XML decoding in case " + cases);
                }
                cases++;
            }
        }
        String combined = subscription.replace("&", "&amp;")
                + " | [2001&#58;db8&#58;&#58;1] | 12&#58;34&#58;56";
        if (!Redaction.scrub(combined, secrets).equals("<hidden> | [REDACTED] | 12:34:56")) {
            throw new AssertionError("credentials and addresses must be hidden in the same decoded label");
        }
        System.out.println((cases + 1) + " redaction cases passed");
    }
}
