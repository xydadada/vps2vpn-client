package core

import (
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/config"
)

func vpsOn(t *testing.T) {
	vpsSmartEnabled.Store(true)
	t.Cleanup(func() { vpsSmartEnabled.Store(false) })
}

// vpsParse validates raw the way the Core does. Parsing rewrites resolver
// settings, so it waits for lookups left by earlier tests first.
func vpsParse(t *testing.T, raw *config.RawConfig) (*config.Config, error) {
	t.Helper()
	waitResolverIdle(t)
	return config.ParseRawConfig(raw)
}

func vpsTestRaw(rules ...string) *config.RawConfig {
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		{"name": "SG-REALITY", "type": "vless", "server": "1.2.3.4", "port": 443, "uuid": "11111111-2222-3333-4444-555555555555",
			"tls": true, "servername": "www.example.com", "reality-opts": map[string]any{"public-key": "Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw"}},
		{"name": "US-HY2", "type": "hysteria2", "server": "5.6.7.8", "port": 443, "password": "p"},
		{"name": "SG-HY2", "type": "hysteria2", "server": "1.2.3.4", "port": 443, "password": "p"},
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": []any{"SG-REALITY", "US-HY2", "SG-HY2"}},
	}
	raw.Rule = rules
	return raw
}

func vpsGroup(raw *config.RawConfig, name string) map[string]any {
	for _, g := range raw.ProxyGroup {
		if g["name"] == name {
			return g
		}
	}
	return nil
}

func TestVps2vpnEnhanceAddsSmartAndAI(t *testing.T) {
	vpsOn(t)
	raw := vpsTestRaw("MATCH,Proxy")
	vps2vpnEnhance(raw, 0)

	smart := vpsGroup(raw, vpsSmartGroup)
	if smart == nil {
		t.Fatal("no smart group")
	}
	// One member per server, the fastest wins: SG's protocols back each
	// other up in one hidden group (fast first), so switching protocol never
	// changes the exit IP. The US server has one line, listed as it is.
	if got := smart["proxies"].([]string); !slices.Equal(got, []string{"SG", "US-HY2"}) {
		t.Fatalf("smart members %v", got)
	}
	if got := vpsGroup(raw, "SG")["proxies"].([]string); !slices.Equal(got, []string{"SG-HY2", "SG-REALITY"}) {
		t.Fatalf("SG lines %v", got)
	}
	if first := vpsGroup(raw, "Proxy")["proxies"].([]any)[0]; first != vpsSmartGroup {
		t.Fatalf("selector first = %v", first)
	}
	ai := vpsGroup(raw, vpsAIGroup)["proxies"].([]string)
	// Same order for AI: one exit IP unless the whole primary server is down.
	if ai[0] != "SG-HY2" || ai[1] != "SG-REALITY" || ai[2] != "US-HY2" {
		t.Fatalf("ai order %v", ai)
	}
	if raw.Rule[0] != "DOMAIN-SUFFIX,anthropic.com,"+vpsAIGroup || raw.Rule[len(raw.Rule)-1] != "MATCH,Proxy" {
		t.Fatalf("rules %v", raw.Rule)
	}
	if g := vpsGroup(raw, vpsAIGroup); g["url"] != vpsAIProbeURL || g["expected-status"] != vpsAIProbeStatus {
		t.Fatalf("ai check %v %v", g["url"], g["expected-status"])
	}
	if fp := raw.Proxy[0]["client-fingerprint"]; fp != "chrome" {
		t.Fatalf("fingerprint %v", fp)
	}
	if _, err := vpsParse(t, raw); err != nil {
		t.Fatalf("parse: %v", err)
	}
}

func TestVps2vpnEnhanceKeepsCuratedAIRules(t *testing.T) {
	vpsOn(t)
	raw := vpsTestRaw("DOMAIN-SUFFIX,openai.com,Proxy", "MATCH,Proxy")
	vps2vpnEnhance(raw, 0)
	if vpsGroup(raw, vpsAIGroup) != nil {
		t.Fatal("AI group added over curated rules")
	}
	if raw.Rule[0] != "DOMAIN-SUFFIX,openai.com,Proxy" {
		t.Fatalf("rules changed: %v", raw.Rule)
	}
	if vpsGroup(raw, vpsSmartGroup) == nil {
		t.Fatal("smart group missing")
	}
}

func TestVps2vpnEnhancePreservesDeepWildcardAIRules(t *testing.T) {
	vpsOn(t)
	cases := []struct {
		pattern string
		sample  string
	}{
		{"*.*.claude.ai", "a.b.claude.ai"},
		{"api.*.openai.com", "api.sub.openai.com"},
		{"*.*.gemini.google.com", "x.y.gemini.google.com"},
	}
	for _, tt := range cases {
		t.Run(tt.pattern, func(t *testing.T) {
			if !vpsWildcardMatches(tt.pattern, tt.sample) {
				t.Fatalf("%q should match %q", tt.pattern, tt.sample)
			}
			if !vpsWildcardMatchesAI(tt.pattern) {
				t.Fatalf("%q was not detected as covering an AI subdomain", tt.pattern)
			}
			rule := "DOMAIN-WILDCARD," + tt.pattern + ",Proxy"
			raw := vpsTestRaw(rule, "MATCH,Proxy")
			vps2vpnEnhance(raw, 0)
			if vpsGroup(raw, vpsAIGroup) != nil {
				t.Fatal("injected AI group would override existing wildcard rule")
			}
			if raw.Rule[0] != rule {
				t.Fatalf("curated rule was displaced: %v", raw.Rule[:2])
			}
		})
	}
	if vpsWildcardMatchesAI("*.*.example.org") {
		t.Fatal("unrelated wildcard must not be treated as an AI domain rule")
	}
	inline := map[string]any{"behavior": "domain", "payload": []any{"*.*.claude.ai"}}
	if !vpsInlineProviderRoutesAI(inline) {
		t.Fatal("inline domain rule provider with deep wildcard was missed")
	}
}

