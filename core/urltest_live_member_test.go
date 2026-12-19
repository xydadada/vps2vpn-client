package core

import (
	"math"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
)

type changingPickProvider struct {
	fakeProxyProvider
	members []constant.Proxy
	version uint32
}

func (p *changingPickProvider) Proxies() []constant.Proxy { return p.members }
func (p *changingPickProvider) Version() uint32           { return p.version }

func changingPickGroup(t *testing.T, url string, p *changingPickProvider) *outboundgroup.URLTest {
	t.Helper()
	group, err := outboundgroup.NewURLTest(outboundgroup.GroupCommonOption{Name: "server", URL: url},
		outboundgroup.URLTestOption{Tolerance: 50}, namedProxy("empty"), []cp.ProxyProvider{p})
	if err != nil {
		t.Fatal(err)
	}
	return group
}

func TestURLTestLiveMemberBeforeFirstMeasurement(t *testing.T) {
	url, _, down := holdProbe(t)
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	t.Cleanup(target.Close)
	for _, cached := range []bool{false, true} {
		t.Run(map[bool]string{false: "cold", true: "cached"}[cached], func(t *testing.T) {
			failed := adapter.NewProxy(outbound.NewRejectWithOption(outbound.RejectOption{Name: "failed"}))
			live := namedProxy("live")
			p := &changingPickProvider{members: []constant.Proxy{failed, live}}
			group := changingPickGroup(t, url, p)
			if cached && group.Now() != "failed" {
				t.Fatal("expected the first unmeasured member before the failed check")
			}
			down(failed)
			if failed.AliveForTestUrl(url) || !live.AliveForTestUrl(url) ||
				live.LastDelayForTestUrl(url) != math.MaxUint16 || failed.LastDelayForTestUrl(url) != math.MaxUint16 {
				t.Fatal("failed and unmeasured lines must start with the same delay")
			}
			rig := labRig{proxy: adapter.NewProxy(group), traffic: uint16(target.Listener.Addr().(*net.TCPAddr).Port)}
			if !rig.request() || group.Now() != "live" {
				t.Fatal("first request did not reach the unmeasured live member")
			}
			down(live)
			if group.Now() != "failed" {
				t.Fatal("the all-down fallback must still be the first member")
			}
		})
	}
}

func TestURLTestLiveMemberAfterSameNameUpdate(t *testing.T) {
	for _, mode := range []string{"cached", "recomputed", "manual"} {
		t.Run(mode, func(t *testing.T) {
			old := &networkPickMember{namedProxy("b"), 10}
			a := &networkPickMember{namedProxy("a"), 80}
			p := &changingPickProvider{members: []constant.Proxy{a, old}}
			group := changingPickGroup(t, "", p)
			if mode == "manual" {
				group.ForceSet("b")
			}
			if group.Unwrap(nil, true) != old {
				t.Fatal("incorrect initial pick")
			}
			replacement := &networkPickMember{namedProxy("b"), 100}
			p.members = []constant.Proxy{a, replacement}
			p.version++
			if mode == "recomputed" {
				group.ForceSet("")
			}
			if got := group.Unwrap(nil, true); got != replacement {
				t.Fatal("the selected name must refer to the new provider object within tolerance")
			}
			slower := &networkPickMember{namedProxy("b"), 220}
			p.members = []constant.Proxy{a, slower}
			p.version++
			want := a
			if mode == "manual" {
				want = slower
			}
			if got := group.Unwrap(nil, false); got != want {
				t.Fatal("did not re-evaluate tolerance against the current members")
			}
		})
	}
}

func TestURLTestLiveMemberToleranceIncludesFirstAndDoesNotWrap(t *testing.T) {
	a := &networkPickMember{namedProxy("a"), 65000}
	b := &networkPickMember{namedProxy("b"), 65500}
	p := &changingPickProvider{members: []constant.Proxy{a, b}}
	group := changingPickGroup(t, "", p)
	if group.Now() != "a" {
		t.Fatal("incorrect initial pick")
	}
	a.delay = 65520
	group.ForceSet("")
	if group.Now() != "a" {
		t.Fatal("first member was within 50 ms of the best delay")
	}
	a.delay = math.MaxUint16
	group.ForceSet("")
	if group.Now() != "b" {
		t.Fatal("an unmeasured member must yield to a measured one")
	}
}

func TestURLTestSameNameProviders(t *testing.T) {
	for _, scenario := range []string{"unchanged", "same-provider replacement", "ambiguous replacement", "provider removed", "outside tolerance"} {
		t.Run(scenario, func(t *testing.T) {
			member := func(provider string, delay uint16) *networkPickMember {
				return &networkPickMember{adapter.NewProxy(outbound.NewBase(outbound.BaseOption{Name: "same", ProviderName: provider})), delay}
			}
			first, second := "one", "two"
			if scenario == "unchanged" || scenario == "ambiguous replacement" {
				first, second = "", ""
			}
			a, b := member(first, 10), member(second, 25)
			p := &changingPickProvider{members: []constant.Proxy{a}}
			q := &changingPickProvider{members: []constant.Proxy{b}}
			group, err := outboundgroup.NewURLTest(outboundgroup.GroupCommonOption{Name: "server"},
				outboundgroup.URLTestOption{Tolerance: 50}, namedProxy("empty"), []cp.ProxyProvider{p, q})
			if err != nil {
				t.Fatal(err)
			}
			if group.Unwrap(nil, false) != a {
				t.Fatal("initial pick was not the fastest provider")
			}
			want := a
			switch scenario {
			case "unchanged":
				q.version++
			case "same-provider replacement":
				want = member(first, 40)
				p.members = []constant.Proxy{want}
				p.version++
			case "ambiguous replacement":
				want = member(first, 15)
				p.members = []constant.Proxy{want}
				p.version++
			case "provider removed":
				want = &networkPickMember{namedProxy("other"), 12}
				p.members = []constant.Proxy{want}
				p.version++
			case "outside tolerance":
				a.delay = 90
				q.version++
				want = b
			}
			if group.Unwrap(nil, false) != want {
				t.Fatal("same-name member took another provider's tolerance")
			}
		})
	}
}
