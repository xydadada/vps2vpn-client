package core

import (
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"slices"
	"testing"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
)

func TestVpsSmartPreservesDynamicSelectorTraffic(t *testing.T) {
	vpsOn(t)
	traffic := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	t.Cleanup(traffic.Close)
	port := uint16(traffic.Listener.Addr().(*net.TCPAddr).Port)
	node := func(name string, mode labMode) map[string]any {
		line := newLabLine(t, 0)
		line.set(mode)
		return map[string]any{"name": name, "type": "socks5", "server": "127.0.0.1", "port": line.port()}
	}
	for _, source := range []string{"filtered", "provider", "same-name-provider"} {
		t.Run(source, func(t *testing.T) {
			for _, enhanced := range []bool{false, true} {
				raw := config.DefaultRawConfig()
				raw.Proxy = []map[string]any{node("Other A", labReset), node("Other B", labReset)}
				working := node("Working", labOK)
				manual := node("Working 2", labOK)
				group := map[string]any{"name": "Proxy", "type": "select"}
				if source == "filtered" {
					raw.Proxy = append(raw.Proxy, working, manual)
					group["include-all-proxies"] = true
					group["filter"] = "^Working"
				} else {
					name := "Subscription"
					if source == "same-name-provider" {
						name = "Proxy"
					}
					raw.ProxyProvider = map[string]map[string]any{name: {"type": "inline", "payload": []any{working, manual}}}
					group["use"] = []any{name}
				}
				raw.ProxyGroup = []map[string]any{group}
				raw.Rule = []string{"MATCH,Proxy"}
				if enhanced {
					vps2vpnEnhance(raw, 0)
				}
				for _, g := range raw.ProxyGroup {
					if g["url"] != nil {
						g["url"] = traffic.URL
					}
				}
				cfg, err := vpsParse(t, raw)
				if err != nil {
					t.Fatalf("enhanced=%v: %v", enhanced, err)
				}
				for name := range raw.ProxyProvider {
					pd := cfg.Providers[name]
					if err := pd.Initial(); err != nil {
						t.Fatal(err)
					}
					t.Cleanup(func() { _ = pd.(io.Closer).Close() })
				}
				rig := labRig{proxy: cfg.Proxies["Proxy"], traffic: port}
				selected := rig.proxy.Unwrap(&constant.Metadata{}, false)
				if ok := rig.request(); !ok || selected.Name() != "Working" {
					t.Errorf("enhanced=%v: selected %q, HTTP 200=%v, want Working and HTTP 200", enhanced, selected.Name(), ok)
				}
				selector := rig.proxy.Adapter().(*outboundgroup.Selector)
				if err := selector.Set("Working 2"); err != nil || selector.Now() != "Working 2" || !rig.request() {
					t.Errorf("enhanced=%v: manual selection failed: %v", enhanced, err)
				}
				if err := selector.Set("Other A"); err == nil {
					t.Error("unrelated static proxy was selectable")
				}
				if len(raw.Rule) != 1 {
					t.Error("AI rules bypass the provider's selection")
				}
			}
		})
	}
}

func TestVpsSmartKeepsSubscriptionSelectionPolicy(t *testing.T) {
	vpsOn(t)
	for _, tc := range []struct {
		name   string
		policy map[string]any
	}{
		{"use", map[string]any{"use": []string{"Feed"}}},
		{"mixed", map[string]any{"use": []any{"Feed"}, "proxies": []any{"A"}}},
		{"include", map[string]any{"include-all": true}},
		{"providers", map[string]any{"include-all-providers": 1}},
		{"filtered", map[string]any{"include-all-proxies": true, "filter": "^A"}},
		{"excluded", map[string]any{"proxies": []any{"A", "B"}, "exclude-filter": "^B"}},
		{"type", map[string]any{"proxies": []any{"A", "B"}, "exclude-type": "ss"}},
		{"default", map[string]any{"proxies": []any{"A", "B"}, "default-selected": "B"}},
		{"auto", map[string]any{"type": "url-test", "use": []any{"Feed"}}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			raw := config.DefaultRawConfig()
			raw.Proxy = []map[string]any{
				{"name": "A", "type": "socks5", "server": "192.0.2.1", "port": 1080},
				{"name": "B", "type": "socks5", "server": "192.0.2.2", "port": 1080},
			}
			pool := map[string]any{"name": "Pool", "type": "select"}
			for k, v := range tc.policy {
				pool[k] = v
			}
			raw.ProxyGroup = []map[string]any{
				{"name": "Corp", "type": "select", "proxies": []any{"B"}},
				{"name": "Final", "type": "select", "proxies": []string{"Pool", "DIRECT"}},
				pool,
			}
			raw.Rule = []string{"DOMAIN,corp.invalid,Corp", "MATCH,Final"}
			want := 2
			if pool["type"] != "select" {
				want = 1
			}
			if got, _ := vpsMainSelector(raw.ProxyGroup, raw.Rule); got != want {
				t.Errorf("main selector = %d, want %d", got, want)
			}
			if got := vps2vpnEnhanceResult(raw, 0); got.selectIndex != -1 || len(raw.ProxyGroup) != 3 || len(raw.Rule) != 2 {
				t.Fatalf("changed the subscription route: %+v", got)
			}
			if !slices.Equal(raw.ProxyGroup[0]["proxies"].([]any), []any{"B"}) {
				t.Error("changed the earlier policy group")
			}
			raw.Rule[1] = "MATCH,Pool"
			if pool["type"] != "select" {
				want = -1
			}
			if got, _ := vpsMainSelector(raw.ProxyGroup, raw.Rule); got != want {
				t.Errorf("direct MATCH selector = %d, want %d", got, want)
			}
			if got := vps2vpnEnhanceResult(raw, -1); got.selectIndex != -1 || len(raw.ProxyGroup) != 3 {
				t.Fatalf("changed the direct MATCH route: %+v", got)
			}
		})
	}
}