func TestVpsWildcardFiltersUnrelatedLiteralTails(t *testing.T) {
	for pattern, want := range map[string]bool{
		"*.CLAUDE.AI.":          true,
		"*.google.com":          true,
		"cl?ude.ai":             true,
		"+.openai.com":          true,
		"*.?.openai.com":        true,
		"*aude.*":               true,
		"claude.ai.example.org": false,
		"*.notopenai.com":       false,
	} {
		if got := vpsWildcardMatchesAI(pattern); got != want {
			t.Errorf("%q: got %v, want %v", pattern, got, want)
		}
	}
	allocs := testing.AllocsPerRun(50, func() {
		if vpsWildcardMatchesAI("*.cdn?.example.org") {
			t.Fatal("unrelated domain matched")
		}
	})
	if allocs != 0 {
		t.Fatalf("unrelated literal tail allocated %.1f times/op, want 0", allocs)
	}
}

func TestVps2vpnEnhanceSingleLineUntouched(t *testing.T) {
	vpsOn(t)
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{{"name": "only", "type": "hysteria2", "server": "1.1.1.1"}}
	vps2vpnEnhance(raw, 0)
	if len(raw.ProxyGroup) != 0 || len(raw.Rule) != 0 {
		t.Fatal("single line config changed")
	}
}

func TestVps2vpnEnhanceIdempotent(t *testing.T) {
	vpsOn(t)
	raw := vpsTestRaw("MATCH,Proxy")
	vps2vpnEnhance(raw, 0)
	n, r := len(raw.ProxyGroup), len(raw.Rule)
	vps2vpnEnhance(raw, 0)
	if len(raw.ProxyGroup) != n || len(raw.Rule) != r {
		t.Fatal("second pass changed config")
	}
}

func TestVps2vpnEnhanceKeepsUserRulesFirst(t *testing.T) {
	vpsOn(t)
	raw := vpsTestRaw("DOMAIN,mine.test,DIRECT", "MATCH,Proxy")
	vps2vpnEnhance(raw, 1)
	if raw.Rule[0] != "DOMAIN,mine.test,DIRECT" || raw.Rule[1] != "DOMAIN-SUFFIX,anthropic.com,"+vpsAIGroup {
		t.Fatalf("rules %v", raw.Rule[:2])
	}
}

func TestVps2vpnEnhanceOffByDefault(t *testing.T) {
	raw := vpsTestRaw("MATCH,Proxy")
	vps2vpnEnhance(raw, 0)
	if len(raw.ProxyGroup) != 1 {
		t.Fatal("changed while switched off")
	}
}

// A "domestic" group listed first (DIRECT, then the proxy) is no main
// selector: offering the smart line first there would send that traffic out.
func TestVps2vpnEnhanceSkipsADirectFirstSelectGroup(t *testing.T) {
	vpsOn(t)
	raw := vpsTestRaw("GEOIP,CN,Domestic", "MATCH,Proxy")
	raw.ProxyGroup = append([]map[string]any{
		{"name": "Domestic", "type": "select", "proxies": []any{"DIRECT", "Proxy"}},
	}, raw.ProxyGroup...)
	vps2vpnEnhance(raw, 0)

	domestic := vpsGroup(raw, "Domestic")["proxies"].([]any)
	if len(domestic) != 2 || domestic[0] != "DIRECT" {
		t.Fatalf("domestic group = %v, want it untouched", domestic)
	}
	proxy := vpsGroup(raw, "Proxy")["proxies"].([]any)
	if len(proxy) == 0 || proxy[0] != vpsSmartGroup {
		t.Fatalf("main selector = %v, want the smart line first", proxy)
	}
}

func TestVps2vpnEnhanceFollowsTheSubscriptionsTCPFirst(t *testing.T) {
	for _, tc := range []struct {
		name     string
		fallback []any
		want     []string
	}{
		{"tcp_first on", []any{"SG-REALITY", "SG-HY2", "US-HY2"}, []string{"SG-REALITY", "SG-HY2", "US-HY2"}},
		{"tcp_first off", []any{"SG-HY2", "SG-REALITY", "US-HY2"}, []string{"SG-HY2", "SG-REALITY", "US-HY2"}},
		{"no fallback group", nil, []string{"SG-HY2", "SG-REALITY", "US-HY2"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			vpsOn(t)
			raw := vpsTestRaw("MATCH,Proxy")
			if tc.fallback != nil {
				raw.ProxyGroup = append(raw.ProxyGroup, map[string]any{
					"name": "auto", "type": "fallback", "proxies": tc.fallback,
				})
			}
			vps2vpnEnhance(raw, 0)
			if got := vpsGroup(raw, vpsAIGroup)["proxies"].([]string); !slices.Equal(got, tc.want) {
				t.Fatalf("AI = %v, want %v", got, tc.want)
			}
			if got := vpsGroup(raw, "SG")["proxies"].([]string); !slices.Equal(got, tc.want[:2]) {
				t.Fatalf("SG = %v, want %v", got, tc.want[:2])
			}
			// Only the Reality line gets a fingerprint, whichever order won.
			if fp := raw.Proxy[0]["client-fingerprint"]; fp != "chrome" {
				t.Fatalf("Reality fingerprint = %v, want chrome", fp)
			}
			for _, p := range raw.Proxy[1:] {
				if _, has := p["client-fingerprint"]; has {
					t.Fatalf("%v got a fingerprint", p["name"])
				}
			}
		})
	}
}

