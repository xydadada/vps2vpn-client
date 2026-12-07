package core

import (
	"encoding/json"
	"fmt"
	"testing"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/adapter/provider"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
)

func newBuiltInGlobalProxy(tb testing.TB, count int) constant.Proxy {
	tb.Helper()
	nodes := make([]constant.Proxy, count)
	for i := range nodes {
		nodes[i] = namedProxy(fmt.Sprintf("node-%04d", i))
	}
	hc := provider.NewHealthCheck(nodes, "", 0, 0, true, nil)
	pd, err := provider.NewCompatibleProvider(provider.ReservedName, nodes, hc)
	if err != nil {
		tb.Fatalf("NewCompatibleProvider: %v", err)
	}
	sel, err := outboundgroup.NewSelector(
		outboundgroup.GroupCommonOption{Name: globalProxyName},
		outboundgroup.SelectorOption{},
		namedProxy("DIRECT"),
		[]cp.ProxyProvider{pd},
	)
	if err != nil {
		tb.Fatalf("NewSelector: %v", err)
	}
	return adapter.NewProxy(sel)
}

func TestGroupViewBuiltInGlobalSetsHiddenAndName(t *testing.T) {
	global := newBuiltInGlobalProxy(t, 12)
	raw, err := groupView(global)
	if err != nil {
		t.Fatalf("groupView: %v", err)
	}
	var decoded map[string]any
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatalf("json.Unmarshal: %v", err)
	}
	if decoded["hidden"] != true {
		t.Fatalf("hidden = %v, want true", decoded["hidden"])
	}
	if decoded["name"] != globalProxyName {
		t.Fatalf("name = %v, want %s", decoded["name"], globalProxyName)
	}
	all, ok := decoded["all"].([]any)
	if !ok || len(all) != 12 {
		t.Fatalf("len(all) = %d, want 12", len(all))
	}
}

func BenchmarkGroupViewBuiltInGlobal(b *testing.B) {
	global := newBuiltInGlobalProxy(b, 1000)
	b.ReportAllocs()
	b.ResetTimer()
	for range b.N {
		raw, err := groupView(global)
		if err != nil || len(raw) == 0 {
			b.Fatalf("groupView failed: %v", err)
		}
	}
}
