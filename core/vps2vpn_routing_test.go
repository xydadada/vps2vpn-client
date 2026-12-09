package core

import (
	"fmt"
	"net/netip"
	"slices"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/config"
)

type vpsRouteSample struct {
	name      string
	raw       func() *config.RawConfig
	main      string
	addsAI    bool
	probes    []string
	keepApart [][2]string
}

func vpsLine(kind, name, server string) map[string]any {
	switch kind {
	case "reality":
		return vpsReality(name, server)
	case "tuic":
		return vpsTuic(name, server)
	}
	return vpsHy2(name, server)
}

func vpsRouteSamples() []vpsRouteSample {
	probes := []string{
		"www.example.com", "shop.example.cn", "ads.example.net", "printer.lan",
		"api.openai.com", "claude.ai", "gemini.google.com", "www.google.com", "suno.com",
		"192.168.1.20", "10.1.2.3", "198.51.100.7", "2001:db8::99",
	}
	return []vpsRouteSample{
		{
			name: "vps2vpn panel",
			raw: func() *config.RawConfig {
				raw := config.DefaultRawConfig()
				raw.Proxy = []map[string]any{
					vpsLine("reality", "Tokyo ×1 Reality", "192.0.2.10"),
					vpsLine("hy2", "Tokyo ×1 Hysteria2", "192.0.2.10"),
					vpsLine("reality", "Tokyo ×1 Reality IPv6", "2001:db8::10"),
					vpsLine("reality", "Osaka ×2 Reality", "192.0.2.20"),
					vpsLine("tuic", "Osaka ×2 TUIC", "192.0.2.20"),
				}
				lines := []any{"Tokyo ×1 Reality", "Tokyo ×1 Hysteria2", "Tokyo ×1 Reality IPv6", "Osaka ×2 Reality", "Osaka ×2 TUIC"}
				raw.ProxyGroup = []map[string]any{
					{"name": "🚀 节点选择", "type": "select", "proxies": lines},
					{"name": "🤖 AI", "type": "select", "proxies": lines},
				}
				raw.RuleProvider = map[string]map[string]any{
					"ai": {"type": "http", "behavior": "domain", "format": "mrs", "url": "https://203.0.113.1/rules/ai.mrs", "path": "./rules/ai.mrs"},
				}
				raw.Rule = []string{
					"RULE-SET,ai,🤖 AI",
					"DOMAIN-SUFFIX,cn,DIRECT",
					"DOMAIN-SUFFIX,lan,DIRECT",
					"IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
					"IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
					"MATCH,🚀 节点选择",
				}
				return raw
			},
			main:      "🚀 节点选择",
			probes:    probes,
			keepApart: [][2]string{{"Tokyo ×1 Reality", "Osaka ×2 Reality"}},
		},
		{
			name: "old panel",
			raw: func() *config.RawConfig {
				raw := config.DefaultRawConfig()
				raw.Proxy = []map[string]any{
					vpsLine("reality", "香港 01 | Reality", "192.0.2.31"),
					vpsLine("hy2", "香港 01 | Hysteria2", "192.0.2.31"),
					vpsLine("reality", "新加坡 01 | Reality", "192.0.2.41"),
					vpsLine("hy2", "新加坡 01 | Hysteria2", "192.0.2.41"),
				}
				raw.ProxyGroup = []map[string]any{
					{"name": "Domestic", "type": "select", "proxies": []any{"DIRECT", "Proxy"}},
					{"name": "AdBlock", "type": "select", "proxies": []any{"REJECT", "DIRECT"}},
					{"name": "Final", "type": "select", "proxies": []any{"Proxy", "DIRECT"}},
					{"name": "Proxy", "type": "select", "proxies": []any{"香港 01 | Reality", "香港 01 | Hysteria2", "新加坡 01 | Reality", "新加坡 01 | Hysteria2"}},
				}
				raw.Rule = []string{
					"DOMAIN-KEYWORD,ads,AdBlock",
					"DOMAIN-SUFFIX,cn,Domestic",
					"IP-CIDR,192.168.0.0/16,Domestic,no-resolve",
					"MATCH,Final",
				}
				return raw
			},
			main:      "Proxy",
			addsAI:    true,
			probes:    probes,
			keepApart: [][2]string{{"香港 01 | Reality", "新加坡 01 | Reality"}},
		},
		{
			name: "V2Board",
			raw: func() *config.RawConfig {
				raw := config.DefaultRawConfig()
				raw.Proxy = []map[string]any{
					vpsLine("hy2", "🇯🇵 日本 | Hysteria2", "192.0.2.51"),
					vpsLine("reality", "🇯🇵 日本 | Reality", "192.0.2.52"),
					vpsLine("reality", "🇯🇵 日本 | Reality IPv6", "2001:db8::51"),
					vpsLine("hy2", "🇺🇸 美国 01", "us.example.com"),
					vpsLine("hy2", "🇺🇸 美国 02", "us2.example.com"),
				}
				lines := []any{"🇯🇵 日本 | Hysteria2", "🇯🇵 日本 | Reality", "🇯🇵 日本 | Reality IPv6", "🇺🇸 美国 01", "🇺🇸 美国 02"}
				raw.ProxyGroup = []map[string]any{
					{"name": "节点选择", "type": "select", "proxies": append([]any{"自动选择", "故障转移"}, lines...)},
					{"name": "自动选择", "type": "url-test", "proxies": lines, "url": vpsProbeURL, "interval": 300},
					{"name": "故障转移", "type": "fallback", "proxies": lines, "url": vpsProbeURL, "interval": 300},
					{"name": "全球直连", "type": "select", "proxies": []any{"DIRECT", "节点选择"}},
					{"name": "广告拦截", "type": "select", "proxies": []any{"REJECT", "DIRECT"}},
					{"name": "漏网之鱼", "type": "select", "proxies": []any{"节点选择", "DIRECT"}},
				}
				raw.Rule = []string{
					"DOMAIN-SUFFIX,ads.example.net,广告拦截",
					"DOMAIN-SUFFIX,google.com,节点选择",
					"DOMAIN-KEYWORD,google,节点选择",
					"DOMAIN-SUFFIX,cn,全球直连",
					"IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
					"IP-CIDR6,2001:db8::/32,节点选择,no-resolve",
					"MATCH,漏网之鱼",
				}
				return raw
			},
			main:   "节点选择",
			addsAI: true,
			probes: probes,
			keepApart: [][2]string{
				{"🇯🇵 日本 | Hysteria2", "🇯🇵 日本 | Reality"},
				{"🇺🇸 美国 01", "🇺🇸 美国 02"},
			},
		},
	}
}

