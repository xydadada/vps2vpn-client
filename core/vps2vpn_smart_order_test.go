package core

import (
	"bytes"
	"encoding/json"
	"slices"
	"testing"

	"github.com/metacubex/mihomo/config"
)

// A server's group is always the smart line's own url-test over its lines: a
// subscription group holding the same lines keeps its fixed order and is not
// changed.
func TestVpsServerGroupLeavesOriginalGroups(t *testing.T) {
	want := []string{"Node Reality", "Node Hysteria2"}
	for _, test := range []struct {
		name   string
		values any
	}{
		{"same strings", slices.Clone(want)},
		{"same decoded", []any{want[0], want[1]}},
		{"reverse order", []string{want[1], want[0]}},
	} {
		t.Run(test.name, func(t *testing.T) {
			raw := config.DefaultRawConfig()
			original := map[string]any{"name": "Original", "type": "fallback", "proxies": test.values}
			before, err := json.Marshal(original)
			if err != nil {
				t.Fatal(err)
			}
			raw.ProxyGroup = []map[string]any{original}
			name := vpsServerGroup(raw, want)
			if name == "Original" {
				t.Fatal("reused the subscription's fixed-order group")
			}
			after, err := json.Marshal(original)
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(after, before) {
				t.Fatal("the original subscription group was modified")
			}
			g := vpsGroup(raw, name)
			if g["type"] != "url-test" || !slices.Equal(g["proxies"].([]string), want) {
				t.Fatalf("server group = %v", g)
			}
		})
	}
}
