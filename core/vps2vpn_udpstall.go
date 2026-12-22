package core

import (
	"context"
	"sort"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

// UDP cut off. A network can stop passing a QUIC connection mid-way (a NAT or
// firewall that drops a UDP flow after a while, a path whose MTU shrinks, #224)
// while a fresh connection still passes the delay and goodput checks, so the app
// hangs until quic-go's 30 s idle timeout, again and again. When a QUIC line in
// use sends and hears nothing for a few of its own measured delays, the line and
// the server's best TCP line are probed at once; silent QUIC beside a TCP line
// that answers holds the group on TCP (closing the stuck connections), for a time
// that doubles each time it recurs soon after. A hand pick ends a hold; a network
// change lets it go but keeps the backoff.
const (
	udpStallWaitDelays  = 4
	udpStallMinWait     = 2 * time.Second
	udpStallMaxWait     = 6 * time.Second
	udpStallProbeDelays = 4
	udpStallMinProbe    = 2 * time.Second
	udpStallMaxProbe    = 8 * time.Second
	udpStallProbeEvery  = 15 * time.Second
	udpStallHoldBase    = 5 * time.Minute
	udpStallHoldMax     = 2 * time.Hour
	// Cut off again within this long after a hold ended (or within the hold's
	// own length, if longer) doubles the next hold; later starts over.
	udpStallRecur = 30 * time.Minute
)

type stallConn struct {
	id       string
	line     string
	up, down int64
}

type stallConnSeen struct {
	up, down int64
}

type stallLine struct {
	waiting time.Time          // first send since the line last received; zero when answered
	probed  time.Time          // last confirming probe
	cancel  context.CancelFunc // a real reply also invalidates a queued probe
}

func (l *stallLine) stopProbe() {
	if l.cancel != nil {
		l.cancel()
		l.cancel = nil
	}
}

type stallSuspect struct {
	line string
	ctx  context.Context
}

type stallHold struct {
	id       any    // the group object the hold was set on
	on, from string // TCP line held, QUIC line left; on is "" when no hold
	until    time.Time
	length   time.Duration // of the last hold
	count    int           // holds in a row, each soon after the last
	released time.Time
}

type udpStall struct {
	mu      sync.Mutex
	clock   func() time.Time
	conns   map[string]stallConnSeen
	lines   map[string]*stallLine
	holds   map[string]*stallHold
	probing atomic.Bool
	network context.Context
	cancel  context.CancelFunc
}

func newUDPStall(clock func() time.Time) *udpStall {
	return &udpStall{
		clock: clock,
		conns: map[string]stallConnSeen{},
		lines: map[string]*stallLine{},
		holds: map[string]*stallHold{},
	}
}

func (s *udpStall) observe(ctx context.Context, conns []stallConn, wait func(line string) time.Duration) []stallSuspect {
	s.mu.Lock()
	defer s.mu.Unlock()
	if ctx.Err() != nil {
		return nil
	}
	now := s.clock()
	type delta struct{ up, down int64 }
	deltas := map[string]delta{}
	present := make(map[string]bool, len(conns))
	for _, c := range conns {
		present[c.id] = true
		last := s.conns[c.id] // a new connection: everything it moved is new
		d := deltas[c.line]
		d.up += max(c.up-last.up, 0)
		d.down += max(c.down-last.down, 0)
		deltas[c.line] = d
		s.conns[c.id] = stallConnSeen{up: c.up, down: c.down}
	}
	for id := range s.conns {
		if !present[id] {
			delete(s.conns, id)
		}
	}
	var suspect []stallSuspect
	for line, d := range deltas {
		st := s.lines[line]
		if st == nil {
			st = &stallLine{}
			s.lines[line] = st
		}
		switch {
		case d.down > 0:
			st.stopProbe()
			st.waiting = time.Time{}
		case d.up > 0 && st.waiting.IsZero():
			st.waiting = now
		}
		if s.probing.Load() || st.waiting.IsZero() || now.Sub(st.waiting) < wait(line) {
			continue
		}
		if !st.probed.IsZero() && now.Sub(st.probed) < udpStallProbeEvery {
			continue
		}
		// Watch this observation through the whole batch. Diagnostic replies and
		// holds can differ by group, but real traffic invalidates every group on the line.
		st.stopProbe()
		probe, cancel := context.WithCancel(ctx)
		st.cancel = cancel
		st.probed = now
		suspect = append(suspect, stallSuspect{line: line, ctx: probe})
	}
	for line, st := range s.lines {
		if _, ok := deltas[line]; !ok {
			st.stopProbe()
			delete(s.lines, line)
		}
	}
	sort.Slice(suspect, func(i, j int) bool { return suspect[i].line < suspect[j].line })
	return suspect
}

func (s *udpStall) answered(ctx context.Context, line string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if st := s.lines[line]; st != nil && ctx.Err() == nil {
		st.waiting = time.Time{}
	}
}

func (s *udpStall) hold(ctx context.Context, group string, id any, from, on string) time.Duration {
	s.mu.Lock()
	defer s.mu.Unlock()
	// Recheck under observe's lock, after the group and its members were validated.
	if ctx.Err() != nil {
		return 0
	}
	now := s.clock()
	h := s.holds[group]
	if h == nil {
		h = &stallHold{}
		s.holds[group] = h
	}
	recur := max(udpStallRecur, h.length)
	if h.count > 0 && !h.released.IsZero() && now.Sub(h.released) <= recur {
		h.count++
	} else {
		h.count = 1
	}
	length := udpStallHoldBase
	for i := 1; i < h.count && length < udpStallHoldMax; i++ {
		length *= 2
	}
	length = min(length, udpStallHoldMax)
	h.id, h.on, h.from = id, on, from
	h.until, h.length, h.released = now.Add(length), length, time.Time{}
	if st := s.lines[from]; st != nil {
		st.waiting = time.Time{}
	}
	return length
}

type stallGroupNow struct {
	id    any
	fixed string
	has   func(line string) bool // the line is in the group and answers
}

type stallAction struct {
	group string
	line  string // ForceSet this; "" lets the group pick again
}

// review ends holds that ran out or were overridden, and puts back one a config load dropped.
func (s *udpStall) review(look func(group string) (stallGroupNow, bool)) []stallAction {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.holds) == 0 {
		return nil
	}
	now := s.clock()
	var actions []stallAction
	for name, h := range s.holds {
		if h.on == "" {
			if !h.released.IsZero() && now.Sub(h.released) > max(udpStallRecur, h.length) {
				delete(s.holds, name)
			}
			continue
		}
		g, ok := look(name)
		switch {
		case !ok:
			h.on, h.from, h.released = "", "", now
		case g.id != h.id:
			if g.fixed == "" && now.Before(h.until) && g.has(h.on) {
				h.id = g.id
				actions = append(actions, stallAction{group: name, line: h.on})
			} else {
				h.on, h.from, h.released = "", "", now
			}
		case g.fixed != h.on: // picked by hand, or held by the throughput check
			h.on, h.from, h.released = "", "", now
		case !now.Before(h.until):
			actions = append(actions, stallAction{group: name})
			h.on, h.from, h.released = "", "", now
		}
	}
	sort.Slice(actions, func(i, j int) bool { return actions[i].group < actions[j].group })
	return actions
}