func TestVpsLineStem(t *testing.T) {
	for name, want := range map[string]string{
		"🇺🇸 美国1 · 1.0x · Reality":      "🇺🇸 美国1 · 1.0x",
		"🇺🇸 美国1 · 1.0x · TUIC-v5-IPv6": "🇺🇸 美国1 · 1.0x",
		"🇺🇸 美国1 · 1.0x · HY2-IPv6":     "🇺🇸 美国1 · 1.0x",
		"SG | Hysteria2":               "SG",
		"Tokyo - VLESS - IPv6":         "Tokyo",
		"US-HY2":                       "US-HY2",
		"🇸🇬 新加坡 · 2.0x":                "🇸🇬 新加坡 · 2.0x",
	} {
		if got := vpsLineStem(name); got != want {
			t.Errorf("stem(%q) = %q, want %q", name, got, want)
		}
	}
}

func vpsReality(name, server string) map[string]any {
	return map[string]any{"name": name, "type": "vless", "server": server, "port": 443,
		"uuid": "11111111-2222-3333-4444-555555555555", "tls": true, "servername": "www.example.com",
		"reality-opts": map[string]any{"public-key": "Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw"}}
}

func vpsHy2(name, server string) map[string]any {
	return map[string]any{"name": name, "type": "hysteria2", "server": server, "port": 443, "password": "p"}
}

// Two servers: inside each server its fastest line (its IPv6 lines too) in
// one hidden group, and between servers only failover in order, so the exit
// IP changes only when the whole server goes down.
func TestVps2vpnSmartMovesServerOnlyOnFailure(t *testing.T) {
	vpsOn(t)
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		vpsReality("US · Reality", "192.0.2.1"),
		vpsHy2("US · Hysteria2", "192.0.2.1"),
		vpsHy2("US · HY2-IPv6", "2001:db8::1"),
		vpsReality("SG · Reality", "192.0.2.2"),
		vpsHy2("SG · Hysteria2", "192.0.2.2"),
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": []any{"US · Reality", "SG · Reality"}},
	}
	raw.Rule = []string{"MATCH,Proxy"}
	vps2vpnEnhance(raw, 0)

	smart := vpsGroup(raw, vpsSmartGroup)
	if smart["type"] != "fallback" || smart["tolerance"] != nil {
		t.Fatalf("smart = %v, want a fallback between servers", smart)
	}
	if got := smart["proxies"].([]string); !slices.Equal(got, []string{"US", "SG"}) {
		t.Fatalf("smart members = %v, want one per server", got)
	}
	us := vpsGroup(raw, "US")
	if us["type"] != "url-test" || us["hidden"] != true || us["tolerance"] != vpsInServerTolerance {
		t.Fatalf("US group = %v, want a hidden url-test", us)
	}
	if got := us["proxies"].([]string); !slices.Equal(got, []string{"US · Hysteria2", "US · HY2-IPv6", "US · Reality"}) {
		t.Fatalf("US lines = %v", got)
	}
	// AI keeps one fixed order of lines, the first server's first.
	if got := vpsGroup(raw, vpsAIGroup)["proxies"].([]string); got[0] != "US · Hysteria2" || len(got) != 5 {
		t.Fatalf("ai = %v", got)
	}
	if _, err := vpsParse(t, raw); err != nil {
		t.Fatalf("parse: %v", err)
	}
}

// Names that differ only in protocol are one server only when the addresses
// allow it: two IPv4 machines stay two.
func TestVps2vpnSmartKeepsTwoMachinesApart(t *testing.T) {
	vpsOn(t)
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		vpsReality("US · Reality", "192.0.2.1"),
		vpsHy2("US · Hysteria2", "192.0.2.2"),
		vpsHy2("US · HY2-IPv6", "2001:db8::1"),
		vpsHy2("US · TUIC-IPv6", "2001:db8::2"),
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": []any{"US · Reality"}},
	}
	raw.Rule = []string{"MATCH,Proxy"}
	vps2vpnEnhance(raw, 0)

	got := vpsGroup(raw, vpsSmartGroup)["proxies"].([]string)
	if len(got) != 3 {
		t.Fatalf("smart members = %v, want three servers", got)
	}
	if us := vpsGroup(raw, got[0])["proxies"].([]string); !slices.Equal(us, []string{"US · HY2-IPv6", "US · Reality"}) {
		t.Fatalf("first server = %v, want the IPv4 line and its IPv6 line", us)
	}
}

// #296: a name with its IPv6 address, as our panel lists a server, stays one.
func TestVps2vpnSmartKeepsTwoHostNamesApart(t *testing.T) {
	vpsOn(t)
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		vpsReality("US · Reality", "reality-a.example.net"),
		vpsHy2("US · Hysteria2", "hy2-b.example.org"),
		vpsHy2("US · HY2-IPv6", "2001:db8::1"),
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": []any{"US · Reality"}},
	}
	raw.Rule = []string{"MATCH,Proxy"}
	vps2vpnEnhance(raw, 0)

	got := vpsGroup(raw, vpsSmartGroup)["proxies"].([]string)
	if len(got) != 2 {
		t.Fatalf("smart members = %v, want two servers", got)
	}
	if us := vpsGroup(raw, got[0])["proxies"].([]string); !slices.Equal(us, []string{"US · HY2-IPv6", "US · Reality"}) {
		t.Fatalf("first server = %v, want the first name and the IPv6 line", us)
	}
	if got[1] != "US · Hysteria2" {
		t.Fatalf("second server = %q, want the other host name's line on its own", got[1])
	}
	if _, err := vpsParse(t, raw); err != nil {
		t.Fatalf("parse: %v", err)
	}
}