// vpsRouteTarget is where the first matching rule sends host. It reads only
// the rule kinds the samples use; a domain never matches an IP rule, as with
// no-resolve, and remote rule sets never match.
func vpsRouteTarget(rules []string, providers map[string]map[string]any, host string) string {
	addr, addrErr := netip.ParseAddr(host)
	for _, rule := range rules {
		parts := strings.Split(rule, ",")
		kind := strings.ToUpper(parts[0])
		if kind == "MATCH" {
			return parts[1]
		}
		payload, target := parts[1], parts[2]
		matched := false
		switch kind {
		case "DOMAIN":
			matched = addrErr != nil && host == payload
		case "DOMAIN-SUFFIX":
			matched = addrErr != nil && (host == payload || hasDomainSuffix(host, payload))
		case "DOMAIN-KEYWORD":
			matched = addrErr != nil && strings.Contains(host, payload)
		case "IP-CIDR", "IP-CIDR6":
			matched = addrErr == nil && netip.MustParsePrefix(payload).Contains(addr)
		case "RULE-SET":
			if p, ok := providers[payload]; ok && p["type"] == "inline" {
				for _, d := range p["payload"].([]any) {
					suffix := strings.TrimPrefix(fmt.Sprint(d), "+.")
					matched = matched || addrErr != nil && (host == suffix || hasDomainSuffix(host, suffix))
				}
			}
		}
		if matched {
			return target
		}
	}
	return ""
}

func vpsMembers(g map[string]any) []string {
	switch v := g["proxies"].(type) {
	case []string:
		return v
	case []any:
		out := make([]string, len(v))
		for i, m := range v {
			out[i] = fmt.Sprint(m)
		}
		return out
	}
	return nil
}

// vpsReach lists every proxy line name reaches through groups.
func vpsReach(raw *config.RawConfig, name string, seen map[string]bool) []string {
	if seen[name] {
		return nil
	}
	seen[name] = true
	g := vpsGroup(raw, name)
	if g == nil {
		return []string{name}
	}
	var out []string
	for _, m := range vpsMembers(g) {
		out = append(out, vpsReach(raw, m, seen)...)
	}
	return out
}

