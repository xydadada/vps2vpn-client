package core

import (
	"context"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/tunnel"
)

type udpRefreshProvider struct {
	fakeProxyProvider
	members []constant.Proxy
	version uint32
}

func (p *udpRefreshProvider) Proxies() []constant.Proxy { return p.members }
func (p *udpRefreshProvider) Version() uint32           { return p.version }

type renamedUDPLine struct {
	constant.Proxy
}

func (renamedUDPLine) Name() string { return "new HY2" }

func TestUDPCheckRemovedPairDoesNotBlockOtherGroups(t *testing.T) {
	for _, change := range []string{"new QUIC", "no QUIC", "no TCP", "manual TCP"} {
		t.Run(change, func(t *testing.T) {
			c, original := udpCheckFallback(t)
			now := time.Unix(1_000_000, 0)
			clock := c.clock
			c.clock = func() time.Time { return now }
			t.Cleanup(func() { c.clock = clock })
			p := &udpRefreshProvider{members: original.Proxies()}
			g, err := outboundgroup.NewFallback(outboundgroup.GroupCommonOption{Name: "A", URL: vpsProbeURL}, outboundgroup.FallbackOption{}, namedProxy("empty"), []cp.ProxyProvider{p})
			if err != nil {
				t.Fatal(err)
			}
			tunnel.UpdateProxies(map[string]constant.Proxy{"A": adapter.NewProxy(g), "B": tunnel.AllProxies()["SG"]}, nil)
			var n int64
			tick := func() *udpCandidate {
				now = now.Add(udpCheckTick)
				n += udpCheckActiveBytes
				views, _ := currentUDPGroupsWithBytes(map[string]int64{"A": n, "B": n})
				return c.plan(views)
			}
			tick()
			for range 2 {
				cand := tick()
				if cand == nil || cand.group != "A" {
					t.Fatalf("expected a probe for A, got %+v", cand)
				}
				_, cancel := c.beginProbe(cand)
				cancel()
				c.apply(cand, g, udpThrottled)
			}
			if groupFixed(g) != "TCP" {
				t.Fatal("missing automatic hold")
			}
			want := ""
			switch change {
			case "no QUIC":
				p.members = p.members[1:]
			case "no TCP":
				p.members = p.members[:1]
			default:
				if change == "manual TCP" {
					if res := handleChangeProxy(&ChangeProxyParams{GroupName: "A", ProxyName: "TCP"}); res.Message != "" {
						t.Fatal(res.Message)
					}
					want = "TCP"
				}
				p.members = []constant.Proxy{renamedUDPLine{p.members[0]}, p.members[1]}
			}
			p.version++
			now = now.Add(udpCheckEvery)
			if next := tick(); next == nil || next.group != "B" {
				t.Errorf("B did not get the next probe: %+v", next)
			}
			if got := groupFixed(g); got != want {
				t.Errorf("fixed after provider update = %q, want %q", got, want)
			}
		})
	}
}