func TestVpsSmartIgnoresInactiveSelectionPolicy(t *testing.T) {
	vpsOn(t)
	raw := vpsTestRaw("MATCH,Proxy")
	raw.ProxyGroup[0]["include-all"] = false
	raw.ProxyGroup[0]["include-all-proxies"] = 0
	raw.ProxyGroup[0]["use"] = []string{}
	raw.ProxyGroup = append(raw.ProxyGroup, map[string]any{
		"name": "Filtered", "type": "select", "include-all-proxies": true, "filter": "^SG",
	})
	if got := vps2vpnEnhanceResult(raw, 0); got.selectIndex != 0 || got.addedRules == 0 {
		t.Fatalf("static main route lost smart lines: %+v", got)
	}
}

func TestVpsSmartPreservesPolicyBelowAutomaticGroups(t *testing.T) {
	vpsOn(t)
	for _, tc := range []struct {
		name    string
		rules   []string
		members []string
	}{
		{"first fallback", []string{"MATCH,Final"}, []string{"Filtered"}},
		{"later fallback", []string{"MATCH,Final"}, []string{"A", "Filtered"}},
		{"direct match", []string{"MATCH,Auto"}, []string{"Filtered"}},
		{"implicit main", nil, []string{"Filtered"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			raw := config.DefaultRawConfig()
			raw.Rule = slices.Clone(tc.rules)
			raw.Proxy = []map[string]any{
				{"name": "A", "type": "socks5", "server": "192.0.2.1", "port": 1080},
				{"name": "B", "type": "socks5", "server": "192.0.2.2", "port": 1080},
			}
			raw.ProxyGroup = []map[string]any{
				{"name": "Final", "type": "select", "proxies": []any{"Auto", "DIRECT"}},
				{"name": "Auto", "type": "fallback", "proxies": tc.members},
				{"name": "Filtered", "type": "select", "include-all-proxies": true, "filter": "^B$"},
			}
			result := vps2vpnEnhanceResult(raw, 0)
			cfg, err := vpsParse(t, raw)
			if err != nil {
				t.Fatal(err)
			}
			if got := groupNow(t, cfg.Proxies["Final"]); got != "Auto" {
				t.Errorf("Final = %q, want Auto", got)
			}
			if got := groupNow(t, cfg.Proxies["Filtered"]); got != "B" {
				t.Errorf("Filtered = %q, want B", got)
			}
			if len(raw.ProxyGroup) != 3 || !slices.Equal(raw.Rule, tc.rules) {
				t.Errorf("overrode subscription policy: %+v", result)
			}
		})
	}
}

func TestVpsSmartWalksAutomaticBranchesOnce(t *testing.T) {
	groups := []map[string]any{
		{"name": "Final", "type": "select", "proxies": []any{"Auto", "Pool"}},
		{"name": "Auto", "type": "url-test", "proxies": []any{"A", "Backup"}},
		{"name": "Backup", "type": "fallback", "proxies": []string{"Auto", "Pool"}},
		{"name": "Pool", "type": "select", "proxies": []string{"A", "B"}, "default-selected": "B"},
	}
	if i, _, preserve := vpsMainRoute(groups, []string{"MATCH,Final"}); i != 0 || !preserve {
		t.Fatalf("nested default-selected lost: main=%d preserve=%t", i, preserve)
	}
	groups[2]["proxies"] = []any{"Auto", "B"}
	if i, _, preserve := vpsMainRoute(groups, []string{"MATCH,Final"}); i != 0 || preserve {
		t.Fatalf("inactive manual option blocked enhancement: main=%d preserve=%t", i, preserve)
	}
}
