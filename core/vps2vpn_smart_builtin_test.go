package core

import (
	"reflect"
	"testing"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
)

func TestVpsSmartPreservesBuiltinDefaultSelectors(t *testing.T) {
	for _, builtin := range []string{"DIRECT", "REJECT", "REJECT-DROP", "COMPATIBLE", "PASS", "PASS-RULE"} {
		for _, decoded := range []bool{false, true} {
			name := builtin + "/strings"
			if decoded {
				name = builtin + "/decoded"
			}
			t.Run(name, func(t *testing.T) {
				vpsOn(t)
				raw := config.DefaultRawConfig()
				raw.Proxy = []map[string]any{
					{"name": "Node A", "type": "socks5", "server": "192.0.2.1", "port": 1080},
					{"name": "Node B", "type": "socks5", "server": "192.0.2.2", "port": 1080},
				}
				var choices any = []string{builtin, "Proxy"}
				if decoded {
					choices = []any{builtin, "Proxy"}
				}
				raw.ProxyGroup = []map[string]any{
					{"name": "Policy", "type": "select", "proxies": choices},
					{"name": "Proxy", "type": "select", "proxies": []any{"Node A", "Node B"}},
				}
				raw.Rule = []string{"SUB-RULE,(DOMAIN,example.com),PolicyRules", "MATCH,DIRECT"}
				raw.SubRules = map[string][]string{
					"PolicyRules": {"DOMAIN,example.com,Policy", "MATCH,DIRECT"},
				}

				result := vps2vpnEnhanceResult(raw, -1)
				if got := vpsGroup(raw, "Policy")["proxies"]; !reflect.DeepEqual(got, choices) {
					t.Errorf("policy choices = %v, want unchanged %v", got, choices)
				}
				if result.selectIndex != 1 {
					t.Errorf("main selector = %d, want 1", result.selectIndex)
				}
				if got := vpsGroup(raw, "Proxy")["proxies"].([]any)[0]; got != vpsSmartGroup {
					t.Errorf("main selector starts with %v, want smart line", got)
				}

				cfg, err := vpsParse(t, raw)
				if err != nil {
					t.Fatal(err)
				}
				selected := cfg.Proxies["Policy"].Unwrap(&constant.Metadata{}, false)
				if selected == nil || selected.Name() != builtin {
					t.Errorf("parsed policy default = %v, want %s", selected, builtin)
				}
				if builtin == "PASS-RULE" {
					metadata := &constant.Metadata{Host: "example.com", NetWork: constant.TCP}
					helper := constant.RuleMatchHelper{
						CheckPassRule: func(name string) bool {
							for proxy := cfg.Proxies[name]; proxy != nil; proxy = proxy.Unwrap(metadata, false) {
								if proxy.Type() == constant.PassRule {
									return true
								}
							}
							return false
						},
					}
					if matched, target := cfg.Rules[0].Match(metadata, helper); !matched || target != "DIRECT" {
						t.Errorf("sub-rule matched=%v target=%s, want DIRECT after PASS-RULE", matched, target)
					}
				}
			})
		}
	}
}
