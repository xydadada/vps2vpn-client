package core

import (
	"reflect"
	"sync"

	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/dns"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

func handleGetTraffic(params TrafficParams) Traffic {
	up, down := statistic.DefaultManager.NowTraffic(params.OnlyProxy)
	return Traffic{Up: up, Down: down}
}

func handleGetTotalTraffic(params TrafficParams) Traffic {
	up, down := statistic.DefaultManager.TotalTraffic(params.OnlyProxy)
	return Traffic{Up: up, Down: down}
}

func handleGetTrafficSnapshot(params TrafficParams) TrafficSnapshot {
	curUp, curDown := statistic.DefaultManager.NowTraffic(params.OnlyProxy)
	totUp, totDown := statistic.DefaultManager.TotalTraffic(params.OnlyProxy)
	return TrafficSnapshot{
		Current: Traffic{Up: curUp, Down: curDown},
		Total:   Traffic{Up: totUp, Down: totDown},
	}
}

func handleResetTraffic() {
	statistic.DefaultManager.ResetStatistic()
}

func handleGetConnections() *statistic.Snapshot {
	return statistic.DefaultManager.Snapshot()
}

func handleGetConnectionCount() int {
	count := 0
	statistic.DefaultManager.Range(func(statistic.Tracker) bool {
		count++
		return true
	})
	return count
}

func handleCloseConnections() {
	statistic.DefaultManager.Range(func(c statistic.Tracker) bool {
		_ = c.Close()
		return true
	})
}

func handleResetConnections() {
	resolver.ResetConnection()
}

// A network change clears rather than waits out the TTLs: mihomo serves an
// expired entry once more before it refreshes it.
func handleClearDnsCache() {
	configMu.Lock()
	defer configMu.Unlock()
	dns.ClearAll()
}

// handleNetworkChanged is how the desktop host reports a new network, which
// Android's NetworkObserver reports through handleResetNetwork. The epoch
// moves so the probes left on the old network, which hang or were just
// closed, give up their slots and their answers.
func handleNetworkChanged() {
	handleClearDnsCache()
	bumpRouteEpoch()
	udpCheckNetworkChanged()
}

// A connection that went out over a network the device has left hangs until
// TCP gives up on it, and so do the DNS clients' pooled connections and the
// socket or QUIC connection a WireGuard, Hysteria2 or TUIC outbound shares.
func handleResetNetwork() {
	handleCloseConnections()
	resetOutbounds()
	handleNetworkChanged()
}

// handleHostNetworkChanged is a new network on the same adapter, such as a
// laptop moving from one Wi-Fi to a phone's hotspot: the smart groups check
// their lines at once, as after a reset, instead of up to two minutes later.
func handleHostNetworkChanged() {
	handleNetworkChanged()
	checkSmartGroups()
}

// handleNetworkReset is the desktop's handleResetNetwork, which the host sends
// after a wake or a move of the default network. The smart groups check their
// lines at once rather than at their next interval, so a line the new network
// cannot reach is left before the traffic piles onto it.
func handleNetworkReset() {
	handleResetNetwork()
	checkSmartGroups()
}

type providerGroup interface {
	Providers() []cp.ProxyProvider
}

type fastCacheResetter interface {
	ResetFastCache()
}

type groupCheck struct {
	name  string
	group providerGroup
	reset fastCacheResetter
}

func smartGroupWaves(proxies map[string]constant.Proxy) [][]groupCheck {
	height := make(map[string]int)
	visiting := make(map[string]bool)
	var byWave [][]groupCheck

	var dfs func(name string, proxy constant.Proxy) (int, bool)
	dfs = func(name string, proxy constant.Proxy) (int, bool) {
		if h, done := height[name]; done {
			return h, true
		}
		if visiting[name] || proxy == nil {
			return -1, false
		}
		group, ok := proxy.Adapter().(providerGroup)
		if !ok {
			return -1, false
		}
		visiting[name] = true
		maxChild := -1
		for _, pd := range group.Providers() {
			for _, member := range pd.Proxies() {
				if member == nil {
					continue
				}
				child := member
				childName := member.Name()
				if _, isGroup := child.Adapter().(providerGroup); !isGroup {
					if childName == "" {
						continue
					}
					mapped, exists := proxies[childName]
					if !exists {
						continue
					}
					child = mapped
				}
				if childName == "" || visiting[childName] {
					continue
				}
				if ch, childIsGroup := dfs(childName, child); childIsGroup && ch > maxChild {
					maxChild = ch
				}
			}
		}
		delete(visiting, name)
		h := maxChild + 1
		height[name] = h
		for len(byWave) <= h {
			byWave = append(byWave, nil)
		}
		reset, _ := proxy.Adapter().(fastCacheResetter)
		byWave[h] = append(byWave[h], groupCheck{name: name, group: group, reset: reset})
		return h, true
	}

	for _, name := range []string{vpsSmartGroup, vpsAIGroup} {
		if proxy, ok := proxies[name]; ok {
			dfs(name, proxy)
		}
	}
	return byWave
}

func providerIdentity(pd cp.ProxyProvider) (any, bool) {
	rv := reflect.ValueOf(pd)
	if rv.IsValid() && rv.Comparable() {
		return pd, true
	}
	return nil, false
}

func checkSmartGroups() {
	waves := smartGroupWaves(tunnel.AllProxies())
	if len(waves) == 0 {
		return
	}
	safeGo("health check smart groups", func() {
		checked := make(map[any]struct{})
		for _, wave := range waves {
			for _, gc := range wave {
				if gc.reset != nil {
					gc.reset.ResetFastCache()
				}
			}
			var wg sync.WaitGroup
			for _, gc := range wave {
				for _, pd := range gc.group.Providers() {
					if id, ok := providerIdentity(pd); ok {
						if _, done := checked[id]; done {
							continue
						}
						checked[id] = struct{}{}
					}
					provider := pd
					label := gc.name
					wg.Add(1)
					safeGo("health check "+label, func() {
						defer wg.Done()
						provider.HealthCheck()
					})
				}
			}
			wg.Wait()
			for _, gc := range wave {
				if gc.reset != nil {
					gc.reset.ResetFastCache()
				}
			}
		}
	})
}

type networkResetter interface{ ResetNetwork() }

// AllProxies keeps one proxy per name; providers may each hold one by that name.
func resetOutbounds() {
	reset := make(map[networkResetter]struct{})
	visit := func(proxy constant.Proxy) {
		outbound, ok := proxy.Adapter().(networkResetter)
		if !ok {
			return
		}
		if _, done := reset[outbound]; done {
			return
		}
		reset[outbound] = struct{}{}
		outbound.ResetNetwork()
	}
	for _, proxy := range tunnel.AllProxies() {
		visit(proxy)
	}
	for _, provider := range tunnel.ProvidersSnapshot() {
		for _, proxy := range provider.Proxies() {
			visit(proxy)
		}
	}
}

// A connection that is already gone is closed as far as the host is concerned.
func handleCloseConnection(params IDParams) error {
	if c := statistic.DefaultManager.Get(params.ID); c != nil {
		_ = c.Close()
	}
	return nil
}
