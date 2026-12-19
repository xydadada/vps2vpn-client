package core

import (
	"encoding/json"
	"sync"
	"testing"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/adapter/provider"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
)

type networkPickMember struct {
	constant.Proxy
	delay uint16
}

func (m *networkPickMember) LastDelayForTestUrl(string) uint16 { return m.delay }
func (m *networkPickMember) AliveForTestUrl(string) bool       { return true }

func networkPickGroup(t *testing.T) (*outboundgroup.URLTest, *networkPickMember) {
	t.Helper()
	a := &networkPickMember{namedProxy("a"), 80}
	b := &networkPickMember{namedProxy("b"), 10}
	members := []constant.Proxy{a, b}
	pd, err := provider.NewCompatibleProvider("members", members, provider.NewHealthCheck(members, "", 0, 0, true, nil))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = pd.Close() })
	group, err := outboundgroup.NewURLTest(outboundgroup.GroupCommonOption{Name: "server"},
		outboundgroup.URLTestOption{Tolerance: 50}, namedProxy("empty"), []cp.ProxyProvider{pd})
	if err != nil {
		t.Fatal(err)
	}
	return group, b
}

func TestURLTestNetworkPickDropsOldToleranceAndKeepsManualChoice(t *testing.T) {
	group, b := networkPickGroup(t)
	if got := group.Now(); got != "b" {
		t.Fatalf("initial pick = %q", got)
	}
	b.delay = 95
	if got := group.Now(); got != "b" {
		t.Fatalf("pick changed inside the cache window: %q", got)
	}
	group.InvalidateNetworkPick()
	if got := group.Now(); got != "a" {
		t.Fatalf("still using the previous network's pick: %q", got)
	}
	group.ForceSet("b")
	group.InvalidateNetworkPick()
	if got := group.Now(); got != "b" {
		t.Fatalf("manual pick lost: %q", got)
	}
}

func TestURLTestNetworkPickConcurrentSelectionAndStatus(t *testing.T) {
	group, _ := networkPickGroup(t)
	group.ForceSet("a")
	var wg sync.WaitGroup
	for worker := range 6 {
		wg.Go(func() {
			for i := range 300 {
				switch worker {
				case 0:
					group.ForceSet([]string{"a", "b"}[i%2])
				case 1:
					group.InvalidateNetworkPick()
				case 2, 3:
					_ = group.Unwrap(nil, true)
					_ = group.Now()
				default:
					data, err := group.MarshalJSON()
					if err != nil {
						t.Error(err)
						return
					}
					var state struct{ Now, Fixed string }
					if err := json.Unmarshal(data, &state); err != nil {
						t.Error(err)
						return
					}
					if state.Now == "" || state.Now != state.Fixed {
						t.Errorf("inconsistent status: %s", data)
						return
					}
				}
			}
		})
	}
	wg.Wait()
	group.ForceSet("b")
	if got := group.Now(); got != "b" {
		t.Fatalf("final selection = %q", got)
	}
}
