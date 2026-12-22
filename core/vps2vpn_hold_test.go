package core

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

func holdProbe(t *testing.T) (url string, up, down func(constant.Proxy)) {
	t.Helper()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	t.Cleanup(server.Close)
	url = server.URL + "/generate_204"
	up = func(p constant.Proxy) {
		if _, err := p.URLTest(context.Background(), url, nil); err != nil {
			t.Fatalf("probe %s: %v", p.Name(), err)
		}
	}
	down = func(p constant.Proxy) {
		dead, cancel := context.WithCancel(context.Background())
		cancel()
		_, _ = p.URLTest(dead, url, nil)
	}
	return url, up, down
}

func heldFallback(t *testing.T, name, url string, members []constant.Proxy) heldGroup {
	t.Helper()
	group := newLocalFallback(t, name, url, outboundgroup.FallbackOption{}, members)
	var names []string
	for _, m := range members {
		names = append(names, m.Name())
	}
	return heldGroup{name: name, group: group, members: names, alive: func(member string) bool {
		for _, m := range members {
			if m.Name() == member {
				return m.AliveForTestUrl(url)
			}
		}
		return false
	}}
}

func TestServerHoldStaysOnTheServerItMovedTo(t *testing.T) {
	url, up, down := holdProbe(t)
	servers := []constant.Proxy{namedProxy("Tokyo"), namedProxy("Osaka")}
	g := heldFallback(t, vpsSmartGroup, url, servers)
	holds := newServerHolds()
	holds.apply([]heldGroup{g})

	down(servers[0])
	holds.apply([]heldGroup{g})
	up(servers[0])
	holds.apply([]heldGroup{g})
	if now := g.group.Now(); now != "Osaka" {
		t.Fatalf("now = %s, want it to stay on Osaka after Tokyo came back", now)
	}

	down(servers[1])
	holds.apply([]heldGroup{g})
	if now := g.group.Now(); now != "Tokyo" {
		t.Fatalf("now = %s, want Tokyo once Osaka is down", now)
	}
	up(servers[1])
	holds.apply([]heldGroup{g})
	if now := g.group.Now(); now != "Tokyo" {
		t.Fatalf("now = %s, want it held on Tokyo", now)
	}
}

func TestServerHoldLeavesTheUsersPickAlone(t *testing.T) {
	url, _, down := holdProbe(t)
	servers := []constant.Proxy{namedProxy("Tokyo"), namedProxy("Osaka"), namedProxy("Seoul")}
	g := heldFallback(t, vpsSmartGroup, url, servers)
	holds := newServerHolds()
	holds.apply([]heldGroup{g})
	g.group.ForceSet("Seoul")
	holds.apply([]heldGroup{g})
	down(servers[0])
	holds.apply([]heldGroup{g})
	if now, fixed := g.group.Now(), fallbackFixed(g.group); now != "Seoul" || fixed != "Seoul" {
		t.Fatalf("now = %s, fixed = %s; want the user's Seoul", now, fixed)
	}
}

func TestServerHoldSurvivesAReload(t *testing.T) {
	url, _, down := holdProbe(t)
	servers := []constant.Proxy{namedProxy("Tokyo"), namedProxy("Osaka")}
	g := heldFallback(t, vpsSmartGroup, url, servers)
	holds := newServerHolds()
	holds.apply([]heldGroup{g})
	down(servers[0])
	holds.apply([]heldGroup{g})

	rebuilt := heldFallback(t, vpsSmartGroup, url, []constant.Proxy{namedProxy("Tokyo"), namedProxy("Osaka")})
	holds.apply([]heldGroup{rebuilt})
	if now := rebuilt.group.Now(); now != "Osaka" {
		t.Fatalf("now = %s, want the rebuilt group back on Osaka", now)
	}
}

func TestServerHoldEndsWhenItsGroupDisappears(t *testing.T) {
	url, _, down := holdProbe(t)
	holds := newServerHolds()
	servers := []constant.Proxy{namedProxy("Tokyo"), namedProxy("Osaka")}
	groups := []heldGroup{
		heldFallback(t, vpsFirstGroup, url, servers),
		heldFallback(t, vpsBusyGroup, url, servers),
	}
	holds.apply(groups)
	down(servers[0])
	holds.apply(groups)
	holds.apply(groups[1:])

	for i, g := range groups {
		groups[i] = heldFallback(t, g.name, url, []constant.Proxy{namedProxy("Tokyo"), namedProxy("Osaka")})
	}
	holds.apply(groups)
	if got := groups[0].group.Now(); got != "Tokyo" {
		t.Errorf("recreated group inherited %q, want its first server", got)
	}
	if got := groups[1].group.Now(); got != "Osaka" {
		t.Errorf("surviving group lost its hold, got %q", got)
	}
}

