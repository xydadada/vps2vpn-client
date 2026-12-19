package core

import (
	"encoding/json"
	"sort"
	"sync"
	"time"
	"weak"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

// mihomo's fallback group moves to the next line without telling anyone, and a
// connection already open on the line it left stays there: an AI stream or a
// websocket on a dead line hangs until TCP gives up. Like sing-box url-test's
// interrupt_exist_connections, the watch closes the connections a fallback
// group sent out over the line it left, and only those, so the app reopens
// them on the line in use now.
//
// It only acts when the line left behind is down. A group that moves back to
// a preferred line that recovered leaves the connections on the line it moves
// away from, which still works.
const (
	lineWatchInterval = 2 * time.Second
	// A line that keeps dropping out and coming back has its connections
	// closed once per cooldown rather than on every flap.
	lineWatchCooldown = 30 * time.Second
	// A line the group left while it still worked keeps being watched this
	// long: its connections stay, and are closed if it goes down later (#295).
	lineWatchLeft = 10 * time.Minute
)

// Every fallback and url-test group is watched, not only the two the app adds
// (the smart line picks among one url-test group per server): a vps2vpn
// panel's subscription routes AI sites through its own per-server fallback
// groups (one server's protocols, so the exit IP stays put), and the app then
// adds no AI group of its own.

type lineGroup struct {
	name string
	// The group object; a config load builds new ones, and a group seen for
	// the first time has nothing to compare with.
	id    any
	now   string
	alive func(line string) bool
	// When the load that built id finished; zero when unknown.
	since time.Time
}

type lineMove struct {
	group string
	from  string
	to    string
	// Set: only connections opened before it, the older graph's (#302 #303).
	before time.Time
}

type lineSeen struct {
	id    any
	now   string
	alive func(line string) bool
}

type leftLine struct {
	at     time.Time
	before time.Time
}

type lineWatch struct {
	// Today only the watch's own ticker goroutine calls observe; the lock
	// keeps the maps safe should a second caller (a manual check) appear.
	mu       sync.Mutex
	cooldown time.Duration
	clock    func() time.Time
	seen     map[string]lineSeen
	closed   map[[2]string]time.Time
	// Moves off a line the cooldown held back. Connections opened on that line
	// since it was last closed would otherwise stay on it once the group has
	// moved on; they are closed when the cooldown ends if it is still down.
	deferred map[[2]string]leftLine
	// Lines each group left while they still worked, and when; only for the
	// group instance that left them.
	left map[string]map[string]leftLine
}

func newLineWatch(cooldown time.Duration, clock func() time.Time) *lineWatch {
	return &lineWatch{
		cooldown: cooldown,
		clock:    clock,
		seen:     map[string]lineSeen{},
		closed:   map[[2]string]time.Time{},
		deferred: map[[2]string]leftLine{},
		left:     map[string]map[string]leftLine{},
	}
}

func (w *lineWatch) watchLeft(group, line string, left leftLine) {
	if w.left[group] == nil {
		w.left[group] = map[string]leftLine{}
	}
	w.left[group][line] = left
}

// observe records where each group points now and answers the moves whose
// connections should be closed.
func (w *lineWatch) observe(groups []lineGroup) []lineMove {
	w.mu.Lock()
	defer w.mu.Unlock()
	if len(groups) == 0 && len(w.seen) == 0 && len(w.closed) == 0 && len(w.deferred) == 0 && len(w.left) == 0 {
		return nil
	}
	if len(groups) == len(w.seen) && len(w.left) == 0 && len(w.deferred) == 0 && len(w.closed) == 0 {
		steady := true
		for i, group := range groups {
			if i > 0 && groups[i-1].name >= group.name {
				steady = false
				break
			}
			last, ok := w.seen[group.name]
			if !ok || last.id != group.id || last.now != group.now {
				steady = false
				break
			}
		}
		if steady {
			return nil
		}
	}
	at := w.clock()
	var moves []lineMove
	var present map[string]bool
	if len(w.seen) > 0 {
		present = make(map[string]bool, len(groups))
	}
	clearCooldown := func(name string) {
		for key := range w.closed {
			if key[0] == name {
				delete(w.closed, key)
			}
		}
		for key := range w.deferred {
			if key[0] == name {
				delete(w.deferred, key)
			}
		}
	}
	for _, group := range groups {
		if present != nil {
			present[group.name] = true
		}
		last, known := w.seen[group.name]
		w.seen[group.name] = lineSeen{id: group.id, now: group.now, alive: group.alive}
		if !known {
			delete(w.left, group.name)
			continue
		}
		var downs map[string]leftLine
		if last.id != group.id {
			moves = append(moves, w.reloaded(group, last, at, clearCooldown)...)
		} else {
			if leftMap := w.left[group.name]; len(leftMap) > 0 {
				for line, left := range leftMap {
					switch {
					case line == group.now || at.Sub(left.at) >= lineWatchLeft:
						delete(leftMap, line)
					case group.alive != nil && !group.alive(line):
						delete(leftMap, line)
						if downs == nil {
							downs = map[string]leftLine{}
						}
						downs[line] = left
					}
				}
				if len(leftMap) == 0 {
					delete(w.left, group.name)
				}
			}
			if last.now != "" && last.now != group.now {
				if group.alive != nil && group.alive(last.now) {
					delete(w.deferred, [2]string{group.name, last.now})
					w.watchLeft(group.name, last.now, leftLine{at: at})
				} else {
					delete(w.left[group.name], last.now)
					if len(w.left[group.name]) == 0 {
						delete(w.left, group.name)
					}
					if downs == nil {
						downs = map[string]leftLine{}
					}
					downs[last.now] = leftLine{at: at}
				}
			}
		}
		if len(downs) > 0 {
			lines := make([]string, 0, len(downs))
			for line := range downs {
				lines = append(lines, line)
			}
			sort.Strings(lines)
			for _, line := range lines {
				key := [2]string{group.name, line}
				if closedAt, ok := w.closed[key]; ok && at.Sub(closedAt) < w.cooldown {
					w.deferred[key] = downs[line]
					continue
				}
				w.closed[key] = at
				delete(w.deferred, key)
				moves = append(moves, lineMove{group: group.name, from: line, to: group.now, before: downs[line].before})
			}
		}
	}
	if len(w.deferred) > 0 {
		for _, group := range groups {
			for key, left := range w.deferred {
				if key[0] != group.name {
					continue
				}
				if closedAt, ok := w.closed[key]; ok && at.Sub(closedAt) < w.cooldown {
					continue
				}
				delete(w.deferred, key)
				if group.now == key[1] || group.alive == nil {
					continue
				}
				if group.alive(key[1]) {
					if at.Sub(left.at) < lineWatchLeft {
						w.watchLeft(group.name, key[1], left)
					}
					continue
				}
				w.closed[key] = at
				moves = append(moves, lineMove{group: group.name, from: key[1], to: group.now, before: left.before})
			}
		}
	}
	if present != nil {
		for name := range w.seen {
			if !present[name] {
				delete(w.seen, name)
				delete(w.left, name)
				clearCooldown(name)
			}
		}
	}
	for key, closedAt := range w.closed {
		if at.Sub(closedAt) >= w.cooldown {
			delete(w.closed, key)
		}
	}
	return moves
}

// A config load closes none of the old group's connections (#303): its lines
// it saw down are closed now, its working ones stay watched as left lines.
func (w *lineWatch) reloaded(group lineGroup, last lineSeen, at time.Time, clearCooldown func(string)) []lineMove {
	old := w.left[group.name]
	delete(w.left, group.name)
	candidates := map[string]leftLine{}
	for line, left := range old {
		if at.Sub(left.at) < lineWatchLeft {
			candidates[line] = left
		}
	}
	for key, left := range w.deferred {
		if key[0] == group.name {
			candidates[key[1]] = left
		}
	}
	if last.now != "" {
		candidates[last.now] = leftLine{at: at}
	}
	clearCooldown(group.name)
	if group.since.IsZero() {
		return nil
	}
	lines := make([]string, 0, len(candidates))
	for line := range candidates {
		lines = append(lines, line)
	}
	sort.Strings(lines)
	var moves []lineMove
	for _, line := range lines {
		left := candidates[line]
		before := group.since
		if !left.before.IsZero() && left.before.Before(before) {
			before = left.before
		}
		if last.alive == nil || !last.alive(line) {
			w.closed[[2]string{group.name, line}] = at
			moves = append(moves, lineMove{group: group.name, from: line, to: group.now, before: before})
			continue
		}
		if line == group.now {
			continue
		}
		w.watchLeft(group.name, line, leftLine{at: left.at, before: before})
	}
	return moves
}

// A connection's chain runs from the line out through each group it passed,
// so the group's own member is the entry just before it.
func chainLeaves(chain []string, group, line string) bool {
	for i := 1; i < len(chain); i++ {
		if chain[i] == group && chain[i-1] == line {
			return true
		}
	}
	return false
}

type lineConn interface {
	chain() []string
	start() time.Time
	Close() error
}

func closeOnMovedLines(conns []lineConn, moves []lineMove) int {
	if len(moves) == 0 || len(conns) == 0 {
		return 0
	}
	// Small batches scan directly. For duplicate edges the latest cutoff wins, with zero covering all ages.
	var cutoffs map[[2]string]time.Time
	if len(moves) > 4 && len(conns) > 4 {
		cutoffs = make(map[[2]string]time.Time, len(moves))
		for _, move := range moves {
			key := [2]string{move.group, move.from}
			prior, ok := cutoffs[key]
			if !ok || (!prior.IsZero() && (move.before.IsZero() || move.before.After(prior))) {
				cutoffs[key] = move.before
			}
		}
	}
	closed := 0
	for _, conn := range conns {
		if leavesMovedLine(conn, moves, cutoffs) {
			_ = conn.Close()
			closed++
		}
	}
	return closed
}

func leavesMovedLine(conn lineConn, moves []lineMove, cutoffs map[[2]string]time.Time) bool {
	chain := conn.chain()
	if cutoffs == nil {
		for _, move := range moves {
			if chainLeaves(chain, move.group, move.from) && (move.before.IsZero() || conn.start().Before(move.before)) {
				return true
			}
		}
		return false
	}
	for i := 1; i < len(chain); i++ {
		if before, ok := cutoffs[[2]string{chain[i], chain[i-1]}]; ok && (before.IsZero() || conn.start().Before(before)) {
			return true
		}
	}
	return false
}

type trackerConn struct{ statistic.Tracker }

func (c trackerConn) chain() []string { return c.Info().Chain }

func (c trackerConn) start() time.Time { return c.Info().Start }

func trackedConns() []lineConn {
	var conns []lineConn
	statistic.DefaultManager.Range(func(c statistic.Tracker) bool {
		conns = append(conns, trackerConn{c})
		return true
	})
	return conns
}

// A group the watch follows: any fallback or url-test group.
type watchedGroup interface {
	Now() string
	Proxies() []constant.Proxy
	MarshalJSON() ([]byte, error)
}

func asWatchedGroup(proxy constant.Proxy) (watchedGroup, bool) {
	if group, ok := adapterAs[*outboundgroup.Fallback](proxy); ok {
		return group, true
	}
	if group, ok := adapterAs[*outboundgroup.URLTest](proxy); ok {
		return group, true
	}
	return nil, false
}

var (
	groupTestURLMu    sync.Mutex
	groupTestURLCache = map[any]string{}
)

// The test URL is the group's own; a line's health is kept per URL.
func groupTestURL(group watchedGroup) string {
	key := lineGraphKey(group)
	if key != nil {
		groupTestURLMu.Lock()
		url, ok := groupTestURLCache[key]
		groupTestURLMu.Unlock()
		if ok {
			return url
		}
	}
	data, err := group.MarshalJSON()
	if err != nil {
		return ""
	}
	var view struct {
		TestURL string `json:"testUrl"`
	}
	if json.Unmarshal(data, &view) != nil {
		return ""
	}
	if key != nil {
		groupTestURLMu.Lock()
		if len(groupTestURLCache) >= 64 {
			clear(groupTestURLCache)
		}
		groupTestURLCache[key] = view.TestURL
		groupTestURLMu.Unlock()
	}
	return view.TestURL
}

type lineGraphLoad struct {
	groups map[any]bool
	done   time.Time
}

func lineGraphKey(group any) any {
	switch g := group.(type) {
	case *outboundgroup.Fallback:
		return weak.Make(g)
	case *outboundgroup.URLTest:
		return weak.Make(g)
	}
	return nil
}

var (
	lineGraphMu    sync.Mutex
	lineGraphLoads []*lineGraphLoad
)

// mihomo stamps a connection as its dial ends and takes none mid-load: before the end is the old graph.
func beginLineGraphLoad(proxies map[string]constant.Proxy) func() {
	load := &lineGraphLoad{groups: map[any]bool{}}
	for _, proxy := range proxies {
		if group, ok := asWatchedGroup(proxy); ok {
			load.groups[lineGraphKey(group)] = true
		}
	}
	lineGraphMu.Lock()
	lineGraphLoads = append(lineGraphLoads, load)
	if len(lineGraphLoads) > 3 {
		lineGraphLoads = lineGraphLoads[len(lineGraphLoads)-3:]
	}
	lineGraphMu.Unlock()
	return func() {
		lineGraphMu.Lock()
		load.done = time.Now()
		lineGraphMu.Unlock()
	}
}

func lineGraphSince(id any) time.Time {
	key := lineGraphKey(id)
	if key == nil {
		return time.Time{}
	}
	lineGraphMu.Lock()
	defer lineGraphMu.Unlock()
	for i := len(lineGraphLoads) - 1; i >= 0; i-- {
		if load := lineGraphLoads[i]; load.groups[key] {
			if load.done.IsZero() {
				return time.Now()
			}
			return load.done
		}
	}
	return time.Time{}
}

func currentLineGroups() []lineGroup {
	selectMu.Lock()
	defer selectMu.Unlock()
	proxies := tunnel.AllProxies()
	var groups []lineGroup
	for name, proxy := range proxies {
		group, ok := asWatchedGroup(proxy)
		if !ok {
			continue
		}
		groups = append(groups, lineGroup{
			name:  name,
			id:    group,
			now:   group.Now(),
			since: lineGraphSince(group),
			alive: func(line string) bool {
				url := groupTestURL(group)
				for _, proxy := range group.Proxies() {
					if proxy.Name() == line {
						return proxy.AliveForTestUrl(url)
					}
				}
				return true
			},
		})
	}
	sort.Slice(groups, func(i, j int) bool { return groups[i].name < groups[j].name })
	return groups
}

var (
	lineWatchOnce  sync.Once
	lineWatchState = newLineWatch(lineWatchCooldown, time.Now)
)

// The watch runs for the life of the process, and on Android that process is
// the app: a panic on one tick must not take it down or end the watch.
func startLineWatch() {
	lineWatchOnce.Do(func() {
		go func() {
			ticker := time.NewTicker(lineWatchInterval)
			defer ticker.Stop()
			for range ticker.C {
				runLineCheck(func() { checkLineMoves(lineWatchState) })
				runLineCheck(func() { holdSmartServers(smartServerHolds) })
				runLineCheck(func() { runUDPStall(udpStallState) })
				runLineCheck(idleMemory.tick)
			}
		}()
	})
}

func runLineCheck(check func()) {
	defer func() {
		if r := recover(); r != nil {
			logError("panic in line watch: %v\n%s", r, stackTrace())
		}
	}()
	check()
}

func checkLineMoves(w *lineWatch) {
	if !isRunning.Load() || !vpsSmartEnabled.Load() {
		// The groups last seen hold the whole proxy graph of a config that
		// is gone or stopped, and are no baseline for the next one.
		w.observe(nil)
		return
	}
	groups := currentLineGroups()
	moves := w.observe(groups)
	if len(moves) == 0 {
		return
	}
	// Snapshot first so a reload after the identity check cannot add new connections to this batch.
	conns := trackedConns()
	moves = filterCurrentLineMoves(groups, moves)
	closed := closeOnMovedLines(conns, moves)
	for _, move := range moves {
		log.Infoln("[vps2vpn] %s moved from %s to %s", move.group, move.from, move.to)
	}
	if closed > 0 {
		log.Infoln("[vps2vpn] closed %d connections left on a line that went down", closed)
	}
}

// A move of a group a load replaced since keeps to the older connections (#302).
func filterCurrentLineMoves(groups []lineGroup, moves []lineMove) []lineMove {
	proxies := tunnel.AllProxies()
	unchanged := make(map[string]bool, len(groups))
	replaced := make(map[string]time.Time, len(groups))
	for _, group := range groups {
		current, ok := asWatchedGroup(proxies[group.name])
		unchanged[group.name] = ok && current == group.id
		if ok && !unchanged[group.name] {
			replaced[group.name] = lineGraphSince(current)
		}
	}
	kept := moves[:0]
	for _, move := range moves {
		if !unchanged[move.group] {
			since := replaced[move.group]
			if since.IsZero() {
				continue
			}
			if move.before.IsZero() || since.Before(move.before) {
				move.before = since
			}
		}
		kept = append(kept, move)
	}
	return kept
}
