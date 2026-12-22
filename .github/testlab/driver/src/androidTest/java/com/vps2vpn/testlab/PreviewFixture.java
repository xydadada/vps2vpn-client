package com.vps2vpn.testlab;

import java.io.BufferedInputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicInteger;

/** On-device subscription and mock upstream. Nothing is forwarded off the phone. */
final class PreviewFixture implements Closeable {
    private static final String TARGET = "192.0.2.1:18081";
    private final String path = "/" + UUID.randomUUID() + "/preview.yaml";
    private final AtomicInteger receipts = new AtomicInteger();
    private final ServerSocket server;
    private volatile boolean downloaded;
    private volatile Socket active;

    PreviewFixture() throws IOException {
        server = new ServerSocket(0, 4, InetAddress.getByName("127.0.0.1"));
        Thread thread = new Thread(this::serve, "preview-fixture");
        thread.setDaemon(true);
        thread.start();
    }

    String subscriptionUrl() {
        return "http://127.0.0.1:" + server.getLocalPort() + path;
    }

    boolean downloaded() {
        return downloaded;
    }

    int received() {
        return receipts.get();
    }

    private void serve() {
        while (!server.isClosed()) {
            try (Socket socket = server.accept()) {
                active = socket;
                if (server.isClosed()) return;
                socket.setSoTimeout(5000);
                handle(new BufferedInputStream(socket.getInputStream()), socket.getOutputStream());
            } catch (IOException ignored) {
                // Incomplete requests and cancelled connections are never evidence.
            } finally {
                active = null;
            }
        }
    }

    private void handle(InputStream in, OutputStream out) throws IOException {
        String line = request(in);
        if (line.equals("GET " + path + " HTTP/1.1")
                || line.startsWith("GET " + path + "?") && line.endsWith(" HTTP/1.1")) {
            String profile = "mixed-port: 7890\nallow-lan: false\nmode: rule\n"
                    + "proxies:\n  - {name: Preview, type: http, server: 127.0.0.1, port: "
                    + server.getLocalPort() + "}\n"
                    + "proxy-groups:\n  - {name: Proxy, type: select, proxies: [Preview]}\n"
                    + "rules:\n  - IP-CIDR,192.0.2.1/32,Proxy,no-resolve\n  - MATCH,DIRECT\n";
            write(out, "HTTP/1.1 200 OK\r\nContent-Type: text/yaml\r\nContent-Length: "
                    + profile.length() + "\r\nConnection: close\r\n\r\n" + profile);
            downloaded = true;
            return;
        }
        boolean probe;
        if (line.equals("CONNECT " + TARGET + " HTTP/1.1")) {
            write(out, "HTTP/1.1 200 Connection established\r\n\r\n");
            probe = request(in).equals("GET /android-check HTTP/1.1");
        } else {
            probe = line.equals("GET http://" + TARGET + "/android-check HTTP/1.1");
        }
        if (probe) {
            receipts.incrementAndGet();
            write(out, "HTTP/1.1 204 No Content\r\nX-Check: android-upstream\r\nConnection: close\r\n\r\n");
        } else {
            write(out, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        }
    }

    private static String request(InputStream in) throws IOException {
        StringBuilder head = new StringBuilder();
        while (head.length() < 16384) {
            int c = in.read();
            if (c == -1) break;
            head.append((char) c);
            int n = head.length();
            if (c == '\n' && n >= 4 && head.substring(n - 4).equals("\r\n\r\n")) {
                return head.substring(0, head.indexOf("\r\n"));
            }
        }
        throw new IOException("Missing or incomplete request");
    }

    private static void write(OutputStream out, String text) throws IOException {
        out.write(text.getBytes(StandardCharsets.US_ASCII));
        out.flush();
    }

    @Override
    public void close() throws IOException {
        server.close();
        Socket socket = active;
        if (socket != null) socket.close();
    }
}
