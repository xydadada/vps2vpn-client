package core

import (
	"context"
	"errors"
	"net/http"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/tunnel"
)

type stallTestLine struct {
	constant.Proxy
	kind   constant.AdapterType
	fail   bool
	dials  int
	onDial func()
}

func (p *stallTestLine) Type() constant.AdapterType { return p.kind }
func (p *stallTestLine) Addr() string               { return "192.0.2.1:443" }
func (p *stallTestLine) DialContext(ctx context.Context, metadata *constant.Metadata) (constant.Conn, error) {
	p.dials++
	if p.onDial != nil {
		p.onDial()
	}
	if p.fail {
		return nil, errors.New("line unavailable")
	}
	return p.Proxy.DialContext(ctx, metadata)
}

func stallTestNetwork(t *testing.T) string {
	t.Helper()
	running, smart := isRunning.Swap(true), vpsSmartEnabled.Swap(true)
	t.Cleanup(func() {
		udpStallState.releaseHolds()
		tunnel.UpdateProxies(nil, nil)
		isRunning.Store(running)
		vpsSmartEnabled.Store(smart)
	})
	return probeServer(t, func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) }).URL
}

func stallFallback(t *testing.T, name, url string, lines ...constant.Proxy) (*outboundgroup.Fallback, *cachingProvider) {
	t.Helper()
	provider := newCachingProvider(name)
	provider.proxies = lines
	group, err := outboundgroup.NewFallback(outboundgroup.GroupCommonOption{Name: name, URL: url}, outboundgroup.FallbackOption{}, namedProxy("empty"), []cp.ProxyProvider{provider})
	if err != nil {
		t.Fatal(err)
	}
	return group, provider
}

func TestUDPStallConfirmsEachFallbackAndURL(t *testing.T) {
	url := stallTestNetwork(t)
	q := &stallTestLine{Proxy: namedProxy("Q"), kind: constant.Hysteria2, fail: true}
	a := &stallTestLine{Proxy: namedProxy("TCP"), kind: constant.Vless}
	b := &stallTestLine{Proxy: namedProxy("TCP"), kind: constant.Vless, fail: true}
	ga, _ := stallFallback(t, "A", url, q, a)
	gb, _ := stallFallback(t, "B", url, q, b)
	gc, _ := stallFallback(t, "C", url+"/other", q, a)
	gd, _ := stallFallback(t, "D", url, q, a)
	tunnel.UpdateProxies(map[string]constant.Proxy{"A": adapter.NewProxy(ga), "B": adapter.NewProxy(gb), "C": adapter.NewProxy(gc), "D": adapter.NewProxy(gd)}, nil)
	confirmUDPStall(udpStallState.networkContext(), udpStallState, "Q")
	if groupFixed(ga) != "TCP" || groupFixed(gb) != "" || groupFixed(gc) != "TCP" || groupFixed(gd) != "TCP" {
		t.Errorf("wrong holds A=%q B=%q C=%q D=%q", groupFixed(ga), groupFixed(gb), groupFixed(gc), groupFixed(gd))
	}
	if q.dials != 2 || a.dials != 2 || b.dials != 1 {
		t.Errorf("want one check per proxy and URL, dials Q=%d A=%d B=%d", q.dials, a.dials, b.dials)
	}
}

func TestUDPStallRejectsStaleProbes(t *testing.T) {
	for _, event := range []string{"network reset", "reset during TCP", "same adapter", "stop and restart", "disabled", "TCP replaced", "QUIC replaced", "picked"} {
		t.Run(event, func(t *testing.T) {
			url := stallTestNetwork(t)
			q := &stallTestLine{Proxy: namedProxy("Q"), kind: constant.Hysteria2, fail: true}
			tcp := &stallTestLine{Proxy: namedProxy("TCP"), kind: constant.Vless}
			g, p := stallFallback(t, "A", url, q, tcp)
			tunnel.UpdateProxies(map[string]constant.Proxy{"A": adapter.NewProxy(g)}, nil)
			q.onDial = func() {
				switch event {
				case "network reset":
					udpStallState.releaseHolds()
				case "same adapter":
					handleHostNetworkChanged()
				case "stop and restart":
					setRunning(false)
					setRunning(true)
				case "disabled":
					vpsSmartEnabled.Store(false)
				case "TCP replaced", "QUIC replaced":
					members := []constant.Proxy{q, tcp}
					if event == "TCP replaced" {
						members[1] = &stallTestLine{Proxy: namedProxy("TCP"), kind: constant.Vless}
					} else {
						members[0] = &stallTestLine{Proxy: namedProxy("Q"), kind: constant.Hysteria2}
					}
					p.mu.Lock()
					p.proxies = members
					p.version++
					p.mu.Unlock()
				case "picked":
					handleChangeProxy(&ChangeProxyParams{GroupName: "A", ProxyName: "Q"})
				}
			}
			if event == "reset during TCP" {
				tcp.onDial = udpStallState.releaseHolds
			}
			ctx := udpStallState.networkContext()
			confirmUDPStall(ctx, udpStallState, "Q")
			if event == "reset during TCP" && (tcp.dials != 1 || ctx.Err() == nil) {
				t.Fatal("the network changed during TCP confirmation without cancelling its batch")
			}
			if q.dials != 1 || groupFixed(g) == "TCP" {
				t.Fatalf("stale probe: QUIC dials=%d, fixed=%q", q.dials, groupFixed(g))
			}
		})
	}
}

