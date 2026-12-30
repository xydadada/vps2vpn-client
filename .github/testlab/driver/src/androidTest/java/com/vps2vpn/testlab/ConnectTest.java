package com.vps2vpn.testlab;

import static org.junit.Assert.assertNotNull;

import android.app.Instrumentation;
import android.content.Context;
import android.content.Intent;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.Uri;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.util.Log;

import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import androidx.test.uiautomator.By;
import androidx.test.uiautomator.BySelector;
import androidx.test.uiautomator.UiDevice;
import androidx.test.uiautomator.UiObject2;
import androidx.test.uiautomator.Until;

import org.junit.Test;
import org.junit.runner.RunWith;

import java.io.BufferedReader;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.net.HttpURLConnection;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.regex.Pattern;

/**
 * Checks a subscription and its public exit, or a development APK against
 * the local fixture. Never logs the link or an address.
 */
@RunWith(AndroidJUnit4.class)
public class ConnectTest {
    private static final String PKG = "com.vps2vpn.client";
    private static final String DEV_PKG = PKG + ".dev";
    private static final String TAG = "vps2vpn-testlab";

    private Instrumentation instrumentation;
    private UiDevice device;
    private Context context;
    private boolean softwareReplay;
    private final java.util.List<String> secrets = new java.util.ArrayList<>();

    @Test
    public void importConnectBrowseDisconnect() throws Exception {
        instrumentation = InstrumentationRegistry.getInstrumentation();
        device = UiDevice.getInstance(instrumentation);
        context = instrumentation.getTargetContext();
        Bundle args = InstrumentationRegistry.getArguments();
        if ("true".equals(args.getString("localPreview"))) {
            try (PreviewFixture fixture = new PreviewFixture()) {
                boolean handover = "true".equals(args.getString("emulatorHandover"));
                if (handover) {
                    softwareReplay = "true".equals(args.getString("softwareReplay"));
                    check("1".equals(device.executeShellCommand("getprop ro.kernel.qemu").trim()),
                            "handover requires a disposable emulator");
                }
                localPreview(fixture, "true".equals(args.getString("resumePreview")), handover);
            }
            return;
        }
        String hex = args.getString("sub");
        assertNotNull("no subscription argument", hex);
        String sub = new String(fromHex(hex), StandardCharsets.UTF_8);
        secrets.add(hex);
        secrets.add(sub);
        secrets.add(Uri.encode(sub));
        // The window dump is XML, so the link's & shows there as &amp;.
        secrets.add(sub.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;").replace("'", "&apos;"));
        String host = Uri.parse(sub).getHost();
        if (host != null && !host.isEmpty()) {
            secrets.add(host);
        }
        if (!sub.contains("format=")) {
            sub += (sub.contains("?") ? "&" : "?") + "format=clash";
        }

        shell("appops set " + PKG + " ACTIVATE_VPN allow");
        shell("pm grant " + PKG + " android.permission.POST_NOTIFICATIONS");
        String directIp = fetch("https://api.ipify.org");
        check(ExitAddressCheck.available(directIp), "no direct address baseline; the exit route cannot be verified");
        step("the direct address baseline is available");

        Intent launch = openApp(PKG);
        note("first screen");

        if (tap(".*(I have read and understand this statement|我已阅读并理解此声明).*", 10_000)) {
            sleep(1_000);
            tap("(agree|同意)", 5_000);
            step("the disclaimer was accepted");
        }
        tap("(allow|允许)", 2_000);

        Intent view = new Intent(Intent.ACTION_VIEW,
                Uri.parse("vps2vpn://install-config?url=" + Uri.encode(sub)));
        view.setPackage(PKG);
        view.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        context.startActivity(view);
        sleep(4_000);
        note("after the import link");
        // The emulator run imports without any dialog; a confirmation is optional.
        step("import confirmation tapped: " + tap("(ok|confirm|add|import|确定|确认|添加|导入)", 10_000));
        sleep(10_000);
        context.startActivity(launch.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT));
        sleep(3_000);
        note("before connecting");

        check(tap("(connect|连接|tap to connect|点击连接|启动|start)", 20_000), "no connect button");
        tap("(ok|确定)", 3_000);
        check(waitVpn(true, 45_000), "the VPN did not come up");
        step("the VPN is up");
        note("connected");

        for (int i = 1; i <= 6; i++) {
            sleep(10_000);
            check(device.hasObject(By.pkg(PKG)) || device.getCurrentPackageName() != null, "the phone stopped answering after " + (i * 10) + " s");
            int code = status("https://connectivitycheck.gstatic.com/generate_204");
            check(code == 204, "generate_204 through the VPN at " + (i * 10) + " s answered " + code);
            step("still up and answering at " + (i * 10) + " s");
        }
        String vpnIp = fetch("https://api.ipify.org");
        check(vpnIp != null, "no public address through the VPN");
        check(ExitAddressCheck.changed(directIp, vpnIp), "the exit address did not change or could not be verified");
        step("traffic leaves through the line (address changed)");

        if (!tap("(disconnect|断开|断开连接|stop|停止)", 5_000)) {
            tap("(connected|已连接)", 5_000);
        }
        check(waitVpn(false, 30_000), "the VPN did not go down");
        step("the VPN is down after disconnecting");
    }