func TestVpsMayShareServer(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{
		{"192.0.2.1", "192.0.2.1", true},
		{"192.0.2.1", "2001:db8::1", true},
		{"192.0.2.1", "[2001:db8::1]", true},
		{"us.example.com", "192.0.2.1", true},
		{"us.example.com", "2001:db8::1", true},
		{"us.example.com", "us6.example.com", false},
		{"reality-a.example.net", "hy2-b.example.org", false},
		{"\x00US · WG", "us.example.com", true},
		{"192.0.2.1", "192.0.2.2", false},
		{"2001:db8::1", "2001:DB8::2", false},
		{"::ffff:192.0.2.1", "192.0.2.1", true},
	} {
		if got := vpsMayShareServer(c.a, c.b); got != c.want {
			t.Errorf("vpsMayShareServer(%q, %q) = %v, want %v", c.a, c.b, got, c.want)
		}
	}
}

// A subscription that already has a fallback group per server lends it to
// the smart line instead of a copy, and a name it uses is never taken over.
// The subscription's own per-server groups (a fixed order) are left as they
// are; the smart line makes its own, which use each server's fastest line.
func TestVps2vpnSmartLeavesTheSubscriptionsServerGroups(t *testing.T) {
	vpsOn(t)
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		vpsReality("US · Reality", "192.0.2.1"),
		vpsHy2("US · Hysteria2", "192.0.2.1"),
		vpsReality("SG · Reality", "192.0.2.2"),
		vpsHy2("SG · Hysteria2", "192.0.2.2"),
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": []any{"US server", "SG"}},
		{"name": "US server", "type": "fallback", "proxies": []any{"US · Reality", "US · Hysteria2"}},
		{"name": "SG", "type": "select", "proxies": []any{"SG · Reality", "SG · Hysteria2"}},
	}
	raw.Rule = []string{"MATCH,Proxy"}
	vps2vpnEnhance(raw, 0)

	got := vpsGroup(raw, vpsSmartGroup)["proxies"].([]string)
	if !slices.Equal(got, []string{"US", "⚡ SG"}) {
		t.Fatalf("smart members = %v", got)
	}
	if vpsGroup(raw, "US server")["type"] != "fallback" || vpsGroup(raw, "US")["type"] != "url-test" {
		t.Fatal("the subscription's own US group was changed, or none of ours made")
	}
	if vpsGroup(raw, "SG")["type"] != "select" {
		t.Fatal("the subscription's own SG group was replaced")
	}
	if _, err := vpsParse(t, raw); err != nil {
		t.Fatalf("parse: %v", err)
	}
}

func TestVps2vpnSmartReservesBuiltinAndPendingGroupNames(t *testing.T) {
	for _, stem := range []string{
		"DIRECT", "REJECT", "REJECT-DROP", "COMPATIBLE", "PASS", "PASS-RULE", "GLOBAL", vpsSmartGroup,
	} {
		t.Run(stem, func(t *testing.T) {
			vpsOn(t)
			raw := config.DefaultRawConfig()
			first, second := stem+" · Reality", stem+" · Hysteria2"
			raw.Proxy = []map[string]any{
				vpsReality(first, "192.0.2.1"),
				vpsHy2(second, "192.0.2.1"),
				vpsHy2("Other", "192.0.2.2"),
			}
			raw.ProxyGroup = []map[string]any{
				{"name": "Proxy", "type": "select", "proxies": []any{first, second, "Other"}},
			}
			raw.Rule = []string{"MATCH,Proxy"}
			vps2vpnEnhance(raw, 0)

			smart := vpsGroup(raw, vpsSmartGroup)
			if smart == nil || smart["type"] != "fallback" {
				t.Fatalf("smart group = %v", smart)
			}
			members := smart["proxies"].([]string)
			if len(members) != 2 || members[0] == stem {
				t.Fatalf("smart members = %v, want an unreserved server group and Other", members)
			}
			server := vpsGroup(raw, members[0])
			if server == nil || !slices.Equal(server["proxies"].([]string), []string{second, first}) {
				t.Fatalf("server group = %v", server)
			}
			cfg, err := vpsParse(t, raw)
			if err != nil {
				t.Fatalf("parse: %v", err)
			}
			if cfg.Proxies["GLOBAL"].Type().String() != "Selector" {
				t.Fatal("enhancement replaced the built-in global selector")
			}
		})
	}
}

func TestVpsLineRate(t *testing.T) {
	for name, want := range map[string]float64{
		"🇹🇼 台湾 ×5":            5,
		"🇹🇼 台湾 · 5.0x":        5,
		"🇸🇬 新加坡(移动优化) · 2.0x": 2,
		"HK [2x]":                   2,
		"HK[1.5X]":                  1.5,
		"JP 倍率:1.5":                 1.5,
		"KR x0.5":                   0.5,
		"US 2倍":                     2,
		"US1 · 1.0x · TUIC-v5-IPv6": 1,
		"US · 3x · Hysteria2":       3,
		"SG-REALITY":                1,
		"新加坡2":                      1,
		"[2x] 香港 01":                2,
		"🇯🇵【倍率:3】东京 IPLC":           3,
		"倍率2 日本":                    2,
		"US 01 (IPv6)":              1,
		"JP 02 [IEPL]":              1,
	} {
		if got := vpsLineRate(name); got != want {
			t.Errorf("vpsLineRate(%q) = %v, want %v", name, got, want)
		}
	}
}

func vpsRatedRaw() *config.RawConfig {
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		vpsReality("TW · 5.0x · Reality", "192.0.2.1"),
		vpsHy2("TW · 5.0x · Hysteria2", "192.0.2.1"),
		vpsReality("SG · Reality", "192.0.2.2"),
		vpsReality("JP · 1.0x · Reality", "192.0.2.3"),
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": []any{"TW · 5.0x · Reality", "SG · Reality", "JP · 1.0x · Reality"}},
	}
	raw.Rule = []string{"MATCH,Proxy"}
	return raw
}

