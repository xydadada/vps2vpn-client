package core

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/constant"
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