func TestUDPCheckRejectsStaleMembers(t *testing.T) {
	for _, change := range []string{"TCP offline", "TCP removed", "TCP replaced", "QUIC replaced", "between samples"} {
		t.Run(change, func(t *testing.T) {
			c, original := udpCheckFallback(t)
			p := &udpRefreshProvider{members: original.Proxies()}
			replacements := loadUDPCheckFallback(t).Proxies()
			g, err := outboundgroup.NewFallback(outboundgroup.GroupCommonOption{Name: "SG", URL: vpsProbeURL}, outboundgroup.FallbackOption{}, namedProxy("empty"), []cp.ProxyProvider{p})
			if err != nil {
				t.Fatal(err)
			}
			tunnel.UpdateProxies(map[string]constant.Proxy{"SG": adapter.NewProxy(g)}, nil)
			tick := func(n int64) *udpCandidate {
				views, _ := currentUDPGroupsWithBytes(map[string]int64{"SG": n * udpCheckActiveBytes})
				return c.plan(views)
			}
			tick(0)
			first := tick(1)
			if first == nil {
				t.Fatal("missing initial probe")
			}
			if _, held := c.apply(first, g, udpThrottled); held {
				t.Fatal("first probe held")
			}
			if change == "between samples" {
				p.members = replacements
				p.version++
			}
			cand := tick(2)
			if cand == nil {
				t.Fatal("missing second probe")
			}
			switch change {
			case "TCP offline":
				dead, cancel := context.WithCancel(t.Context())
				cancel()
				tcp := lineIn(g, "TCP")
				_, _ = tcp.URLTest(dead, groupTestURL(g), nil)
				if tcp.AliveForTestUrl(groupTestURL(g)) {
					t.Fatal("TCP still healthy")
				}
			case "TCP removed":
				p.members = p.members[:1]
				p.version++
			case "TCP replaced":
				p.members = []constant.Proxy{p.members[0], replacements[1]}
				p.version++
			case "QUIC replaced":
				p.members = []constant.Proxy{replacements[0], p.members[1]}
				p.version++
			}
			if _, held := c.apply(cand, g, udpThrottled); held || groupFixed(g) != "" {
				t.Fatal("stale probe authorized a TCP switch and closing QUIC connections")
			}
		})
	}
}

type udpRatedLine struct {
	*stallTestLine
	delay uint16
}

func (p *udpRatedLine) LastDelayForTestUrl(string) uint16 { return p.delay }

func TestUDPAmbiguousMembers(t *testing.T) {
	for _, duplicate := range []string{"Q", "TCP", "other"} {
		t.Run(duplicate, func(t *testing.T) {
			url := stallTestNetwork(t)
			line := func(name string, kind constant.AdapterType, delay uint16, fail bool) *udpRatedLine {
				return &udpRatedLine{&stallTestLine{Proxy: namedProxy(name), kind: kind, fail: fail}, delay}
			}
			quic := line("Q", constant.Hysteria2, 10, duplicate != "Q")
			tcp := line("TCP", constant.Vless, 40, false)
			other := line(duplicate, constant.Vless, 80, false)
			if duplicate == "Q" {
				other.kind, other.fail = constant.Hysteria2, true
			}
			a := &udpRefreshProvider{members: []constant.Proxy{other}}
			b := &udpRefreshProvider{members: []constant.Proxy{quic, tcp}}
			if duplicate == "other" {
				b.members = append(b.members, line("other", constant.Vless, 90, false))
			}
			g, err := outboundgroup.NewURLTest(outboundgroup.GroupCommonOption{Name: "A", URL: url}, outboundgroup.URLTestOption{}, namedProxy("empty"), []cp.ProxyProvider{a, b})
			if err != nil {
				t.Fatal(err)
			}
			tunnel.UpdateProxies(map[string]constant.Proxy{"A": adapter.NewProxy(g)}, nil)
			if g.Unwrap(nil, false) != quic {
				t.Fatal("fixture must select the second provider's Q")
			}
			c := newUDPCheck(time.Now)
			tick := func(n int64) *udpCandidate {
				views, _ := currentUDPGroupsWithBytes(map[string]int64{"A": n * udpCheckActiveBytes})
				return c.plan(views)
			}
			tick(0)
			cand := tick(1)
			confirmUDPStall(udpStallState.networkContext(), udpStallState, "Q")
			if duplicate == "other" {
				if cand == nil || groupFixed(g) != "TCP" {
					t.Fatal("unrelated duplicate blocked a unique pair")
				}
			} else if cand != nil || groupFixed(g) != "" || other.dials+quic.dials+tcp.dials != 0 {
				t.Fatalf("ambiguous pair was probed: candidate=%+v fixed=%q dials=%d/%d/%d", cand, groupFixed(g), other.dials, quic.dials, tcp.dials)
			}
		})
	}
}