// A 5x line is fast but costs five times the traffic: it stands by until
// every line at 1x or less is down.
func TestVps2vpnSmartPrefersLinesAtOneX(t *testing.T) {
	vpsOn(t)
	raw := vpsRatedRaw()
	vps2vpnEnhance(raw, 0)

	smart := vpsGroup(raw, vpsSmartGroup)
	if smart["type"] != "fallback" {
		t.Fatalf("smart = %v, want a fallback", smart)
	}
	if got := smart["proxies"].([]string); !slices.Equal(got, []string{vpsCheapGroup, vpsDearGroup}) {
		t.Fatalf("smart members = %v", got)
	}
	if got := vpsGroup(raw, vpsDearGroup)["proxies"].([]string); !slices.Equal(got, []string{"TW · 5.0x"}) {
		t.Fatalf("dear members = %v, want its one server", got)
	}
	cheap := vpsGroup(raw, vpsCheapGroup)
	if cheap["type"] != "fallback" || cheap["hidden"] != true {
		t.Fatalf("cheap = %v", cheap)
	}
	if got := cheap["proxies"].([]string); !slices.Equal(got, []string{"SG · Reality", "JP · 1.0x · Reality"}) {
		t.Fatalf("cheap members = %v", got)
	}
	if got := vpsGroup(raw, vpsAIGroup)["proxies"].([]string); got[0] != "SG · Reality" || got[len(got)-1] == "SG · Reality" {
		t.Fatalf("ai = %v, want the 1x lines first", got)
	}
	// A line picked by hand stays picked: the selector still lists it.
	if got := vpsGroup(raw, "Proxy")["proxies"].([]any); !slices.Contains(got, any("TW · 5.0x · Reality")) {
		t.Fatalf("proxy = %v", got)
	}
	if _, err := vpsParse(t, raw); err != nil {
		t.Fatalf("parse: %v", err)
	}
}

func TestVps2vpnSmartUsesDearLinesWhenAllowedOrAlone(t *testing.T) {
	vpsOn(t)
	vpsSmartHighRate.Store(true)
	raw := vpsRatedRaw()
	vps2vpnEnhance(raw, 0)
	vpsSmartHighRate.Store(false)
	if smart := vpsGroup(raw, vpsSmartGroup); smart["type"] != "fallback" || len(smart["proxies"].([]string)) != 3 {
		t.Fatalf("allowed: smart = %v, want all three servers in one fallback", smart)
	}

	raw = config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		vpsReality("TW · 5.0x · Reality", "192.0.2.1"),
		vpsReality("HK · 2x · Reality", "192.0.2.4"),
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": []any{"TW · 5.0x · Reality", "HK · 2x · Reality"}},
	}
	raw.Rule = []string{"MATCH,Proxy"}
	vps2vpnEnhance(raw, 0)
	if smart := vpsGroup(raw, vpsSmartGroup); smart["type"] != "fallback" || len(smart["proxies"].([]string)) != 2 {
		t.Fatalf("all dear: smart = %v, want both in one fallback", smart)
	}
}

// Our panel names lines down for maintenance or crowded: the smart line and
// the AI line try them last, and a line picked by hand stays in the selector.
func TestVps2vpnSmartPutsLinesUnderMaintenanceLast(t *testing.T) {
	vpsOn(t)
	vpsStoreLineStatus(
		[]string{"Osaka Hysteria2", "Osaka Reality", "Osaka Reality IPv6"},
		[]string{"Tokyo Reality"},
	)
	t.Cleanup(func() { vpsStoreLineStatus(nil, nil) })
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		vpsHy2("Osaka Hysteria2", "192.0.2.10"),
		vpsReality("Osaka Reality", "192.0.2.10"),
		vpsReality("Osaka Reality IPv6", "2001:db8::10"),
		vpsReality("Tokyo Reality", "192.0.2.11"),
		vpsReality("Seoul Reality", "192.0.2.12"),
	}
	all := []any{"Osaka Hysteria2", "Osaka Reality", "Osaka Reality IPv6", "Tokyo Reality", "Seoul Reality"}
	raw.ProxyGroup = []map[string]any{{"name": "Proxy", "type": "select", "proxies": all}}
	raw.Rule = []string{"MATCH,Proxy"}
	vps2vpnEnhance(raw, 0)

	smart := vpsGroup(raw, vpsSmartGroup)
	if smart["type"] != "fallback" {
		t.Fatalf("smart = %v, want a fallback", smart)
	}
	if got := smart["proxies"].([]string); !slices.Equal(got, []string{vpsFirstGroup, vpsBusyGroup, vpsDownGroup}) {
		t.Fatalf("smart members = %v", got)
	}
	for tier, want := range map[string]string{vpsFirstGroup: "Seoul Reality", vpsBusyGroup: "Tokyo Reality", vpsDownGroup: "Osaka"} {
		if got := vpsGroup(raw, tier)["proxies"].([]string); !slices.Equal(got, []string{want}) {
			t.Fatalf("%s members = %v, want %s", tier, got, want)
		}
	}
	ai := vpsGroup(raw, vpsAIGroup)["proxies"].([]string)
	if ai[0] != "Seoul Reality" || ai[1] != "Tokyo Reality" || !strings.HasPrefix(ai[len(ai)-1], "Osaka") {
		t.Fatalf("ai = %v, want Osaka last", ai)
	}
	if got := vpsGroup(raw, "Proxy")["proxies"].([]any); !slices.Contains(got, any("Osaka Reality")) {
		t.Fatalf("proxy = %v", got)
	}
	if _, err := vpsParse(t, raw); err != nil {
		t.Fatalf("parse: %v", err)
	}

	vpsStoreLineStatus(nil, nil)
	raw = vpsRatedRaw()
	vps2vpnEnhance(raw, 0)
	if got := vpsGroup(raw, vpsSmartGroup)["proxies"].([]string); !slices.Equal(got, []string{vpsCheapGroup, vpsDearGroup}) {
		t.Fatalf("no status: smart members = %v", got)
	}
}

