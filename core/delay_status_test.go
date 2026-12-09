package core

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"syscall"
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

func TestConfiguredTestOptionsCombined(t *testing.T) {
	const url = "http://check.example/generate_204"
	node := namedProxy("node")
	s204, err := utils.NewUnsignedRanges[uint16]("204")
	if err != nil {
		t.Fatal(err)
	}
	h1 := provider.NewHealthCheck([]constant.Proxy{node}, url, 3000, 0, true, s204)
	p1, err := provider.NewCompatibleProvider("fast", []constant.Proxy{node}, h1)
	if err != nil {
		t.Fatal(err)
	}
	h2 := provider.NewHealthCheck([]constant.Proxy{node}, url, 7000, 0, true, s204)
	p2, err := provider.NewCompatibleProvider("slow", []constant.Proxy{node}, h2)
	if err != nil {
		t.Fatal(err)
	}
	tunnel.UpdateProxies(
		map[string]constant.Proxy{"node": node},
		map[string]cp.ProxyProvider{"fast": p1, "slow": p2},
	)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	options := configuredTestOptions("node", url)
	if options.timeout.Milliseconds() != 7000 {
		t.Fatalf("timeout = %v, want 7s", options.timeout)
	}
	if got := options.expectedStatus.String(); got != "204" {
		t.Fatalf("status = %s, want 204", got)
	}
}

func BenchmarkConfiguredTestOptions(b *testing.B) {
	const url = "http://check.example/generate_204"
	s204, _ := utils.NewUnsignedRanges[uint16]("204")
	nodes := make([]constant.Proxy, 60)
	proxyMap := make(map[string]constant.Proxy, len(nodes))
	for i := range nodes {
		name := "node-" + string(rune('a'+i%26)) + string(rune('0'+i/26))
		nodes[i] = namedProxy(name)
		proxyMap[name] = nodes[i]
	}
	target := nodes[len(nodes)-1].Name()
	providers := make(map[string]cp.ProxyProvider, 8)
	for i := range 8 {
		name := "group-" + string(rune('a'+i))
		h := provider.NewHealthCheck(nodes, url, uint(3000+i*500), 0, true, s204)
		pd, err := provider.NewCompatibleProvider(name, nodes, h)
		if err != nil {
			b.Fatal(err)
		}
		providers[name] = pd
	}
	tunnel.UpdateProxies(proxyMap, providers)
	b.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	b.ReportAllocs()
	b.ResetTimer()
	for range b.N {
		options := configuredTestOptions(target, url)
		if options.timeout == 0 || len(options.expectedStatus) == 0 {
			b.Fatal("unexpected empty options")
		}
	}
}

// A policy the check rejects reads as a failure, not as milliseconds.
func TestTestDelayReportsAStatusTheCheckRejects(t *testing.T) {
	url := statusServer(t, http.StatusServiceUnavailable)
	node := namedProxy("node")
	pd := statusCheckedProvider(t, "group", url, "204", node)
	tunnel.UpdateProxies(map[string]constant.Proxy{"node": node}, map[string]cp.ProxyProvider{"group": pd})
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	delay := handleTestDelay(&TestDelayParams{ProxyName: "node", TestUrl: url, Timeout: 5000})
	if delay == nil || delay.Value != delayFailed || delay.Kind != delayStatusRejected {
		t.Fatalf("delay = %+v, want a status rejection", delay)
	}
}

// A diagnostic test of the checked url times a 503 but leaves the record the
// health check made: the proxy stays down for the groups.
func TestDiagnosticTestLeavesHealthAlone(t *testing.T) {
	url := statusServer(t, http.StatusServiceUnavailable)
	node := namedProxy("node")
	pd := statusCheckedProvider(t, "group", url, "204", node)
	tunnel.UpdateProxies(map[string]constant.Proxy{"node": node}, map[string]cp.ProxyProvider{"group": pd})
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	s204, _ := utils.NewUnsignedRanges[uint16]("204")
	if _, err := node.URLTest(t.Context(), url, s204); err != nil {
		t.Fatal(err)
	}
	before := len(node.ExtraDelayHistories()[url].History)

	delay := handleTestDelay(&TestDelayParams{ProxyName: "node", TestUrl: url, Timeout: 5000, Diagnostic: true})
	if delay == nil || delay.Value <= 0 || delay.Status != http.StatusServiceUnavailable || delay.Kind != delayOK {
		t.Fatalf("delay = %+v, want a positive delay with status 503", delay)
	}
	if node.AliveForTestUrl(url) {
		t.Error("a diagnostic test marked the proxy alive")
	}
	if after := len(node.ExtraDelayHistories()[url].History); after != before {
		t.Errorf("history grew from %d to %d records", before, after)
	}
}

// Checks that disagree on the status get no verdict from a manual test.
func TestTestDelayOnlyObservesWhenChecksDisagree(t *testing.T) {
	url := statusServer(t, http.StatusOK)
	node := namedProxy("node")
	strict := statusCheckedProvider(t, "strict", url, "204", node)
	loose := statusCheckedProvider(t, "loose", url, "200-299", node)
	tunnel.UpdateProxies(map[string]constant.Proxy{"node": node}, map[string]cp.ProxyProvider{"strict": strict, "loose": loose})
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	delay := handleTestDelay(&TestDelayParams{ProxyName: "node", TestUrl: url, Timeout: 5000})
	if delay == nil || delay.Value <= 0 || delay.Status != http.StatusOK {
		t.Fatalf("delay = %+v, want an observed 200", delay)
	}
	if len(node.ExtraDelayHistories()[url].History) != 0 {
		t.Error("a test under disagreeing checks wrote a health record")
	}
}

func TestDelayErrorKind(t *testing.T) {
	for _, c := range []struct {
		err  error
		want delayKind
	}{
		{context.DeadlineExceeded, delayTimeout},
		{&net.DNSError{Err: "no such host", Name: "x.invalid"}, delayDNS},
		{&net.OpError{Op: "dial", Err: syscall.ECONNREFUSED}, delayRefused},
		{errors.New("remote error: tls: handshake failure"), delayTLS},
		{errors.New("EOF"), delayError},
	} {
		if got := delayErrorKind(c.err); got != c.want {
			t.Errorf("%v: got %s, want %s", c.err, got, c.want)
		}
	}
}
