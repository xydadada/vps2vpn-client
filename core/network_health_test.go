package core

import (
	"context"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/adapter/provider"
	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/tunnel"
)

type networkProvider struct {
	fakeProxyProvider
	nodes []constant.Proxy
	check func()
}

func (p *networkProvider) Proxies() []constant.Proxy { return p.nodes }
func (p *networkProvider) HealthCheck()              { p.check() }

type networkGroup struct {
	providerGroupAdapter
	invalidated atomic.Bool
}

func (g *networkGroup) InvalidateNetworkPick() { g.invalidated.Store(true) }

func networkTestGroup(name string, providers ...cp.ProxyProvider) constant.Proxy {
	return adapter.NewProxy(&networkGroup{providerGroupAdapter: providerGroupAdapter{
		ProxyAdapter: outbound.NewRejectWithOption(outbound.RejectOption{Name: name}), providers: providers,
	}})
}

func nextNetworkCheck(t *testing.T, checks <-chan string) string {
	t.Helper()
	select {
	case name := <-checks:
		return name
	case <-time.After(3 * time.Second):
		t.Fatal("no next health check")
		return ""
	}
}

func TestNetworkChangeChecksNestedGroupsBeforeTheirParents(t *testing.T) {
	checks := make(chan string, 12)
	makeGroup := func(name string, nodes ...constant.Proxy) constant.Proxy {
		return networkTestGroup(name, &networkProvider{nodes: nodes, check: func() {
			for _, n := range nodes {
				if !n.Adapter().(*networkGroup).invalidated.Load() {
					checks <- "cached " + n.Name()
				}
			}
			checks <- name
		}})
	}
	server := makeGroup("server")
	tier := makeGroup("tier", server, server)
	top := makeGroup(vpsSmartGroup, tier)
	tunnel.UpdateProxies(map[string]constant.Proxy{vpsSmartGroup: top, "unrelated": makeGroup("other")}, nil)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })
	handleHostNetworkChanged()
	for _, want := range []string{"server", "tier", vpsSmartGroup} {
		if got := nextNetworkCheck(t, checks); got != want {
			t.Fatalf("checked %q, want %q", got, want)
		}
	}
}

type networkProbe struct {
	constant.Proxy
	calls   atomic.Int32
	checked chan string
}

func (p *networkProbe) URLTest(context.Context, string, utils.IntRanges[uint16]) (uint16, error) {
	p.calls.Add(1)
	p.checked <- "line"
	return 5, nil
}

func TestNetworkChangeDoesNotReuseRecentProviderResult(t *testing.T) {
	checks := make(chan string, 5)
	line := &networkProbe{Proxy: namedProxy("line"), checked: checks}
	nodes := []constant.Proxy{line}
	pd, err := provider.NewCompatibleProvider("pool", nodes, provider.NewHealthCheck(nodes, "http://192.0.2.1/", 500, 0, true, nil))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = pd.Close() })
	pd.HealthCheck()
	pd.HealthCheck()
	if line.calls.Load() != 1 {
		t.Fatal("the fixture must start with a cached result")
	}
	nextNetworkCheck(t, checks)
	tunnel.UpdateProxies(map[string]constant.Proxy{vpsSmartGroup: networkTestGroup(vpsSmartGroup, pd)}, nil)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })
	handleNetworkReset()
	if got := nextNetworkCheck(t, checks); got != "line" {
		t.Fatal(got)
	}
}
func TestNetworkLayersShareWorkAcrossRootsAndIgnoreCycles(t *testing.T) {
	var calls atomic.Int32
	shared := &networkProvider{check: func() { calls.Add(1) }}
	left := networkTestGroup("left", shared)
	right := networkTestGroup("right", shared)
	shared.nodes = []constant.Proxy{left}
	first := &networkProvider{nodes: []constant.Proxy{left, right}, check: func() { calls.Add(1) }}
	second := &networkProvider{nodes: []constant.Proxy{right}, check: func() { calls.Add(1) }}
	unrelated := &networkProvider{check: func() { t.Error("walked an unrelated group") }}
	proxies := map[string]constant.Proxy{
		vpsSmartGroup: networkTestGroup(vpsSmartGroup, first),
		vpsAIGroup:    networkTestGroup(vpsAIGroup, second),
		"other":       networkTestGroup("other", unrelated),
	}
	layers := networkLayers(proxies)
	if len(layers) != 2 || len(layers[0].providers) != 1 || len(layers[1].providers) != 2 {
		t.Fatalf("unexpected layers: %+v", layers)
	}
	checkNetworkGroups(proxies, routeState().CoreEpoch)
	if got := calls.Load(); got != 3 {
		t.Fatalf("checks = %d, want 3", got)
	}
}

func TestNetworkChangeAbandonsParentsAfterAnotherReset(t *testing.T) {
	started := make(chan string, 2)
	release := make(chan struct{})
	done := make(chan struct{})
	child := networkTestGroup("child", &networkProvider{check: func() { started <- "child"; <-release }})
	top := networkTestGroup(vpsSmartGroup, &networkProvider{nodes: []constant.Proxy{child}, check: func() { started <- "parent" }})
	epoch := routeState().CoreEpoch
	go func() {
		defer close(done)
		checkNetworkGroups(map[string]constant.Proxy{vpsSmartGroup: top}, epoch)
	}()
	if got := nextNetworkCheck(t, started); got != "child" {
		t.Fatal(got)
	}
	bumpRouteEpoch()
	close(release)
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("stale check did not finish")
	}
	if len(started) != 0 || child.Adapter().(*networkGroup).invalidated.Load() {
		t.Fatal("old round changed a pick or started a parent check")
	}
}

func TestNetworkChangeChecksIndependentProvidersTogether(t *testing.T) {
	checks := make(chan string, 3)
	release := make(chan struct{})
	done := make(chan struct{})
	defer func() { close(release); <-done }()
	leaf := func(name string) constant.Proxy {
		return networkTestGroup(name, &networkProvider{check: func() { checks <- name; <-release }})
	}
	top := networkTestGroup(vpsSmartGroup, &networkProvider{nodes: []constant.Proxy{leaf("a"), leaf("b")}, check: func() { checks <- "parent" }})
	epoch := routeState().CoreEpoch
	go func() { defer close(done); checkNetworkGroups(map[string]constant.Proxy{vpsSmartGroup: top}, epoch) }()
	a, b := nextNetworkCheck(t, checks), nextNetworkCheck(t, checks)
	if a == b || a == "parent" || b == "parent" {
		t.Fatalf("first checks = %s and %s", a, b)
	}
}
