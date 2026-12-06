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

type serverHold struct {
	id   any
	now  string
	held string
}

type serverHolds struct {
	mu     sync.Mutex
	groups map[string]serverHold
}

var smartServerHolds = &serverHolds{groups: map[string]serverHold{}}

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
	id      any
	group   holdGroup
	members []string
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

func (h *serverHolds) apply(groups []heldGroup) {
	h.mu.Lock()
	defer h.mu.Unlock()
	present := make(map[string]bool, len(groups))
	for _, g := range groups {
		present[g.name] = true
		now := g.group.Now()
		fixed := fallbackFixed(g.group)
		last, known := h.groups[g.name]
		next := serverHold{id: g.id, now: now}
		switch {
		case !known:
		case last.id != g.id:
			if fixed == "" && last.held != "" && last.held != now && slices.Contains(g.members, last.held) {
				g.group.ForceSet(last.held)
				next.now = g.group.Now()
			}
			if (fixed == "" || fixed == last.held) && slices.Contains(g.members, last.held) {
				next.held = last.held
			}
		case fixed != "":
			if fixed == last.held {
				next.held = last.held
			}
		case now != last.now:
			g.group.ForceSet(now)
			next.held = now
		}
		h.groups[g.name] = next
	}
	for name := range h.groups {
		if !present[name] {
			delete(h.groups, name)
		}
	}
}

func currentHeldGroups() []heldGroup {
	var groups []heldGroup
	for name, proxy := range tunnel.AllProxies() {
		group, ok := adapterAs[*outboundgroup.Fallback](proxy)
		if !ok {
			continue
		}
		var members []string
		for _, member := range group.Proxies() {
			members = append(members, member.Name())
		}
		if vpsHoldsServers(name, members) {
			groups = append(groups, heldGroup{name: name, id: group, group: group, members: members})
		}
	}
	return groups
}

func holdSmartServers(h *serverHolds) {
	if !isRunning.Load() || !vpsSmartEnabled.Load() {
		h.apply(nil)
		return
	}
	selectMu.Lock()
	defer selectMu.Unlock()
	h.apply(currentHeldGroups())
}