// One context covers the whole observation batch, including suspects still
// queued behind another line when the network changes.
func (s *udpStall) networkContext() context.Context {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.network == nil {
		s.network, s.cancel = context.WithCancel(context.Background())
	}
	return s.network
}

// A successful manual selection takes ownership even if Now did not change.
func (s *udpStall) forget(group string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.holds, group)
}

func (s *udpStall) reset() map[string]stallHold {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.cancel != nil {
		s.cancel()
		s.network, s.cancel = nil, nil
	}
	clear(s.conns)
	clear(s.lines)
	held := map[string]stallHold{}
	now := s.clock()
	for name, h := range s.holds {
		if h.on != "" {
			held[name] = *h
			h.id = nil
			h.on, h.from, h.released = "", "", now
		}
	}
	return held
}

func (s *udpStall) hasHolds() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.holds) != 0
}

func (s *udpStall) active() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.conns) > 0 || len(s.lines) > 0 || len(s.holds) > 0
}

// The upper bound when the delay is unknown (0, or 0xffff for a line that failed).
func stallBound(delay uint16, n int, lo, hi time.Duration) time.Duration {
	if delay == 0 || delay == 0xffff {
		return hi
	}
	return min(max(time.Duration(n)*time.Duration(delay)*time.Millisecond, lo), hi)
}

var udpStallState = newUDPStall(time.Now)

func quicConns(proxies map[string]constant.Proxy) []stallConn {
	var conns []stallConn
	quic := map[string]bool{}
	statistic.DefaultManager.Range(func(t statistic.Tracker) bool {
		info := t.Info()
		if len(info.Chain) == 0 {
			return true
		}
		line := info.Chain[0]
		is, seen := quic[line]
		if !seen {
			p := proxies[line]
			is = p != nil && isQUICLine(p)
			quic[line] = is
		}
		if is {
			conns = append(conns, stallConn{id: info.UUID.String(), line: line,
				up: info.UploadTotal.Load(), down: info.DownloadTotal.Load()})
		}
		return true
	})
	return conns
}

func runUDPStall(s *udpStall) {
	if !isRunning.Load() || !vpsSmartEnabled.Load() {
		return
	}
	reviewUDPStallHolds(s)
	ctx := s.networkContext()
	proxies := tunnel.AllProxies()
	conns := quicConns(proxies)
	if len(conns) == 0 && !s.active() {
		return
	}
	suspect := s.observe(ctx, conns, func(line string) time.Duration {
		return udpStallWaitFor(proxies, line)
	})
	if len(suspect) == 0 || !s.probing.CompareAndSwap(false, true) {
		return
	}
	safeGo("udp stall check", func() {
		defer s.probing.Store(false)
		for _, candidate := range suspect {
			if candidate.ctx.Err() == nil {
				confirmUDPStall(candidate.ctx, s, candidate.line)
			}
		}
	})
}

