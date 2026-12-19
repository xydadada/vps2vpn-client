package core

import (
	"slices"
	"testing"
	"time"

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
	if held := c.reset(); held["g"] == nil || held["g"].heldOn != "R" {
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

func loadUDPCheckFallback(t *testing.T) udpGroup {
	t.Helper()
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{vpsHy2("HY2", "192.0.2.1"), vpsReality("TCP", "192.0.2.1")}
	raw.ProxyGroup = []map[string]any{{"name": "SG", "type": "fallback", "proxies": []any{"HY2", "TCP"}, "url": vpsProbeURL, "interval": 300, "lazy": true}}
	raw.Rule = []string{"MATCH,SG"}
	cfg, err := vpsParse(t, raw)
	if err != nil {
		t.Fatal(err)
	}
	tunnel.UpdateProxies(cfg.Proxies, cfg.Providers)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })
	_, groups := currentUDPGroups()
	g := groups["SG"]
	if g == nil {
		t.Fatal("missing fallback")
	}
	return g
}

func udpCheckFallback(t *testing.T) (*udpCheck, udpGroup) {
	t.Helper()
	g := loadUDPCheckFallback(t)
	running := isRunning.Swap(true)
	smart := vpsSmartEnabled.Swap(true)
	t.Cleanup(func() {
		isRunning.Store(running)
		vpsSmartEnabled.Store(smart)
	})
	c := udpCheckState
	c.plan(nil)
	t.Cleanup(func() { c.plan(nil) })
	return c, g
}

func udpCheckConfirmation(t *testing.T, c *udpCheck, g udpGroup) *udpCandidate {
	t.Helper()
	v := udpGroupView{versions: udpProviderVersions(g), name: "SG", id: g, now: "HY2", udpNow: true, bestTCP: "TCP"}
	c.plan([]udpGroupView{v})
	v.bytes += udpCheckActiveBytes
	cand := c.plan([]udpGroupView{v})
	if cand == nil {
		t.Fatal("expected initial probe")
	}
	c.record(cand, g, udpThrottled)
	v.bytes += udpCheckActiveBytes
	cand = c.plan([]udpGroupView{v})
	if cand == nil || !cand.confirm {
		t.Fatalf("expected confirming check, got %+v", cand)
	}
	return cand
}

func TestUDPCheckNetworkSwitchReleasesOnlyOwnPick(t *testing.T) {
	for _, tc := range []struct {
		name   string
		change func()
	}{{"same adapter", handleHostNetworkChanged}, {"reset", handleNetworkReset}} {
		t.Run(tc.name, func(t *testing.T) {
			c, g := udpCheckFallback(t)
			cand := udpCheckConfirmation(t, c, g)
			if _, held := c.apply(cand, g, udpThrottled); !held || groupFixed(g) != "TCP" {
				t.Fatal("setup did not hold")
			}
			tc.change()
			if got := groupFixed(g); got != "" {
				t.Fatalf("still fixed on old network: %q", got)
			}
		})
	}
}

func TestUDPCheckIgnoresMeasurementsFromPreviousNetwork(t *testing.T) {
	c, g := udpCheckFallback(t)
	cand := udpCheckConfirmation(t, c, g)
	c.reset()
	c.record(cand, g, udpThrottled)
	next := c.plan([]udpGroupView{{name: "SG", id: g, now: "HY2", udpNow: true, bestTCP: "TCP", bytes: 3 * udpCheckActiveBytes}})
	if next == nil || next.confirm {
		t.Fatalf("old network verdict influenced new network: %+v", next)
	}
}

func TestUDPCheckManualSelectionDuringMeasurement(t *testing.T) {
	for _, pick := range []string{"HY2", "TCP", ""} {
		t.Run("pick "+pick, func(t *testing.T) {
			c, g := udpCheckFallback(t)
			cand := udpCheckConfirmation(t, c, g)
			result := handleChangeProxy(&ChangeProxyParams{GroupName: "SG", ProxyName: pick})
			if result.Message != "" {
				t.Fatal(result.Message)
			}
			if _, held := c.apply(cand, g, udpThrottled); held || groupFixed(g) != pick {
				t.Fatalf("late measurement overrides %q", pick)
			}
		})
	}
}

func TestUDPCheckManualSelectionOfHeldLineSurvivesReset(t *testing.T) {
	c, g := udpCheckFallback(t)
	cand := udpCheckConfirmation(t, c, g)
	if _, held := c.apply(cand, g, udpThrottled); !held || groupFixed(g) != "TCP" {
		t.Fatal("setup did not hold")
	}
	result := handleChangeProxy(&ChangeProxyParams{GroupName: "SG", ProxyName: "TCP"})
	if result.Message != "" {
		t.Fatal(result.Message)
	}
	handleNetworkReset()
	if got := groupFixed(g); got != "TCP" {
		t.Fatalf("reset removed the user's explicit selection: %q", got)
	}
}