func TestUDPStallManualReselectionOwnsTheHold(t *testing.T) {
	for _, event := range []string{"expiry", "network reset", "failed pick"} {
		t.Run(event, func(t *testing.T) {
			url := stallTestNetwork(t)
			g, _ := stallFallback(t, "SG", url, namedProxy("Q"), namedProxy("TCP"))
			tunnel.UpdateProxies(map[string]constant.Proxy{"SG": adapter.NewProxy(g)}, nil)
			udpStallState.hold(t.Context(), "SG", g, "Q", "TCP")
			g.ForceSet("TCP")
			pick, want := "TCP", "TCP"
			if event == "failed pick" {
				pick, want = "absent", ""
			}
			result := handleChangeProxy(&ChangeProxyParams{GroupName: "SG", ProxyName: pick})
			if (result.Message != "") != (event == "failed pick") || result.Changed {
				t.Fatalf("unexpected pick result: %+v", result)
			}
			if event == "network reset" {
				udpStallState.releaseHolds()
			} else {
				udpStallState.mu.Lock()
				if h := udpStallState.holds["SG"]; h != nil {
					h.until = time.Time{}
				}
				udpStallState.mu.Unlock()
				reviewUDPStallHolds(udpStallState)
			}
			if got := groupFixed(g); got != want {
				t.Fatalf("after %s: fixed=%q, want %q", event, got, want)
			}
		})
	}
}

func TestUDPStallResetLeavesSameNamedPickOnReloadedGroup(t *testing.T) {
	url := stallTestNetwork(t)
	old, _ := stallFallback(t, "SG", url, namedProxy("Q"), namedProxy("TCP"))
	udpStallState.hold(t.Context(), "SG", old, "Q", "TCP")
	current, _ := stallFallback(t, "SG", url, namedProxy("Q"), namedProxy("TCP"))
	current.ForceSet("TCP")
	tunnel.UpdateProxies(map[string]constant.Proxy{"SG": adapter.NewProxy(current)}, nil)
	udpStallState.releaseHolds()
	if got := groupFixed(current); got != "TCP" {
		t.Fatalf("reset cleared the replacement group's own selection: %q", got)
	}
}

func TestUDPStallRechecksTrafficDuringConfirmation(t *testing.T) {
	for _, event := range []string{"still silent", "download", "second connection", "gone", "new wait", "queued"} {
		t.Run(event, func(t *testing.T) {
			url := stallTestNetwork(t)
			q := &stallTestLine{Proxy: namedProxy("Q"), kind: constant.Hysteria2, fail: true}
			tcp := &stallTestLine{Proxy: namedProxy("TCP"), kind: constant.Vless}
			ga, _ := stallFallback(t, "A", url, q, tcp)
			gb, _ := stallFallback(t, "B", url, q, tcp)
			tunnel.UpdateProxies(map[string]constant.Proxy{"A": adapter.NewProxy(ga), "B": adapter.NewProxy(gb)}, nil)
			now := time.Unix(1_000_000, 0)
			s := newUDPStall(func() time.Time { return now })
			ctx := s.networkContext()
			t.Cleanup(func() { s.reset() })
			tick := func(conns ...stallConn) []stallSuspect {
				now = now.Add(2 * time.Second)
				return s.observe(ctx, conns, func(string) time.Duration { return 2 * time.Second })
			}
			active := stallConn{id: "first", line: "Q", up: 500}
			other := stallConn{id: "other", line: "Z", up: 200}
			tick(active, other)
			batch := tick(active, other)
			if len(batch) != 2 || batch[0].line != "Q" || batch[1].line != "Z" {
				t.Fatalf("wrong batch: %+v", batch)
			}
			s.probing.Store(true)
			answer := func() {
				switch event {
				case "gone":
					tick(other)
				case "second connection":
					tick(active, other, stallConn{id: "second", line: "Q", down: 4 << 20})
				case "still silent":
					tick(active, other)
				default:
					active.down = 4 << 20
					tick(active, other)
					if event == "new wait" {
						active.up++
						tick(active, other)
					}
				}
			}
			if event == "queued" {
				answer()
			} else {
				tcp.onDial = answer
			}
			confirmUDPStall(batch[0].ctx, s, batch[0].line)
			want, dials := "", 1
			if event == "still silent" {
				want = "TCP"
			}
			if event == "queued" {
				dials = 0
			}
			if groupFixed(ga) != want || groupFixed(gb) != want || tcp.dials != dials || q.dials != dials {
				t.Fatalf("A=%q B=%q TCP=%d Q=%d, want both %q and %d dial(s)", groupFixed(ga), groupFixed(gb), tcp.dials, q.dials, want, dials)
			}
			if batch[1].ctx.Err() != nil || ctx.Err() != nil {
				t.Fatal("one recovery cancelled the other line or the whole network")
			}
		})
	}
}