    private Intent openApp(String pkg) {
        Intent launch = context.getPackageManager().getLaunchIntentForPackage(pkg);
        assertNotNull("vps2vpn is not installed", launch);
        launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TASK);
        context.startActivity(launch);
        check(device.wait(Until.hasObject(By.pkg(pkg).depth(0)), softwareReplay ? 120_000 : 30_000), "the app did not open");
        step("the app opened");
        return launch;
    }

    private void localPreview(PreviewFixture fixture, boolean resume, boolean handover) throws Exception {
        check(waitVpn(false, 3_000), "another VPN is already active");
        if (!resume) {
            shell("appops set " + DEV_PKG + " ACTIVATE_VPN allow");
            shell("pm grant " + DEV_PKG + " android.permission.POST_NOTIFICATIONS");
        }
        Intent launch = openApp(DEV_PKG);
        check(readyToImport(), "the first import page did not open");
        step("the first import page opened");
        Intent share = new Intent(Intent.ACTION_SEND)
                .setType("text/plain")
                .setPackage(DEV_PKG)
                .putExtra(Intent.EXTRA_TEXT, fixture.subscriptionUrl())
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        if (share.resolveActivity(context.getPackageManager()) != null) {
            context.startActivity(share);
            check(previewControl("(import subscription|导入订阅)", 20_000, false), "no share confirmation");
            check(!fixture.downloaded(), "share downloaded before confirmation");
            check(previewControl("(cancel|取消)", 5_000, true), "cannot cancel share");
            check(readyToImport() && !fixture.downloaded(), "cancelled share changed the subscription");
            step("shared subscription cancelled without a download");
        }
        Intent view = new Intent(Intent.ACTION_VIEW,
                Uri.parse("vps2vpn://install-config?url=" + Uri.encode(fixture.subscriptionUrl())));
        view.setPackage(DEV_PKG);
        view.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        context.startActivity(view);
        check(previewControl("(import subscription|导入订阅)", 20_000, false), "no import confirmation");
        check(previewControl("(import|导入)", 5_000, true), "the import button was not ready");
        for (int i = 0; i < 40 && !fixture.downloaded(); i++) {
            sleep(500);
        }
        check(fixture.downloaded(), "the app did not download the local subscription");
        step("the app downloaded the local subscription");
        context.startActivity(launch.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT));
        for (int round = 1; round <= 3; round++) {
            check(previewControl("(connect|连接|tap to connect|点击连接|启动|start)", 30_000, true), "no connect button");
            if (handover) step("round " + round + " connect tapped");
            if (resume) {
                check(waitForPreviewVpn(), "the VPN did not come up through the permission dialogs");
            } else {
                tap("(ok|确定)", 3_000);
                check(waitVpn(true, 45_000), "the VPN did not come up");
            }
            step("round " + round + " connected");
            int samples = round == 1 ? 6 : 1;
            for (int sample = 1; sample <= samples; sample++) {
                sleep(round == 1 ? 10_000 : 2_000);
                confirmProbe(fixture, "round " + round + " sample " + sample + ":");
                if (resume && round == 1 && sample == 1) {
                    checkBackgroundAndResume(launch, fixture);
                }
            }
            if (!previewControl("(disconnect|断开|断开连接|stop|停止)", 10_000, true)) {
                check(previewControl("(connected|已连接)", 5_000, true), "no disconnect button");
            }
            check(waitVpn(false, 30_000), "the VPN did not go down");
            step("round " + round + " disconnected");
        }
        step("all three local preview rounds completed");
        if (handover) {
            checkHandoverAndRevocation(launch, fixture);
        }
    }

    private void checkHandoverAndRevocation(Intent launch, PreviewFixture fixture) throws Exception {
        boolean switched = false;
        try {
            shell("svc wifi enable");
            shell("svc data disable");
            awaitTransport(true);
            connectPreview();
            confirmProbe(fixture, "Wi-Fi before handover");
            shell("svc data enable");
            sleep(3_000);
            shell("svc wifi disable");
            awaitTransport(false);
            confirmProbe(fixture, "emulated mobile data");
            shell("svc wifi enable");
            shell("svc data disable");
            awaitTransport(true);
            confirmProbe(fixture, "Wi-Fi after handover");
            switched = true;
        } catch (AssertionError failure) {
            noteEvent("handover failed: " + failure.getMessage());
        } finally {
            shell("svc wifi enable");
            shell("svc data enable");
        }

        // Let Android revoke the existing service by preparing a different VPN.
        // A changed permission flag alone would not prove that onRevoke ran.
        Network previous = vpnNetwork();
        assertNotNull("the VPN dropped before revocation", previous);
        shell("appops set com.vps2vpn.probe ACTIVATE_VPN allow");
        shell("am start -n com.vps2vpn.probe/.Main");
        ConnectivityManager cm = context.getSystemService(ConnectivityManager.class);
        long deadline = android.os.SystemClock.elapsedRealtime() + 30_000;
        boolean replaced = false;
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            Network current = vpnNetwork();
            if (current != null && !previous.equals(current) && cm.getNetworkCapabilities(previous) == null) {
                replaced = true;
                break;
            }
            sleep(250);
        }
        check(replaced, "the probe did not replace the app VPN");
        shell("am force-stop com.vps2vpn.probe");
        check(waitVpn(false, 30_000), "the probe VPN stayed up");
        openPreviewAgain(launch);
        String restart = "(connect|连接|tap to connect|点击连接|启动|start|retry|重试)";
        check(previewControl(restart, 30_000, false), "no restart control after revocation");
        check(vpnNetwork() == null, "VPN restarted without user intent");
        step("the second VPN took over and the app returned to disconnected");
        check(previewControl(restart, 10_000, true), "could not request reconnection");
        check(waitForPreviewVpn(), "VPN did not recover after renewed permission");
        sleep(2_000);
        confirmProbe(fixture, "reconnected after revocation");
        check(previewControl("(disconnect|断开|断开连接|stop|停止|connected|已连接)", 15_000, true),
                "no disconnect button after recovery");
        check(waitVpn(false, 30_000), "the recovered VPN did not go down");
        check(switched, "network handover did not complete");
        step("handover, revocation and recovery completed");
    }

    private void connectPreview() {
        check(previewControl("(connect|连接|tap to connect|点击连接|启动|start)", 30_000, true),
                "no connect button for handover");
        check(waitForPreviewVpn(), "the VPN did not come up for handover");
        sleep(2_000);
    }

    private void awaitTransport(boolean wifi) throws Exception {
        ConnectivityManager cm = context.getSystemService(ConnectivityManager.class);
        long end = android.os.SystemClock.elapsedRealtime() + 60_000;
        boolean retried = false;
        while (android.os.SystemClock.elapsedRealtime() < end) {
            boolean hasWifi = false;
            boolean hasMobile = false;
            for (Network network : cm.getAllNetworks()) {
                NetworkCapabilities caps = cm.getNetworkCapabilities(network);
                if (caps == null || !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                        || !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) continue;
                hasWifi |= caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI);
                hasMobile |= caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR);
            }
            if (hasWifi == wifi && hasMobile != wifi) {
                step(wifi ? "only Wi-Fi is present among the two transports"
                        : "only emulated mobile data is present among the two transports");
                return;
            }
            if (!retried && android.os.SystemClock.elapsedRealtime() + 30_000 >= end) {
                noteEvent("waiting for transport: wifi=" + hasWifi + ", mobile=" + hasMobile);
                shell(wifi ? "svc wifi enable" : "svc data enable");
                shell(wifi ? "svc data disable" : "svc wifi disable");
                retried = true;
            }
            sleep(500);
        }
        throw new AssertionError(wifi ? "Wi-Fi did not replace mobile data" : "mobile data did not replace Wi-Fi");
    }

    private void openPreviewAgain(Intent launch) {
        context.startActivity(launch.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT));
        check(device.wait(Until.hasObject(By.pkg(DEV_PKG).depth(0)), 15_000), "the app did not resume");
    }

    private boolean waitForPreviewVpn() {
        long deadline = System.currentTimeMillis() + 45_000;
        while (System.currentTimeMillis() < deadline) {
            if (vpnNetwork() != null) {
                return true;
            }
            String owner = device.getCurrentPackageName();
            if ("com.android.permissioncontroller".equals(owner)
                    || "com.google.android.permissioncontroller".equals(owner)) {
                find("(allow|允许)", 500, owner, true);
            } else if ("com.android.vpndialogs".equals(owner)) {
                find("(ok|确定)", 500, owner, true);
            } else {
                sleep(250);
            }
        }
        return false;
    }

    private void checkBackgroundAndResume(Intent launch, PreviewFixture fixture) {
        String launcher = device.getLauncherPackageName();
        assertNotNull("no home launcher", launcher);
        check(device.pressHome(), "could not go home");
        check(device.wait(Until.hasObject(By.pkg(launcher).depth(0)), 10_000), "home did not appear");
        sleep(5_000);
        check(launcher.equals(device.getCurrentPackageName()), "home did not stay in front");
        confirmProbe(fixture, "background");

        openPreviewAgain(launch);
        check(previewControl("(disconnect|断开|断开连接|stop|停止|connected|已连接)", 10_000, false),
                "the resumed app did not show an active connection");
        confirmProbe(fixture, "resumed");
    }

    private void confirmProbe(PreviewFixture fixture, String where) {
        Network vpn = vpnNetwork();
        check(vpn != null, where + " VPN dropped before the sample");
        int before = fixture.received();
        check(probe(vpn), where + " did not receive the expected 204 and marker");
        check(fixture.received() > before, where + " endpoint did not receive the request");
        step(where + " request and marked 204 confirmed");
    }

    private boolean readyToImport() {
        long deadline = System.currentTimeMillis() + (softwareReplay ? 120_000 : 35_000);
        while (System.currentTimeMillis() < deadline) {
            if (previewControl("(paste|paste from clipboard|粘贴|从剪贴板粘贴)", 500, false)) {
                return true;
            }
            if (previewControl("(agree|同意)", 500, true)) {
                continue;
            }
            if (previewControl("(I have read and understand this statement|我已阅读并理解此声明)", 500, false)) {
                UiObject2 box = device.findObject(By.pkg(DEV_PKG).checkable(true).checked(false).enabled(true));
                if (box != null) {
                    try {
                        box.click();
                    } catch (androidx.test.uiautomator.StaleObjectException stale) {
                        continue;
                    }
                }
            } else {
                tap("(allow|允许)", 500);
            }
        }
        return false;
    }

    private boolean probe(Network vpn) {
        try (Socket socket = vpn.getSocketFactory().createSocket()) {
            socket.connect(new InetSocketAddress("192.0.2.1", 18081), 8_000);
            socket.setSoTimeout(8_000);
            socket.getOutputStream().write(("GET /android-check HTTP/1.1\r\n"
                    + "Host: 192.0.2.1:18081\r\nConnection: close\r\n\r\n").getBytes(StandardCharsets.US_ASCII));
            BufferedReader in = new BufferedReader(new InputStreamReader(socket.getInputStream(), StandardCharsets.US_ASCII));
            if (!"HTTP/1.1 204 No Content".equals(in.readLine())) {
                return false;
            }
            boolean marker = false;
            String line;
            while ((line = in.readLine()) != null) {
                if (line.isEmpty()) {
                    return marker;
                }
                marker |= line.equalsIgnoreCase("X-Check: android-upstream");
            }
            return false;
        } catch (IOException e) {
            Log.i(TAG, "NOTE  local sample failed: " + e.getClass().getSimpleName());
            return false;
        }
    }

    private void check(boolean ok, String message) {
        if (!ok) {
            throw new AssertionError(secrets.isEmpty() ? message : message + " | screen: " + screen());
        }
    }

    private void noteEvent(String marker) {
        Bundle status = new Bundle();
        status.putString(android.app.Instrumentation.REPORT_KEY_STREAMRESULT, "NOTE  " + marker + "\n");
        instrumentation.sendStatus(0, status);
    }

    private void note(String where) {
        String line = "NOTE  " + where + ": " + screen();
        Log.i(TAG, line);
        Bundle status = new Bundle();
        status.putString(android.app.Instrumentation.REPORT_KEY_STREAMRESULT, line + "\n");
        instrumentation.sendStatus(0, status);
    }

    /** The labels on screen, with the link, its host and any address blanked. */
    private String screen() {
        try {
            java.io.ByteArrayOutputStream dump = new java.io.ByteArrayOutputStream();
            device.dumpWindowHierarchy(dump);
            java.util.regex.Matcher m = Pattern.compile(" (?:text|content-desc)=\"([^\"]+)\"").matcher(dump.toString("UTF-8"));
            StringBuilder labels = new StringBuilder();
            while (m.find() && labels.length() < 1500) {
                labels.append(labels.length() == 0 ? "" : " | ").append(m.group(1).replace("&#10;", "/").replace('\n', '/'));
            }
            String text = labels.toString();
            for (String secret : secrets) {
                text = text.replace(secret, "<hidden>");
            }
            return AddressRedactor.redact(text);
        } catch (Exception e) {
            return "(no dump: " + e.getClass().getSimpleName() + ")";
        }
    }

    private void step(String message) {
        Log.i(TAG, "PASS  " + message);
        Bundle status = new Bundle();
        status.putString(android.app.Instrumentation.REPORT_KEY_STREAMRESULT, "PASS  " + message + "\n");
        instrumentation.sendStatus(0, status);
    }

    private boolean tap(String regex, long timeoutMs) {
        return find(regex, timeoutMs, null, true);
    }

    private boolean previewControl(String regex, long timeoutMs, boolean click) {
        return find(regex, timeoutMs, DEV_PKG, click);
    }

    private boolean find(String regex, long timeoutMs, String pkg, boolean click) {
        // Flutter puts a button's words in content-desc, sometimes with a second line under them.
        Pattern pattern = Pattern.compile("^\\s*(?:" + regex + ")\\s*(?:\\n.*)?$", Pattern.CASE_INSENSITIVE | Pattern.DOTALL);
        long end = System.currentTimeMillis() + timeoutMs;
        do {
            for (BySelector selector : new BySelector[]{By.text(pattern), By.desc(pattern)}) {
                if (pkg != null) {
                    selector.pkg(pkg);
                    if (click) {
                        selector.enabled(true);
                    }
                }
                UiObject2 found = device.findObject(selector);
                if (found != null) {
                    try {
                        if (click) {
                            found.click();
                        }
                        return true;
                    } catch (RuntimeException stale) {
                        // The node went away between finding and clicking; look again.
                    }
                }
            }
            sleep(500);
        } while (System.currentTimeMillis() < end);
        return false;
    }

    private Network vpnNetwork() {
        ConnectivityManager cm = context.getSystemService(ConnectivityManager.class);
        for (Network network : cm.getAllNetworks()) {
            NetworkCapabilities caps = cm.getNetworkCapabilities(network);
            if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
                return network;
            }
        }
        return null;
    }

    private boolean waitVpn(boolean up, long timeoutMs) {
        long end = System.currentTimeMillis() + timeoutMs;
        do {
            if ((vpnNetwork() != null) == up) {
                return true;
            }
            sleep(1_000);
        } while (System.currentTimeMillis() < end);
        return false;
    }

    private static int status(String url) {
        HttpURLConnection connection = null;
        try {
            connection = (HttpURLConnection) new URL(url).openConnection();
            connection.setConnectTimeout(10_000);
            connection.setReadTimeout(10_000);
            return connection.getResponseCode();
        } catch (Exception e) {
            return -1;
        } finally {
            if (connection != null) {
                connection.disconnect();
            }
        }
    }

    private static String fetch(String url) {
        HttpURLConnection connection = null;
        try {
            connection = (HttpURLConnection) new URL(url).openConnection();
            connection.setConnectTimeout(10_000);
            connection.setReadTimeout(10_000);
            if (connection.getResponseCode() != 200) {
                return null;
            }
            try (InputStream in = connection.getInputStream()) {
                return new String(readAll(in), StandardCharsets.UTF_8).trim();
            }
        } catch (Exception e) {
            return null;
        } finally {
            if (connection != null) {
                connection.disconnect();
            }
        }
    }

    private void shell(String command) throws Exception {
        ParcelFileDescriptor out = instrumentation.getUiAutomation().executeShellCommand(command);
        try (InputStream in = new FileInputStream(out.getFileDescriptor())) {
            readAll(in);
        }
        out.close();
    }

    // InputStream.readAllBytes needs API 33.
    private static byte[] readAll(InputStream in) throws java.io.IOException {
        java.io.ByteArrayOutputStream buffer = new java.io.ByteArrayOutputStream();
        byte[] chunk = new byte[4096];
        int n;
        while ((n = in.read(chunk)) > 0) {
            buffer.write(chunk, 0, n);
        }
        return buffer.toByteArray();
    }

    private static byte[] fromHex(String hex) {
        byte[] bytes = new byte[hex.length() / 2];
        for (int i = 0; i < bytes.length; i++) {
            bytes[i] = (byte) Integer.parseInt(hex.substring(2 * i, 2 * i + 2), 16);
        }
        return bytes;
    }

    private static void sleep(long ms) {
        try {
            Thread.sleep(ms);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
