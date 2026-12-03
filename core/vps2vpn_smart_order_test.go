package core

import (
	"bytes"
	"encoding/json"
	"slices"
	"testing"

	"github.com/metacubex/mihomo/config"
)

func TestVpsServerGroupReusesOriginalGroups(t *testing.T) {
	want := []string{"Node Reality", "Node Hysteria2"}
	for _, test := range []struct {
		name   string
		values any
		extra  map[string]any
		reuse  bool
	}{
		{"same strings", slices.Clone(want), nil, true},
		{"same decoded", []any{want[0], want[1]}, nil, true},
		// The subscription's own order is its owner's choice (a vps2vpn panel's
		// tcp_first, IPv6 copies last): the same lines in another order reuse it.
		{"reverse order", []string{want[1], want[0]}, nil, true},
		{"one line more", []string{want[0], want[1], "Other"}, nil, false},
		{"inherited health", slices.Clone(want), map[string]any{"url": "https://example.com/health", "interval": 300, "lazy": true, "expected-status": "204"}, true},
		{"providers", slices.Clone(want), map[string]any{"use": []string{"provider"}}, false},
		{"all members", slices.Clone(want), map[string]any{"include-all": true}, false},
		{"all proxies", slices.Clone(want), map[string]any{"include-all-proxies": true}, false},
		{"all providers", slices.Clone(want), map[string]any{"include-all-providers": true}, false},
		{"filter", slices.Clone(want), map[string]any{"filter": "Reality"}, false},
		{"excluded type", slices.Clone(want), map[string]any{"exclude-type": "hysteria2"}, false},
		{"excluded name", slices.Clone(want), map[string]any{"exclude-filter": "Reality"}, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			raw := config.DefaultRawConfig()
			original := map[string]any{"name": "Original", "type": "fallback", "proxies": test.values}
			for k, v := range test.extra {
				original[k] = v
			}
			before, err := json.Marshal(original)
			if err != nil {
				t.Fatal(err)
			}
			raw.ProxyGroup = []map[string]any{original}
			name := vpsServerGroup(raw, want)
			if (name == "Original") != test.reuse {
				t.Fatalf("group %q, want reuse=%v", name, test.reuse)
			}
			after, err := json.Marshal(original)
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(after, before) {
				t.Fatal("the original subscription group was modified")
			}
			if !test.reuse && !slices.Equal(vpsGroup(raw, name)["proxies"].([]string), want) {
				t.Fatal("the smart-only group did not preserve the requested order")
			}
			if got := vpsServerGroup(raw, want); got != name {
				t.Fatalf("repeated construction chose %q after %q", got, name)
			}
		})
	}
}