func TestUDPCheckReloadPreservesSameNamedManualPick(t *testing.T) {
	c, g := udpCheckFallback(t)
	cand := udpCheckConfirmation(t, c, g)
	if _, held := c.apply(cand, g, udpThrottled); !held {
		t.Fatal("setup did not hold")
	}
	replacement := loadUDPCheckFallback(t)
	replacement.ForceSet("TCP")
	handleHostNetworkChanged()
	if got := groupFixed(replacement); got != "TCP" {
		t.Fatalf("old hold cleared a new configuration's pick: %q", got)
	}
}

func TestUDPCheckLateRecoveryRespectsManualPick(t *testing.T) {
	c, g := udpCheckFallback(t)
	cand := udpCheckConfirmation(t, c, g)
	if _, held := c.apply(cand, g, udpThrottled); !held {
		t.Fatal("setup did not hold")
	}
	// A recovery probe was already measuring when the user picked the held line.
	cand.releasing = true
	if result := handleChangeProxy(&ChangeProxyParams{GroupName: "SG", ProxyName: "TCP"}); result.Message != "" {
		t.Fatal(result.Message)
	}
	c.apply(cand, g, udpRecovered)
	if got := groupFixed(g); got != "TCP" {
		t.Fatalf("late recovery removed the user's explicit selection: %q", got)
	}
}

func TestUDPProbeBudgetLeavesRoomForOtherGroups(t *testing.T) {
	for _, discard := range []bool{false, true} {
		now := time.Unix(100000, 0)
		c := newUDPCheck(func() time.Time { return now })
		views := []udpGroupView{
			{name: "A", id: 1, now: "HY2", udpNow: true, bestTCP: "TCP"},
			{name: "B", id: 2, now: "TUIC", udpNow: true, bestTCP: "TCP"},
		}
		c.plan(views)
		var launched []string
		tick := func() *udpCandidate {
			now = now.Add(udpCheckTick)
			for j := range views {
				views[j].bytes += udpCheckActiveBytes
			}
			views[0].versions = []uint32{uint32(len(launched))}
			return c.plan(views)
		}
		for i := 0; i < int(udpCheckEvery/udpCheckTick); i++ {
			cand := tick()
			if cand == nil {
				continue
			}
			launched = append(launched, cand.group)
			_, stop := c.beginProbe(cand)
			stop()
			if cand.group == "B" {
				c.record(cand, 2, udpKeep)
			} else if !discard {
				if hold, _ := c.record(cand, 1, udpThrottled); hold {
					t.Fatal("mixed generations caused a switch")
				}
			}
		}
		if !slices.Equal(launched, []string{"A", "A", "A", "B"}) {
			t.Fatalf("discarded=%t, probes=%v", discard, launched)
		}
		next := tick()
		if next == nil || next.group != "A" || next.confirm {
			t.Fatalf("expected fresh probe after budget window: %+v", next)
		}
	}
}

func TestUDPIdleResetsBytesAndForgetsReplacedGroups(t *testing.T) {
	c, g := udpCheckFallback(t)
	cand := udpCheckConfirmation(t, c, g)
	c.idle()
	v := udpGroupView{name: "SG", id: g, now: "HY2", udpNow: true, bestTCP: "TCP", versions: udpProviderVersions(g), bytes: udpCheckActiveBytes}
	if next := c.plan([]udpGroupView{v}); next == nil || !next.confirm {
		t.Fatal("idle tick lost state or left a stale traffic baseline")
	}
	ctx, cancel := c.beginProbe(cand)
	defer cancel()
	loadUDPCheckFallback(t)
	c.idle()
	if ctx.Err() == nil || len(c.groups) != 0 {
		t.Fatal("old group retained after idle reload")
	}
}

func TestUDPCheckStopReleasesOnlyAutomaticSelections(t *testing.T) {
	for _, mode := range []string{"automatic", "manual", "probing"} {
		t.Run(mode, func(t *testing.T) {
			c, g := udpCheckFallback(t)
			cand := udpCheckConfirmation(t, c, g)
			ctx, cancel := c.beginProbe(cand)
			defer cancel()
			want := ""
			if mode != "probing" {
				if _, held := c.apply(cand, g, udpThrottled); !held {
					t.Fatal("missing automatic hold")
				}
				if mode == "manual" {
					if result := handleChangeProxy(&ChangeProxyParams{GroupName: "SG", ProxyName: "TCP"}); result.Message != "" {
						t.Fatal(result.Message)
					}
					want = "TCP"
				}
			}
			setRunning(false)
			if ctx.Err() == nil || groupFixed(g) != want {
				t.Errorf("stop left probe=%v fixed=%q, want canceled and %q", ctx.Err(), groupFixed(g), want)
			}
			if mode != "probing" {
				runUDPCheck(c)
			}
			setRunning(true)
			if _, held := c.apply(cand, g, udpThrottled); held {
				t.Error("previous session changed the restarted group")
			}
			udpCheckNetworkChanged()
			if got := groupFixed(g); got != want {
				t.Fatalf("after restart and network change: fixed=%q, want %q", got, want)
			}
		})
	}
}
