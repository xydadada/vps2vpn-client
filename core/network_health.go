package core

import (
	"sync"

	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
)

type networkPick interface{ InvalidateNetworkPick() }

type networkLayer struct {
	providers []cp.ProxyProvider
	picks     []networkPick
}

func networkLayers(proxies map[string]constant.Proxy) []networkLayer {
	var layers []networkLayer
	depth := make(map[cp.ProxyProvider]int)
	seen := make(map[providerGroup]int)
	var visit func(constant.Proxy) int
	visit = func(proxy constant.Proxy) int {
		group, ok := adapterAs[providerGroup](proxy)
		if !ok {
			return -1
		}
		if n, found := seen[group]; found {
			return n
		}
		seen[group] = -1
		last := -1
		for _, pd := range group.Providers() {
			if n, found := depth[pd]; found {
				last = max(last, n)
				continue
			}
			depth[pd] = -1
			n := 0
			for _, child := range pd.Proxies() {
				n = max(n, 1+visit(child))
			}
			depth[pd] = n
			if n == len(layers) {
				layers = append(layers, networkLayer{})
			}
			layers[n].providers = append(layers[n].providers, pd)
			last = max(last, n)
		}
		seen[group] = last
		if pick, ok := group.(networkPick); ok && last >= 0 {
			layers[last].picks = append(layers[last].picks, pick)
		}
		return last
	}
	visit(proxies[vpsSmartGroup])
	visit(proxies[vpsAIGroup])
	return layers
}

func checkNetworkGroups(proxies map[string]constant.Proxy, epoch uint64) {
	for _, layer := range networkLayers(proxies) {
		var wg sync.WaitGroup
		// Each provider runs up to ten probes internally.
		slots := make(chan struct{}, 8)
		for _, pd := range layer.providers {
			slots <- struct{}{}
			if routeState().CoreEpoch != epoch {
				<-slots
				break
			}
			wg.Add(1)
			safeGo("health check "+pd.Name(), func() {
				defer wg.Done()
				defer func() { <-slots }()
				if fresh, ok := pd.(interface{ CheckNewNetwork() }); ok {
					fresh.CheckNewNetwork()
				} else {
					pd.HealthCheck()
				}
			})
		}
		wg.Wait()
		if routeState().CoreEpoch != epoch {
			return
		}
		for _, pick := range layer.picks {
			pick.InvalidateNetworkPick()
		}
	}
}