func TestVps2vpnAILineTriesRefusedRegionsLast(t *testing.T) {
	vpsOn(t)
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		{"name": "🇭🇰 HK01 · 1x", "type": "hysteria2", "server": "192.0.2.1", "port": 443, "password": "p"},
		{"name": "🇯🇵 日本 01", "type": "hysteria2", "server": "192.0.2.2", "port": 443, "password": "p"},
		{"name": "🇺🇸 美国 01", "type": "hysteria2", "server": "192.0.2.3", "port": 443, "password": "p"},
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": []any{"🇭🇰 HK01 · 1x", "🇯🇵 日本 01", "🇺🇸 美国 01"}},
	}
	raw.Rule = []string{"MATCH,Proxy"}
	vps2vpnEnhance(raw, 0)
	ai := vpsGroup(raw, vpsAIGroup)["proxies"].([]string)
	if !slices.Equal(ai, []string{"🇯🇵 日本 01", "🇺🇸 美国 01", "🇭🇰 HK01 · 1x"}) {
		t.Fatalf("ai order %v", ai)
	}
	if smart := vpsGroup(raw, vpsSmartGroup)["proxies"].([]string); len(smart) != 3 {
		t.Fatalf("smart members %v", smart)
	}
}

func TestVps2vpnSmartLeavesOutMainlandLines(t *testing.T) {
	vpsOn(t)
	raw := config.DefaultRawConfig()
	raw.Proxy = []map[string]any{
		{"name": "🇨🇳 回国 上海", "type": "hysteria2", "server": "192.0.2.1", "port": 443, "password": "p"},
		{"name": "🇸🇬 新加坡 01", "type": "hysteria2", "server": "192.0.2.2", "port": 443, "password": "p"},
		{"name": "🇨🇳 台湾 01", "type": "hysteria2", "server": "192.0.2.3", "port": 443, "password": "p"},
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": []any{"🇸🇬 新加坡 01", "🇨🇳 回国 上海", "🇨🇳 台湾 01"}},
	}
	vps2vpnEnhance(raw, -1)
	smart := vpsGroup(raw, vpsSmartGroup)["proxies"].([]string)
	if !slices.Equal(smart, []string{"🇸🇬 新加坡 01", "🇨🇳 台湾 01"}) {
		t.Fatalf("smart members %v", smart)
	}
}

func TestVpsAIRefusedLine(t *testing.T) {
	for name, want := range map[string]bool{
		"🇭🇰 香港 01": true, "HK01": true, "hk-iplc-2": true, "Hong Kong 3": true, "深港 IPLC": true,
		"RU Moscow": true, "澳门 01": true,
		"HKBN 家宽": false, "Thunder US": false, "🇹🇼 台湾": false, "日本 东京": false, "Peru 01": false,
	} {
		if got := vpsAIRefusedLine(name); got != want {
			t.Errorf("vpsAIRefusedLine(%q) = %v, want %v", name, got, want)
		}
	}
}

func TestVpsInfoLine(t *testing.T) {
	for name, want := range map[string]bool{
		"剩余流量：10 GB": true, "套餐到期：2026-12-31": true, "官网：example.com": true, "TG 频道": true,
		"Next Reset: 12 days": true, "Traffic: 10 GB": true,
		"香港 01": false, "US 大带宽": false, "HK 大流量": false, "US Reserved": false, "Montgomery": false,
	} {
		if got := vpsInfoLine(name); got != want {
			t.Errorf("vpsInfoLine(%q) = %v, want %v", name, got, want)
		}
	}
}

func TestVps2vpnEnhanceStillAddsAIOverStreamingSets(t *testing.T) {
	vpsOn(t)
	raw := vpsTestRaw("GEOSITE,youtube,Proxy", "RULE-SET,netflix,Proxy", "MATCH,Proxy")
	vps2vpnEnhance(raw, 0)
	if vpsGroup(raw, vpsAIGroup) == nil {
		t.Fatal("no AI group behind streaming-only rule sets")
	}
	raw = vpsTestRaw("GEOSITE,google,Proxy", "MATCH,Proxy")
	vps2vpnEnhance(raw, 0)
	if vpsGroup(raw, vpsAIGroup) != nil {
		t.Fatal("AI group added over GEOSITE,google, which holds Gemini")
	}
}

// Our own panel's names: "<server>[ ×rate] <protocol>[ IPv6]", plain spaces.
func TestVpsLineStemReadsOurPanelsNames(t *testing.T) {
	for name, want := range map[string]string{
		"Tokyo Hysteria2":         "Tokyo",
		"Tokyo Reality IPv6":      "Tokyo",
		"SG ×2 TUIC IPv6":         "SG ×2",
		"新加坡 ×0.5 Hysteria2":      "新加坡 ×0.5",
		"Reality":                 "Reality",
		"Home Office":             "Home Office",
		"US-HY2":                  "US-HY2",
		"🇯🇵 东京 IEPL · Reality v6": "🇯🇵 东京 IEPL",
	} {
		if got := vpsLineStem(name); got != want {
			t.Errorf("stem(%q) = %q, want %q", name, got, want)
		}
	}
	for name, want := range map[string]float64{
		"SG ×2 Hysteria2":      2,
		"SG ×2 Reality IPv6":   2,
		"Tokyo ×0.5 TUIC IPv6": 0.5,
		"Tokyo Hysteria2":      1,
	} {
		if got := vpsLineRate(name); got != want {
			t.Errorf("vpsLineRate(%q) = %v, want %v", name, got, want)
		}
	}
}

func vpsTuic(name, server string) map[string]any {
	return map[string]any{"name": name, "type": "tuic", "server": server, "port": 443,
		"uuid": "11111111-2222-3333-4444-555555555555", "password": "p"}
}