func TestServerHoldRespectsManualSelectionAndRelease(t *testing.T) {
	url, up, down := holdProbe(t)
	servers := []constant.Proxy{namedProxy("Tokyo"), namedProxy("Osaka"), namedProxy("Seoul")}
	group := newLocalFallback(t, vpsSmartGroup, url, outboundgroup.FallbackOption{}, servers)
	running, smart := isRunning.Swap(true), vpsSmartEnabled.Swap(true)
	smartServerHolds.clear()
	tunnel.UpdateProxies(map[string]constant.Proxy{vpsSmartGroup: adapter.NewProxy(group)}, nil)
	t.Cleanup(func() {
		isRunning.Store(running)
		vpsSmartEnabled.Store(smart)
		tunnel.UpdateProxies(nil, nil)
		smartServerHolds.clear()
	})
	watch := func() { holdSmartServers(smartServerHolds) }
	pick := func(name string) {
		t.Helper()
		if result := handleChangeProxy(&ChangeProxyParams{GroupName: vpsSmartGroup, ProxyName: name}); result.Message != "" {
			t.Fatal(result.Message)
		}
	}
	watch()
	down(servers[0])
	watch()
	up(servers[0])
	watch()
	if got := fallbackFixed(group); got != "Osaka" {
		t.Fatalf("expected an automatic hold after failover, got %q", got)
	}
	if result := handleChangeProxy(&ChangeProxyParams{GroupName: vpsSmartGroup, ProxyName: "missing"}); result.Message == "" {
		t.Fatal("invalid selection succeeded")
	}
	group.ForceSet("") // A reload dropped the underlying fixed pick.
	watch()
	if got := fallbackFixed(group); got != "Osaka" {
		t.Fatalf("rejected pick lost the automatic hold, got %q", got)
	}
	// Pin the very server that was held, then switch back to automatic.
	for _, name := range []string{"Osaka", "Seoul"} {
		pick(name)
		watch()
		if got := fallbackFixed(group); got != name {
			t.Fatalf("manual pick %q became %q", name, got)
		}
		pick("")
		watch()
		if got, fixed := group.Now(), fallbackFixed(group); got != "Tokyo" || fixed != "" {
			t.Fatalf("after releasing %q: now=%q fixed=%q, want automatic Tokyo", name, got, fixed)
		}
	}
}

func TestServerHoldOnlyForFallbacksBetweenServers(t *testing.T) {
	for _, c := range []struct {
		name    string
		members []string
		want    bool
	}{
		{vpsSmartGroup, []string{"Tokyo", "Osaka"}, true},
		{vpsCheapGroup, []string{"Tokyo", "Osaka"}, true},
		{vpsFirstGroup + " (2)", []string{"Tokyo", "Osaka"}, true},
		{vpsSmartGroup, []string{vpsCheapGroup, vpsDearGroup}, false},
		{vpsSmartGroup, []string{vpsFirstGroup, "Seoul"}, false},
		{"Tokyo", []string{"tokyo-hy2", "tokyo-reality"}, false},
		{vpsAIGroup, []string{"Tokyo", "Osaka"}, false},
	} {
		if got := vpsHoldsServers(c.name, c.members); got != c.want {
			t.Errorf("vpsHoldsServers(%q, %v) = %v, want %v", c.name, c.members, got, c.want)
		}
	}
}

func TestServerHoldOutlastsANetworkOutage(t *testing.T) {
	url, up, down := holdProbe(t)
	servers := []constant.Proxy{namedProxy("Tokyo"), namedProxy("Osaka")}
	g := heldFallback(t, vpsSmartGroup, url, servers)
	holds := newServerHolds()
	holds.apply([]heldGroup{g})
	down(servers[0])
	holds.apply([]heldGroup{g})
	down(servers[1])
	holds.apply([]heldGroup{g})
	up(servers[0])
	up(servers[1])
	if !holds.apply([]heldGroup{g}) {
		t.Fatal("the group was not put back on Osaka")
	}
	if now := g.group.Now(); now != "Osaka" {
		t.Fatalf("now = %s, want Osaka once the network is back", now)
	}
}
