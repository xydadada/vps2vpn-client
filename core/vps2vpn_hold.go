package core

import (
	"encoding/json"
	"slices"
	"strings"
	"sync"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/tunnel"
)

// A fallback goes back to its first server once it answers, moving the exit IP
// again (R-13): one that moved by itself is set where it went, until that dies.

type serverHolds struct {
	mu   sync.Mutex
	held map[string]string
	now  map[string]string
}

func newServerHolds() *serverHolds {
	return &serverHolds{held: map[string]string{}, now: map[string]string{}}
}

var smartServerHolds = newServerHolds()

var vpsTierGroups = []string{vpsFirstGroup, vpsCheapGroup, vpsBusyGroup, vpsDearGroup, vpsDownGroup}

func vpsTierGroup(name string) bool {
	return slices.ContainsFunc(vpsTierGroups, func(tier string) bool { return strings.HasPrefix(name, tier) })
}

// Not the smart line over tiers: a cheaper tier that is back is used again.
func vpsHoldsServers(name string, members []string) bool {
	if name != vpsSmartGroup && !vpsTierGroup(name) {
		return false
	}
	return !slices.ContainsFunc(members, vpsTierGroup)
}

type holdGroup interface {
	Now() string
	MarshalJSON() ([]byte, error)
	ForceSet(name string)
}

type heldGroup struct {
	name    string
	group   holdGroup
	members []string
	alive   func(member string) bool
}

func fallbackFixed(group holdGroup) string {
	data, err := group.MarshalJSON()
	if err != nil {
		return ""
	}
	var view struct {
		Fixed string `json:"fixed"`
	}
	if json.Unmarshal(data, &view) != nil {
		return ""
	}
	return view.Fixed
}

// A set pick other than the hold is the user's and ends it; otherwise a held
// server that answers is put back (after a load, or a network that was gone).
func (h *serverHolds) apply(groups []heldGroup) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if len(groups) == 0 && len(h.now) == 0 {
		return false
	}
	moved := false
	var present map[string]bool
	if len(h.now) > 0 {
		present = make(map[string]bool, len(groups))
	}
	for _, g := range groups {
		if present != nil {
			present[g.name] = true
		}
		now := g.group.Now()
		fixed := fallbackFixed(g.group)
		held := h.held[g.name]
		last, seen := h.now[g.name]
		switch {
		case fixed != "":
			if fixed != held {
				held = ""
			}
		case held != "" && slices.Contains(g.members, held) && g.alive(held):
			if now != held {
				g.group.ForceSet(held)
				now = g.group.Now()
				moved = true
			}
		case seen && now != last && g.alive(now):
			g.group.ForceSet(now)
			held = now
		}
		h.now[g.name] = now
		if held == "" {
			delete(h.held, g.name)
		} else {
			h.held[g.name] = held
		}
	}
	if present != nil {
		for name := range h.now {
			if !present[name] {
				delete(h.now, name)
				delete(h.held, name)
			}
		}
	}
	return moved
}

// A manual pick or release takes ownership even if the selected server is
// unchanged. The next observation must not count that choice as a failover.
func (h *serverHolds) forget(name string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.held, name)
	delete(h.now, name)
}

func (h *serverHolds) clear() {
	h.mu.Lock()
	defer h.mu.Unlock()
	clear(h.held)
	clear(h.now)
}

func currentHeldGroups() []heldGroup {
	var groups []heldGroup
	for name, proxy := range tunnel.AllProxies() {
		if name != vpsSmartGroup && !vpsTierGroup(name) {
			continue
		}
		group, ok := adapterAs[*outboundgroup.Fallback](proxy)
		if !ok {
			continue
		}
		raw := group.Proxies()
		members := make([]string, len(raw))
		for i, member := range raw {
			members[i] = member.Name()
		}
		if !vpsHoldsServers(name, members) {
			continue
		}
		groups = append(groups, heldGroup{
			name:    name,
			group:   group,
			members: members,
			alive: func(member string) bool {
				url := groupTestURL(group)
				for _, proxy := range group.Proxies() {
					if proxy.Name() == member {
						return proxy.AliveForTestUrl(url)
					}
				}
				return false
			},
		})
	}
	return groups
}

// A stop keeps the holds, for the next start to put back.
func holdSmartServers(h *serverHolds) {
	if !vpsSmartEnabled.Load() {
		h.clear()
		return
	}
	if !isRunning.Load() {
		return
	}
	selectMu.Lock()
	defer selectMu.Unlock()
	holdSmartServersLocked(h)
}

func holdSmartServersLocked(h *serverHolds) {
	if h.apply(currentHeldGroups()) {
		refreshRouteLocked(routeUnchanged)
	}
}
