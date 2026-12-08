package core

import (
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/tunnel"
)

func TestUDPJudge(t *testing.T) {
	const mbit = 1e6 / 8
	cases := []struct {
		name         string
		udp, tcp     float64
		udpOK, tcpOK bool
		want         udpVerdict
	}{
		// Lab 2026-12-03 (#173), Mbit/s, single download.
		{"clean: QUIC slower but fine", 796 * mbit, 1729 * mbit, true, true, udpKeep},
		{"lossy", 406 * mbit, 455 * mbit, true, true, udpRecovered},
		{"bad, QUIC stalled", 1.16 * mbit, 146 * mbit, true, true, udpThrottled},
		{"UDP policed", 6.4 * mbit, 950 * mbit, true, true, udpThrottled},
		{"UDP policed hard", 1.5 * mbit, 947 * mbit, true, true, udpThrottled},
		{"QUIC download failed", 0, 50 * mbit, false, true, udpThrottled},
		{"TCP failed: no verdict", 1 * mbit, 0, true, false, udpKeep},
		{"both slow alike", 2 * mbit, 3 * mbit, true, true, udpRecovered},
	}
	for _, c := range cases {
		if got := udpJudge(c.udp, c.udpOK, c.tcp, c.tcpOK); got != c.want {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
		}
	}
}

func TestUDPCheckHoldsAfterTwoStrikesAndReleases(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	c := newUDPCheck(func() time.Time { return now })
	id := new(int)
	view := func(bytes int64, nowLine, fixed string) []udpGroupView {
		return []udpGroupView{{name: "⚡ SG", id: id, now: nowLine, fixed: fixed, udpNow: nowLine == "SG HY2",
			bestTCP: "SG Reality", bytes: bytes}}
	}
	var b int64
	tick := func(nowLine, fixed string, active bool) *udpCandidate {
		now = now.Add(udpCheckTick)
		if active {
			b += udpCheckActiveBytes
		}
		return c.plan(view(b, nowLine, fixed))
	}
	if tick("SG HY2", "", true) != nil {
		t.Fatal("a group seen for the first time has no traffic baseline yet")
	}
	if tick("SG HY2", "", false) != nil {
		t.Fatal("an idle group must not be measured")
	}
	cand := tick("SG HY2", "", true)
	if cand == nil || cand.udpLine != "SG HY2" || cand.tcpLine != "SG Reality" || cand.confirm {
		t.Fatalf("first check: %+v", cand)
	}
	if hold, _ := c.record(cand, id, udpThrottled); hold {
		t.Fatal("one throttled verdict must not hold the group")
	}
	cand = tick("SG HY2", "", true)
	if cand == nil || !cand.confirm {
		t.Fatalf("confirming check expected: %+v", cand)
	}
	if hold, _ := c.record(cand, id, udpThrottled); !hold {
		t.Fatal("two throttled verdicts in a row hold the group")
	}
	if tick("SG Reality", "SG Reality", true) != nil {
		t.Fatal("a held group waits for the next period")
	}
	now = now.Add(udpCheckEvery)
	cand = tick("SG Reality", "SG Reality", true)
	if cand == nil || !cand.releasing || cand.udpLine != "SG HY2" {
		t.Fatalf("re-check of a held group: %+v", cand)
	}
	if _, release := c.record(cand, id, udpKeep); release {
		t.Fatal("in between: keep holding")
	}
	now = now.Add(udpCheckEvery)
	cand = tick("SG Reality", "SG Reality", true)
	if _, release := c.record(cand, id, udpRecovered); !release {
		t.Fatal("recovered QUIC is let go")
	}
}

