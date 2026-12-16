package core

import (
	"context"
	"testing"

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