// The shape a vps2vpn panel sends with two servers, one billed at 2x, and
// IPv6 copies: the 2x server only stands by, and each server's IPv4 and IPv6
// lines are one group that uses the fastest of them (where a carrier sends
// IPv4 around the world, IPv6).
func TestVps2vpnSmartReadsOurPanelsSubscription(t *testing.T) {
	vpsOn(t)
	raw := config.DefaultRawConfig()
	var lines []any
	for _, s := range []struct{ label, v4, v6 string }{
		{"Tokyo", "192.0.2.1", "2001:db8::1"},
		{"SG ×2", "192.0.2.2", "2001:db8::2"},
	} {
		for _, suffix := range []string{"", " IPv6"} {
			addr := s.v4
			if suffix != "" {
				addr = s.v6
			}
			raw.Proxy = append(raw.Proxy,
				vpsHy2(s.label+" Hysteria2"+suffix, addr),
				vpsReality(s.label+" Reality"+suffix, addr),
				vpsTuic(s.label+" TUIC"+suffix, addr))
			lines = append(lines, s.label+" Hysteria2"+suffix, s.label+" Reality"+suffix, s.label+" TUIC"+suffix)
		}
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": append([]any{"Auto", "Tokyo", "SG ×2"}, lines...)},
		{"name": "Auto", "type": "url-test", "proxies": []any{"Tokyo"}, "url": vpsProbeURL, "interval": 300, "lazy": true},
		{"name": "Tokyo", "type": "fallback", "proxies": lines[:6], "url": vpsProbeURL, "interval": 300, "lazy": true},
		{"name": "SG ×2", "type": "fallback", "proxies": lines[6:], "url": vpsProbeURL, "interval": 300, "lazy": true},
	}
	raw.Rule = []string{"MATCH,Proxy"}
	groups := len(raw.ProxyGroup)
	vps2vpnEnhance(raw, -1)

	if got := vpsGroup(raw, vpsSmartGroup)["proxies"].([]string); !slices.Equal(got, []string{vpsCheapGroup, vpsDearGroup}) {
		t.Fatalf("smart members = %v, want the 1x tier, then the 2x one", got)
	}
	if got := vpsGroup(raw, vpsDearGroup)["proxies"].([]string); !slices.Equal(got, []string{"⚡ SG ×2"}) {
		t.Fatalf("dear members = %v, want the 2x server's group", got)
	}
	tokyo := vpsGroup(raw, "⚡ Tokyo")
	if tokyo["type"] != "url-test" || len(tokyo["proxies"].([]string)) != 6 {
		t.Fatalf("Tokyo = %v, want a url-test over its six lines", tokyo)
	}
	if vpsGroup(raw, vpsSmartGroup)["type"] != "fallback" {
		t.Fatal("smart line should fall back to the 2x server, not race it")
	}
	if vpsGroup(raw, vpsSmartGroup)["lazy"] != true {
		t.Fatal("the smart line tests lines even while nothing goes through it")
	}
	if len(raw.ProxyGroup) != groups+5 {
		t.Fatalf("added %d groups, want the smart line, one per tier and one per server", len(raw.ProxyGroup)-groups)
	}
	if _, err := vpsParse(t, raw); err != nil {
		t.Fatalf("parse: %v", err)
	}

	// One server: the smart line itself picks the fastest of its lines.
	raw = config.DefaultRawConfig()
	raw.Proxy = raw.Proxy[:0]
	for _, suffix := range []string{"", " IPv6"} {
		addr := "192.0.2.1"
		if suffix != "" {
			addr = "2001:db8::1"
		}
		raw.Proxy = append(raw.Proxy, vpsHy2("Tokyo Hysteria2"+suffix, addr),
			vpsReality("Tokyo Reality"+suffix, addr), vpsTuic("Tokyo TUIC"+suffix, addr))
	}
	raw.ProxyGroup = []map[string]any{
		{"name": "Proxy", "type": "select", "proxies": append([]any{"Auto"}, lines[:6]...)},
		{"name": "Auto", "type": "fallback", "proxies": lines[:6], "url": vpsProbeURL, "interval": 300, "lazy": true},
	}
	raw.Rule = []string{"MATCH,Proxy"}
	vps2vpnEnhance(raw, -1)
	smart := vpsGroup(raw, vpsSmartGroup)
	if smart["type"] != "url-test" || len(smart["proxies"].([]string)) != 6 {
		t.Fatalf("one server: smart = %v, want a url-test over all six lines", smart)
	}
	if _, err := vpsParse(t, raw); err != nil {
		t.Fatalf("parse: %v", err)
	}
}

// The AI group's check passes a line only if Anthropic does not refuse its
// exit: 401 (no key, region offered) and outages pass, 403 (refused) fails.
func TestVpsAIProbeStatusTellsRefusalApart(t *testing.T) {
	status, err := utils.NewUnsignedRanges[uint16](vpsAIProbeStatus)
	if err != nil {
		t.Fatal(err)
	}
	for code, want := range map[uint16]bool{200: true, 401: true, 404: true, 429: true, 503: true, 403: false} {
		if got := status.Check(code); got != want {
			t.Errorf("status %d passes = %v, want %v", code, got, want)
		}
	}
}

