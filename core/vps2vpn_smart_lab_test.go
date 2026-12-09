package core

import (
	"bufio"
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
)

// VPS2VPN_SMART_LAB=1 go test -run TestSmartLab -v ./ measures how fast the
// smart line's groups leave a broken line (#387). It runs minutes, so CI
// skips it.

type labMode int32

const (
	labOK labMode = iota
	labBlackhole
	labRefuse
	labStall
	labReset
)

var labFaults = []string{"ok", "blackhole", "refused", "stall", "reset"}

type labLine struct {
	ln     net.Listener
	mode   atomic.Int32
	probes atomic.Int64
	probe  uint16
}

func newLabLine(t *testing.T, probePort uint16) *labLine {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	l := &labLine{ln: ln, probe: probePort}
	t.Cleanup(func() { _ = ln.Close() })
	go l.serve()
	return l
}

func (l *labLine) port() int { return l.ln.Addr().(*net.TCPAddr).Port }

func (l *labLine) set(m labMode) {
	l.mode.Store(int32(m))
	if m == labRefuse {
		_ = l.ln.Close()
	}
}

func (l *labLine) serve() {
	for {
		c, err := l.ln.Accept()
		if err != nil {
			return
		}
		go l.handle(c)
	}
}

func (l *labLine) handle(c net.Conn) {
	defer c.Close()
	if labMode(l.mode.Load()) == labReset {
		return
	}
	if labMode(l.mode.Load()) == labBlackhole {
		_, _ = io.Copy(io.Discard, c)
		return
	}
	r := bufio.NewReader(c)
	head := make([]byte, 2)
	if _, err := io.ReadFull(r, head); err != nil {
		return
	}
	if _, err := io.ReadFull(r, make([]byte, head[1])); err != nil {
		return
	}
	_, _ = c.Write([]byte{5, 0})
	req := make([]byte, 4)
	if _, err := io.ReadFull(r, req); err != nil {
		return
	}
	var host string
	switch req[3] {
	case 1:
		ip := make([]byte, 4)
		_, _ = io.ReadFull(r, ip)
		host = net.IP(ip).String()
	case 3:
		n, _ := r.ReadByte()
		name := make([]byte, n)
		_, _ = io.ReadFull(r, name)
		host = string(name)
	default:
		return
	}
	pb := make([]byte, 2)
	_, _ = io.ReadFull(r, pb)
	port := binary.BigEndian.Uint16(pb)
	if port == l.probe {
		l.probes.Add(1)
	}
	_, _ = c.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0})
	if labMode(l.mode.Load()) == labStall {
		_, _ = io.Copy(io.Discard, r)
		return
	}
	up, err := net.Dial("tcp", net.JoinHostPort(host, fmt.Sprint(port)))
	if err != nil {
		return
	}
	defer up.Close()
	go func() { _, _ = io.Copy(up, r) }()
	_, _ = io.Copy(c, up)
}

type labRig struct {
	group   outboundgroup.ProxyGroup
	proxy   C.Proxy
	lines   []*labLine
	traffic uint16
}

func newLabRig(t *testing.T, kind string, interval int) *labRig {
	t.Helper()
	probe := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	t.Cleanup(probe.Close)
	traffic := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("ok")) }))
	t.Cleanup(traffic.Close)
	probePort := uint16(probe.Listener.Addr().(*net.TCPAddr).Port)
	rig := &labRig{traffic: uint16(traffic.Listener.Addr().(*net.TCPAddr).Port)}
	raw := config.DefaultRawConfig()
	names := []string{"lab-a", "lab-b"}
	for _, name := range names {
		line := newLabLine(t, probePort)
		rig.lines = append(rig.lines, line)
		raw.Proxy = append(raw.Proxy, map[string]any{"name": name, "type": "socks5", "server": "127.0.0.1", "port": line.port()})
	}
	var g map[string]any
	if kind == "url-test" {
		g = vpsInServerGroup("lab", names, false)
	} else {
		g = vpsServerFailover("lab", names)
	}
	g["url"] = probe.URL + "/generate_204"
	g["interval"] = interval
	raw.ProxyGroup = []map[string]any{g}
	raw.Rule = []string{"MATCH,lab"}
	cfg, err := vpsParse(t, raw)
	if err != nil {
		t.Fatal(err)
	}
	rig.proxy = cfg.Proxies["lab"]
	rig.group = rig.proxy.Adapter().(outboundgroup.ProxyGroup)
	for _, pd := range rig.group.Providers() {
		if err := pd.Initial(); err != nil {
			t.Fatal(err)
		}
		if c, ok := pd.(io.Closer); ok {
			t.Cleanup(func() { _ = c.Close() })
		}
	}
	deadline := time.Now().Add(10 * time.Second)
	for rig.group.Now() != "lab-a" && time.Now().Before(deadline) {
		time.Sleep(50 * time.Millisecond)
	}
	if rig.group.Now() != "lab-a" {
		t.Fatalf("start on %q", rig.group.Now())
	}
	return rig
}