func udpStallWaitFor(proxies map[string]constant.Proxy, line string) time.Duration {
	p := proxies[line]
	if p == nil {
		return udpStallMaxWait
	}
	return stallBound(p.LastDelayForTestUrl(vpsProbeURL), udpStallWaitDelays, udpStallMinWait, udpStallMaxWait)
}

func reviewUDPStallHolds(s *udpStall) {
	if !s.hasHolds() {
		return
	}
	configMu.Lock()
	defer configMu.Unlock()
	selectMu.Lock()
	defer selectMu.Unlock()
	proxies := tunnel.AllProxies()
	actions := s.review(func(name string) (stallGroupNow, bool) {
		group, _ := asUDPGroup(proxies[name])
		if group == nil {
			return stallGroupNow{}, false
		}
		url := groupTestURL(group)
		return stallGroupNow{id: group, fixed: groupFixed(group), has: func(line string) bool {
			p := lineIn(group, line)
			return p != nil && p.AliveForTestUrl(url)
		}}, true
	})
	for _, a := range actions {
		group, _ := asUDPGroup(proxies[a.group])
		if group == nil {
			continue
		}
		group.ForceSet(a.line)
		if a.line == "" {
			log.Infoln("[vps2vpn] %s: hold on TCP ended, trying every line again", a.group)
		} else {
			log.Infoln("[vps2vpn] %s: holding %s again after a reload", a.group, a.line)
		}
	}
	if len(actions) != 0 {
		refreshRouteLocked(routeUnchanged)
	}
}

type stallProbe struct {
	proxy constant.Proxy
	url   string
}

// A name can refer to different provider members, and each group can have its
// own health URL. Only an identical member and target can share a result.
func confirmUDPStall(ctx context.Context, s *udpStall, line string) {
	views, groups := currentUDPGroupsWithBytes(nil)
	answers := map[stallProbe]bool{}
	probe := func(p constant.Proxy, url string) bool {
		key := stallProbe{p, url}
		if ok, seen := answers[key]; seen {
			return ok
		}
		timeout := stallBound(p.LastDelayForTestUrl(url), udpStallProbeDelays, udpStallMinProbe, udpStallMaxProbe)
		timed, cancel := context.WithTimeout(ctx, timeout)
		defer cancel()
		_, _, err := diagnosticProbe(timed, p, url)
		answers[key] = err == nil
		return err == nil
	}
	for _, v := range views {
		if ctx.Err() != nil || !isRunning.Load() || !vpsSmartEnabled.Load() {
			return
		}
		if !v.udpNow || v.now != line || v.fixed != "" || v.bestTCP == "" {
			continue
		}
		group := groups[v.name]
		quic, tcp := lineIn(group, line), lineIn(group, v.bestTCP)
		if quic == nil || tcp == nil || !isQUICLine(quic) || !isTCPLine(tcp) {
			continue
		}
		url := groupTestURL(group)
		if url == "" {
			url = vpsProbeURL
		}
		if probe(quic, url) {
			s.answered(ctx, line)
			continue
		}
		if ctx.Err() != nil || !probe(tcp, url) {
			continue
		}
		if conns, moved := s.applyStall(ctx, v, quic, tcp); moved {
			move := lineMove{group: v.name, from: line, to: v.bestTCP}
			if closed := closeOnMovedLines(conns, []lineMove{move}); closed > 0 {
				log.Infoln("[vps2vpn] closed %d connections left on %s", closed, line)
			}
		}
	}
}

// Never hold either lock across a probe or a connection close. Snapshot the
// old connections before another selection or reload can put new ones there.
func (s *udpStall) applyStall(ctx context.Context, v udpGroupView, quic, tcp constant.Proxy) ([]lineConn, bool) {
	configMu.Lock()
	defer configMu.Unlock()
	selectMu.Lock()
	defer selectMu.Unlock()
	if ctx.Err() != nil || !isRunning.Load() || !vpsSmartEnabled.Load() {
		return nil, false
	}
	group, _ := asUDPGroup(tunnel.AllProxies()[v.name])
	if group == nil || group != v.id || group.Now() != v.now || groupFixed(group) != "" ||
		lineIn(group, v.now) != quic || lineIn(group, v.bestTCP) != tcp || !tcp.AliveForTestUrl(groupTestURL(group)) {
		return nil, false
	}
	length := s.hold(ctx, v.name, group, v.now, v.bestTCP)
	if length == 0 {
		return nil, false
	}
	group.ForceSet(v.bestTCP)
	refreshRouteLocked(routeUnchanged)
	log.Infoln("[vps2vpn] %s: %s went silent while %s answers (UDP cut off), holding %s for %s", v.name, v.now, v.bestTCP, v.bestTCP, length)
	return trackedConns(), true
}

func (s *udpStall) releaseHolds() {
	selectMu.Lock()
	defer selectMu.Unlock()
	held := s.reset()
	if len(held) == 0 {
		return
	}
	proxies := tunnel.AllProxies()
	for name, h := range held {
		if group, _ := asUDPGroup(proxies[name]); group != nil && group == h.id && groupFixed(group) == h.on {
			group.ForceSet("")
		}
	}
	refreshRouteLocked(routeUnchanged)
}