// The old panel's "移动优化" entry is a relay port on SG2's address that exits by SG.
func TestVps2vpnSmartKeepsARelayEntryApartFromItsHost(t *testing.T) {
	vpsOn(t)
	raw := config.DefaultRawConfig()
	sg, sg2, relay := "🇸🇬 新加坡 · 2.0x", "🇸🇬 新加坡2 · 5.0x", "🇸🇬 新加坡(移动优化) · 2.0x"
	raw.Proxy = []map[string]any{
		vpsReality(sg+" · Reality", "192.0.2.1"), vpsHy2(sg+" · Hysteria2", "192.0.2.1"),
		vpsReality(sg+" · Reality-IPv6", "2001:db8::1"), vpsHy2(sg+" · HY2-IPv6", "2001:db8::1"),
		vpsReality(sg2+" · Reality", "192.0.2.2"), vpsHy2(sg2+" · Hysteria2", "192.0.2.2"),
		vpsReality(relay+" · Reality", "192.0.2.2"), vpsHy2(relay+" · Hysteria2", "192.0.2.2"),
	}
	var labels []any
	for _, label := range []string{sg, sg2, relay} {
		labels = append(labels, label)
	}
	raw.ProxyGroup = []map[string]any{{"name": "节点选择", "type": "select", "proxies": labels}}
	for _, label := range []string{sg, sg2, relay} {
		var members []any
		for _, p := range raw.Proxy {
			if strings.HasPrefix(vpsName(p), label+" · ") {
				members = append(members, vpsName(p))
			}
		}
		raw.ProxyGroup = append(raw.ProxyGroup, map[string]any{"name": label, "type": "fallback", "proxies": members,
			"url": vpsProbeURL, "hidden": true})
	}
	raw.Rule = []string{"MATCH,节点选择"}
	vps2vpnEnhance(raw, -1)

	for _, g := range raw.ProxyGroup {
		name := vpsName(g)
		if !strings.HasPrefix(name, "⚡ 🇸🇬") {
			continue
		}
		var members []string
		switch m := g["proxies"].(type) {
		case []string:
			members = m
		}
		stems := map[string]bool{}
		for _, m := range members {
			stems[vpsLineStem(m)] = true
		}
		if len(stems) != 1 {
			t.Fatalf("%s joins lines of different servers: %v", name, members)
		}
	}
	if g := vpsGroup(raw, "⚡ "+sg); g == nil || len(g["proxies"].([]string)) != 4 {
		t.Fatalf("SG = %v, want its IPv4 and IPv6 lines together", g)
	}
	if _, err := vpsParse(t, raw); err != nil {
		t.Fatalf("parse: %v", err)
	}
}

func TestVpsRoutesAIZeroAllocsOnLowercaseRules(t *testing.T) {
	rules := []string{
		"DOMAIN-SUFFIX,example.com,DIRECT",
		"DOMAIN,cdn.example.org,PROXY",
		"DOMAIN-SUFFIX,sub.site123.example,DIRECT",
		"IP-CIDR,192.0.2.0/24,DIRECT,no-resolve",
		"GEOSITE,cn,DIRECT",
		"RULE-SET,private,DIRECT",
		"MATCH,PROXY",
	}
	if vpsRoutesAI(rules) {
		t.Fatal("non-AI rules unexpectedly matched AI")
	}
	allocs := testing.AllocsPerRun(50, func() {
		if vpsRoutesAI(rules) {
			t.Fatal("unexpected AI match")
		}
	})
	if allocs != 0 {
		t.Fatalf("vpsRoutesAI allocated %.1f times/op on lowercase rules, want 0", allocs)
	}
	if !vpsRoutesAI([]string{"DOMAIN-SUFFIX,OPENAI.COM,PROXY"}) {
		t.Fatal("uppercase AI rule must still match")
	}
	if !vpsRoutesAI([]string{"DOMAIN,api.claude.ai.,PROXY"}) {
		t.Fatal("trailing-dot AI subdomain must still match")
	}
}

func BenchmarkVpsRoutesAI8000Rules(b *testing.B) {
	rules := make([]string, 8000)
	for i := range rules {
		rules[i] = "DOMAIN-SUFFIX,site" + strconv.Itoa(i) + ".example.com,DIRECT"
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if vpsRoutesAI(rules) {
			b.Fatal("unexpected match")
		}
	}
}

func BenchmarkVps2vpnEnhance300Proxies(b *testing.B) {
	prev := vpsSmartEnabled.Swap(true)
	b.Cleanup(func() { vpsSmartEnabled.Store(prev) })
	baseProxies := make([]map[string]any, 0, 300)
	baseGroups := []map[string]any{{"name": "Proxy", "type": "select", "proxies": []any{"Auto"}}}
	for i := 0; i < 100; i++ {
		host := "192.0.2." + strconv.Itoa((i%250)+1)
		stem := "SG" + strconv.Itoa(i)
		baseProxies = append(baseProxies,
			map[string]any{"name": stem + " Hysteria2", "type": "hysteria2", "server": host, "port": 8443},
			map[string]any{"name": stem + " Reality", "type": "vless", "server": host, "port": 443, "client-fingerprint": "chrome", "reality-opts": map[string]any{"public-key": "k"}},
			map[string]any{"name": stem + " TUIC", "type": "tuic", "server": host, "port": 9443},
		)
	}
	rules := []string{"DOMAIN-SUFFIX,example.com,DIRECT", "MATCH,Proxy"}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		raw := &config.RawConfig{
			Proxy:      baseProxies,
			ProxyGroup: append([]map[string]any(nil), baseGroups...),
			Rule:       append([]string(nil), rules...),
		}
		res := vps2vpnEnhanceResult(raw, 0)
		if res.addedGroups == 0 {
			b.Fatal("expected groups added")
		}
	}
}

// Every probed group the smart line adds stays lazy, so an idle client sends no
// health checks through the user's lines (#388).
func TestVps2vpnEnhanceAddsOnlyLazyGroups(t *testing.T) {
	vpsOn(t)
	raw := vpsTestRaw("MATCH,Proxy")
	before := len(raw.ProxyGroup)
	vps2vpnEnhance(raw, 0)
	if len(raw.ProxyGroup) == before {
		t.Fatal("no groups added")
	}
	for _, g := range raw.ProxyGroup[before:] {
		if _, probed := g["url"]; probed && g["lazy"] != true {
			t.Fatalf("group %v is probed but not lazy", g["name"])
		}
	}
}
