package core

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/metacubex/mihomo/adapter/provider"
	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/tunnel"
)

func statusServer(t *testing.T, status int) string {
	t.Helper()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(status)
	}))
	t.Cleanup(server.Close)
	return server.URL
}

func statusCheckedProvider(t *testing.T, name, url, expected string, proxies ...constant.Proxy) cp.ProxyProvider {
	t.Helper()
	status, err := utils.NewUnsignedRanges[uint16](expected)
	if err != nil {
		t.Fatal(err)
	}
	health := provider.NewHealthCheck(proxies, url, 0, 0, true, status)
	pd, err := provider.NewCompatibleProvider(name, proxies, health)
	if err != nil {
		t.Fatalf("NewCompatibleProvider: %v", err)
	}
	return pd
}

// A manual test of the url a health check expects 204 from must not mark a
// proxy answering 503 alive for that url: fallback and url-test pick by it.
func TestTestDelayKeepsToTheStatusTheHealthCheckExpects(t *testing.T) {
	url := statusServer(t, http.StatusServiceUnavailable)
	node := namedProxy("node")
	pd := statusCheckedProvider(t, "group", url, "204", node)
	tunnel.UpdateProxies(map[string]constant.Proxy{"node": node}, map[string]cp.ProxyProvider{"group": pd})
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	delay := handleTestDelay(&TestDelayParams{ProxyName: "node", TestUrl: url, Timeout: 5000})
	if delay == nil {
		t.Fatal("handleTestDelay got no slot")
	}
	if node.AliveForTestUrl(url) {
		t.Error("a 503 the health check rejects marked the proxy alive for its url")
	}
}

// Any other url (a site test) keeps accepting any status: a 503 is still an
// answer that went through the proxy.
func TestTestDelayAcceptsAnyStatusForAUrlNoCheckTests(t *testing.T) {
	checked := statusServer(t, http.StatusNoContent)
	site := statusServer(t, http.StatusServiceUnavailable)
	node := namedProxy("node")
	pd := statusCheckedProvider(t, "group", checked, "204", node)
	tunnel.UpdateProxies(map[string]constant.Proxy{"node": node}, map[string]cp.ProxyProvider{"group": pd})
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	delay := handleTestDelay(&TestDelayParams{ProxyName: "node", TestUrl: site, Timeout: 5000})
	if delay == nil || delay.Value <= 0 {
		t.Fatalf("delay = %+v, want a positive delay for a site that answered", delay)
	}
}

func TestConfiguredExpectedStatus(t *testing.T) {
	const url = "http://check.example/generate_204"
	node, other := namedProxy("node"), namedProxy("other")
	same := statusCheckedProvider(t, "a", url, "204", node)
	alsoSame := statusCheckedProvider(t, "b", url, "204", node)
	differs := statusCheckedProvider(t, "c", url, "200-299", node)
	elsewhere := statusCheckedProvider(t, "d", url, "200", other)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	for _, c := range []struct {
		name      string
		providers map[string]cp.ProxyProvider
		want      string
	}{
		{"one check", map[string]cp.ProxyProvider{"a": same}, "204"},
		{"checks that agree", map[string]cp.ProxyProvider{"a": same, "b": alsoSame}, "204"},
		{"checks that disagree", map[string]cp.ProxyProvider{"a": same, "c": differs}, "*"},
		{"a check of other proxies", map[string]cp.ProxyProvider{"d": elsewhere}, "*"},
		{"no check", nil, "*"},
	} {
		tunnel.UpdateProxies(map[string]constant.Proxy{"node": node, "other": other}, c.providers)
		if got := configuredExpectedStatus("node", url).String(); got != c.want {
			t.Errorf("%s: got %s, want %s", c.name, got, c.want)
		}
		if got := configuredExpectedStatus("node", url+"?other").String(); got != "*" {
			t.Errorf("%s: an untested url got %s, want *", c.name, got)
		}
	}
}
