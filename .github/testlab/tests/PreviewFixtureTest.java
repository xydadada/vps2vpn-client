package com.vps2vpn.testlab;

import java.io.IOException;
import java.net.Socket;
import java.net.URI;
import java.nio.charset.StandardCharsets;

public final class PreviewFixtureTest {
    private static final String CONNECT = "CONNECT 192.0.2.1:18081 HTTP/1.1\r\n\r\n";
    private static final String GET = "GET /android-check HTTP/1.1\r\nHost: 192.0.2.1:18081\r\n\r\n";
    private static final String MARKER = "HTTP/1.1 204 No Content\r\nX-Check: android-upstream\r\n";

    private static String send(URI uri, String request) throws IOException {
        try (Socket socket = new Socket(uri.getHost(), uri.getPort())) {
            socket.setSoTimeout(3000);
            socket.getOutputStream().write(request.getBytes(StandardCharsets.US_ASCII));
            socket.shutdownOutput();
            return new String(socket.getInputStream().readAllBytes(), StandardCharsets.US_ASCII);
        }
    }

    private static void check(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }

    public static void main(String[] args) throws IOException {
        try (PreviewFixture fixture = new PreviewFixture()) {
            URI uri = URI.create(fixture.subscriptionUrl());
            check(uri.getHost().equals("127.0.0.1"), "loopback only");
            check(send(uri, "GET /other HTTP/1.1\r\n\r\n").contains("404")
                    && !fixture.downloaded(), "unknown path cannot confirm import");
            String profile = send(uri, "GET " + uri.getPath() + "?format=clash HTTP/1.1\r\n\r\n");
            check(profile.startsWith("HTTP/1.1 200") && fixture.downloaded()
                    && profile.contains("server: 127.0.0.1, port: " + uri.getPort() + "}")
                    && profile.contains("IP-CIDR,192.0.2.1/32,Proxy,no-resolve\n  - MATCH,DIRECT"),
                    "subscription must route only the probe to the fixture");
            for (String rejected : new String[]{GET, CONNECT, CONNECT + GET.trim(),
                    CONNECT + GET.replace("android-check", "other"),
                    CONNECT.replace("192.0.2.1", "192.0.2.2"),
                    "GET http://192.0.2.2:18081/android-check HTTP/1.1\r\n\r\n"}) {
                check(!send(uri, rejected).contains(MARKER) && fixture.received() == 0,
                        "wrong or incomplete request counted");
            }
            check(send(uri, CONNECT + GET).contains(MARKER) && fixture.received() == 1,
                    "complete request through CONNECT must count once");
            check(send(uri, GET.replace("GET /", "GET http://192.0.2.1:18081/")).contains(MARKER)
                    && fixture.received() == 2, "absolute request must count once");
        }
        System.out.println("Preview fixture checks passed");
    }
}