func (r *labRig) request() bool {
	ctx, cancel := context.WithTimeout(context.Background(), C.DefaultTCPTimeout)
	defer cancel()
	md := &C.Metadata{NetWork: C.TCP, DstIP: netip.MustParseAddr("127.0.0.1"), DstPort: r.traffic}
	c, err := r.proxy.DialContext(ctx, md)
	if err != nil {
		return false
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(10 * time.Second))
	if _, err := c.Write([]byte("GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")); err != nil {
		return false
	}
	resp, err := http.ReadResponse(bufio.NewReader(c), nil)
	if err != nil {
		return false
	}
	_ = resp.Body.Close()
	return resp.StatusCode == 200
}

func (r *labRig) drive(stop <-chan struct{}, pattern string) {
	switch pattern {
	case "busy":
		tick := time.NewTicker(time.Second)
		defer tick.Stop()
		for {
			var wg sync.WaitGroup
			for range 4 {
				wg.Add(1)
				go func() { defer wg.Done(); r.request() }()
			}
			select {
			case <-stop:
				return
			case <-tick.C:
			}
		}
	case "single":
		for {
			select {
			case <-stop:
				return
			default:
			}
			if r.request() {
				time.Sleep(time.Second)
			}
		}
	}
}

func (r *labRig) timeToLeave(limit time.Duration) time.Duration {
	start := time.Now()
	for time.Since(start) < limit {
		if r.group.Now() != "lab-a" {
			return time.Since(start)
		}
		time.Sleep(50 * time.Millisecond)
	}
	return -1
}

func labOn(t *testing.T) {
	if os.Getenv("VPS2VPN_SMART_LAB") == "" {
		t.Skip("set VPS2VPN_SMART_LAB=1")
	}
}

func TestSmartLabTimeToLeave(t *testing.T) {
	labOn(t)
	interval := 120
	if v := os.Getenv("VPS2VPN_SMART_LAB_INTERVAL"); v != "" {
		_, _ = fmt.Sscan(v, &interval)
	}
	var rows []string
	for _, kind := range []string{"url-test", "fallback"} {
		for _, fault := range []labMode{labBlackhole, labRefuse, labStall} {
			for _, pattern := range []string{"busy", "single", "idle"} {
				name := kind + "/" + labFaults[fault] + "/" + pattern
				if only := os.Getenv("VPS2VPN_SMART_LAB_ONLY"); only != "" && !strings.Contains(name, only) {
					continue
				}
				rig := newLabRig(t, kind, interval)
				stop := make(chan struct{})
				if pattern == "idle" {
					time.Sleep(time.Duration(interval)*time.Second + time.Second)
					rig.lines[0].set(fault)
					go rig.drive(stop, "busy")
				} else {
					go rig.drive(stop, pattern)
					time.Sleep(1500 * time.Millisecond)
					rig.lines[0].set(fault)
				}
				took := rig.timeToLeave(time.Duration(interval)*time.Second + 15*time.Second)
				close(stop)
				rows = append(rows, fmt.Sprintf("| %s | %s | %s | %s |", kind, labFaults[fault], pattern, labTook(took)))
			}
		}
	}
	t.Logf("interval %ds\n| group | fault | traffic | left after |\n|---|---|---|---|\n%s", interval, strings.Join(rows, "\n"))
}

func labTook(d time.Duration) string {
	if d < 0 {
		return "never (limit)"
	}
	return fmt.Sprintf("%.1f s", d.Seconds())
}

func TestSmartLabProbesPerInterval(t *testing.T) {
	labOn(t)
	const interval = 5
	for _, pattern := range []string{"busy", "idle"} {
		rig := newLabRig(t, "url-test", interval)
		stop := make(chan struct{})
		go rig.drive(stop, pattern)
		before := rig.lines[0].probes.Load() + rig.lines[1].probes.Load()
		time.Sleep(6 * interval * time.Second)
		close(stop)
		after := rig.lines[0].probes.Load() + rig.lines[1].probes.Load()
		t.Logf("%s: %d probes over 6 intervals on 2 lines", pattern, after-before)
	}
}

func TestSmartLineLeavesAfterSpacedDialFailures(t *testing.T) {
	rig := newLabRig(t, "url-test", 120)
	time.Sleep(time.Second)
	rig.lines[0].set(labReset)
	rig.request()
	time.Sleep(3 * time.Second)
	rig.request()
	if rig.timeToLeave(5*time.Second) < 0 {
		t.Fatal("two dial failures 3 s apart did not move the group off the line")
	}
}