func TestUDPCheckLeavesHandPicksAndResets(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	c := newUDPCheck(func() time.Time { return now })
	id := new(int)
	var b int64
	tick := func(fixed string) *udpCandidate {
		now = now.Add(udpCheckTick)
		b += udpCheckActiveBytes
		return c.plan([]udpGroupView{{name: "g", id: id, now: "HY2", fixed: fixed, udpNow: true, bestTCP: "R", bytes: b}})
	}
	tick("")
	if cand := tick("HY2"); cand != nil {
		t.Fatalf("a line fixed by someone else stays: %+v", cand)
	}
	cand := tick("")
	c.record(cand, id, udpThrottled)
	cand = tick("")
	if hold, _ := c.record(cand, id, udpThrottled); !hold {
		t.Fatal("hold expected")
	}
	if held := c.reset(); held["g"] != "R" {
		t.Fatalf("reset answers held groups: %v", held)
	}
	if cand := tick(""); cand == nil || cand.releasing {
		t.Fatalf("after a network change the group is measured afresh: %+v", cand)
	}
	// A config load makes a new group object: no stale verdict carries over.
	if hold, _ := c.record(&udpCandidate{group: "g"}, new(int), udpThrottled); hold {
		t.Fatal("verdict for a replaced group must be ignored")
	}
}

// A subscription's own server group is a fallback with Hysteria 2 first; it
// is checked too, and only ever held on a TCP line of that same server.
func TestUDPCheckCoversOneServersFallback(t *testing.T) {
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		vpsHy2("SG Hysteria2", "192.0.2.1"),
		vpsReality("US Reality", "192.0.2.9"),
		vpsReality("SG Reality", "192.0.2.1"),
		vpsReality("US only", "192.0.2.9"),
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "SG", "type": "fallback", "proxies": []any{"SG Hysteria2", "US Reality", "SG Reality"},
			"url": vpsProbeURL, "interval": 300, "lazy": true},
		{"name": "US", "type": "fallback", "proxies": []any{"US Reality", "US only"},
			"url": vpsProbeURL, "interval": 300, "lazy": true},
	}
	raw.Rule = []string{"MATCH,SG"}
	cfg, err := vpsParse(t, raw)
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	tunnel.UpdateProxies(cfg.Proxies, cfg.Providers)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	views, groups := currentUDPGroups()
	var names []string
	for _, v := range views {
		names = append(names, v.name)
	}
	if !slices.Equal(names, []string{"SG"}) {
		t.Fatalf("groups = %v, want only SG (US has no QUIC line)", names)
	}
	v := views[0]
	if !v.udpNow || v.now != "SG Hysteria2" || v.bestTCP != "SG Reality" {
		t.Fatalf("SG view = %+v, want held on SG Reality, never US Reality", v)
	}
	groups["SG"].ForceSet("SG Reality")
	if got := groupFixed(groups["SG"]); got != "SG Reality" {
		t.Fatalf("fixed = %q", got)
	}
}

func TestUDPProbeURLsAndFallbackRetry(t *testing.T) {
	urls := udpProbeURLs()
	if len(urls) < 2 {
		t.Fatalf("expected fallback URLs with default udpCheckURL, got %v", urls)
	}
	orig := udpCheckURL
	t.Cleanup(func() { udpCheckURL = orig })
	udpCheckURL = "http://192.0.2.1/custom?bytes=%d"
	if custom := udpProbeURLs(); len(custom) != 1 || custom[0] != "http://192.0.2.1/custom?bytes=4000000" {
		t.Fatalf("custom udpProbeURLs = %v", custom)
	}
}

func TestURLTestForceSetConcurrentReads(t *testing.T) {
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		vpsHy2("SG Hysteria2", "192.0.2.1"),
		vpsReality("SG Reality", "192.0.2.1"),
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "SG", "type": "url-test", "proxies": []any{"SG Hysteria2", "SG Reality"},
			"url": vpsProbeURL, "interval": 300, "tolerance": 50, "lazy": true},
	}
	raw.Rule = []string{"MATCH,SG"}
	cfg, err := vpsParse(t, raw)
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	ut := cfg.Proxies["SG"].Adapter().(*outboundgroup.URLTest)

	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		for range 100 {
			ut.ForceSet("SG Reality")
			ut.ForceSet("")
		}
	}()
	go func() {
		defer wg.Done()
		for range 100 {
			_ = ut.Now()
			_, _ = ut.MarshalJSON()
		}
	}()
	wg.Wait()
}