func TestVps2vpnRewriteKeepsTheSubscriptionsRouting(t *testing.T) {
	vpsOn(t)
	for _, s := range vpsRouteSamples() {
		t.Run(s.name, func(t *testing.T) {
			before := s.raw()
			raw := s.raw()
			groupsBefore := len(raw.ProxyGroup)
			vps2vpnEnhance(raw, 0)

			main := vpsGroup(raw, s.main)
			if got := vpsMembers(main); len(got) == 0 || got[0] != vpsSmartGroup ||
				!slices.Equal(got[1:], vpsMembers(vpsGroup(before, s.main))) {
				t.Fatalf("main selector %q = %v, want the smart line before the subscription's own", s.main, got)
			}
			for i, g := range before.ProxyGroup {
				if g["name"] == s.main {
					continue
				}
				if got, want := vpsMembers(raw.ProxyGroup[i]), vpsMembers(g); !slices.Equal(got, want) {
					t.Fatalf("group %v changed: %v, was %v", g["name"], got, want)
				}
			}
			if added := vpsGroup(raw, vpsAIGroup) != nil; added != s.addsAI {
				t.Fatalf("AI group added = %v, want %v", added, s.addsAI)
			}
			for _, host := range s.probes {
				want := vpsRouteTarget(before.Rule, before.RuleProvider, host)
				if s.addsAI && vpsDomainMatchesAI(host, false) {
					want = vpsAIGroup
				}
				if got := vpsRouteTarget(raw.Rule, raw.RuleProvider, host); got != want {
					t.Errorf("%s goes to %q, was %q", host, got, want)
				}
			}
			for _, g := range raw.ProxyGroup[groupsBefore:] {
				if g["type"] != "url-test" {
					continue
				}
				var addrs []string
				for _, m := range vpsMembers(g) {
					for _, p := range raw.Proxy {
						if vpsName(p) == m {
							addrs = append(addrs, vpsProxyServer(p))
						}
					}
				}
				for i := range addrs {
					for j := range i {
						if !vpsMayShareServer(addrs[i], addrs[j]) {
							t.Fatalf("group %v joins two exits %s and %s", g["name"], addrs[i], addrs[j])
						}
					}
				}
			}
			for _, pair := range s.keepApart {
				for _, g := range raw.ProxyGroup[groupsBefore:] {
					if g["type"] == "url-test" && slices.Contains(vpsMembers(g), pair[0]) && slices.Contains(vpsMembers(g), pair[1]) {
						t.Fatalf("%q and %q share group %v", pair[0], pair[1], g["name"])
					}
				}
				reach := vpsReach(raw, vpsSmartGroup, map[string]bool{})
				if !slices.Contains(reach, pair[0]) || !slices.Contains(reach, pair[1]) {
					t.Fatalf("smart line misses %v: %v", pair, reach)
				}
			}
			if _, err := vpsParse(t, raw); err != nil {
				t.Fatalf("parse: %v", err)
			}
		})
	}
}

func TestVpsAIDomainsCoverTheServersAIList(t *testing.T) {
	// The server's AI_SUFFIX (xydadada/vps2vpn, vps2vpn/rules.py) on 2026-12-09.
	server := []string{
		"anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com", "clau.de", "openai.com",
		"chatgpt.com", "oaistatic.com", "oaiusercontent.com", "sora.com", "gemini.google.com",
		"aistudio.google.com", "generativelanguage.googleapis.com", "notebooklm.google.com",
		"alkalimakersuite-pa.clients6.google.com", "proactivebackend-pa.googleapis.com",
		"ai.google.dev", "deepmind.google", "x.ai", "grok.com", "perplexity.ai", "chatgptusercontent.com",
		"character.ai", "replicate.com", "suno.com", "runwayml.com",
	}
	for _, d := range server {
		if !slices.Contains(vpsAIDomains, d) {
			t.Errorf("vpsAIDomains lacks %s", d)
		}
	}
	// AI_HELPER_SUFFIX entries that only AI sites use; the shared ones (sign-in, payments) stay out.
	helpers := []string{"gemini.google", "bard.google.com", "makersuite.google.com", "aisandbox-pa.googleapis.com"}
	for _, d := range vpsAIDomains {
		if !slices.Contains(server, d) && !slices.Contains(helpers, d) {
			t.Errorf("%s is neither the server's AI list nor an AI-only helper", d)
		}
	}
}

func TestVpsRoutesAIIgnoresRulesForAWholeCompanyOrTLD(t *testing.T) {
	for rule, want := range map[string]bool{
		"DOMAIN-SUFFIX,google.com,Proxy":     false,
		"DOMAIN-SUFFIX,googleapis.com,Proxy": false,
		"DOMAIN-SUFFIX,ai,Proxy":             false,
		"DOMAIN-KEYWORD,google,Proxy":        false,
		"DOMAIN-KEYWORD,api,Proxy":           false,
		"DOMAIN-SUFFIX,openai.com,Proxy":     true,
		"DOMAIN-SUFFIX,gemini.google.com,US": true,
		"DOMAIN,api.anthropic.com,US":        true,
		"DOMAIN-KEYWORD,openai,US":           true,
		"DOMAIN-KEYWORD,gemini,US":           true,
	} {
		if got := vpsRoutesAI([]string{rule}); got != want {
			t.Errorf("%s: routes AI = %v, want %v", rule, got, want)
		}
	}
}
