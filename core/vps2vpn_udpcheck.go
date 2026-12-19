package core

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"slices"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/component/ca"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

// UDP throttling check (#173). Where a carrier rate-limits UDP, the QUIC
// lines (Hysteria 2, TUIC) still answer the smart line's small health check
// in one round trip, so the per-server group keeps them while they carry a
// few Mbit/s and the server's Reality line would carry hundreds (lab,
// 2026-12-03: HY2 0.2-14 Mbit/s vs Reality ~950 under a UDP policer; the
// group never moved). A delay check cannot see this, and Reality's check is
// always ~3 round trips, so a delay-only group never picks it.
//
// So while a server group is on a QUIC line and actually carrying traffic,
// the core now and then measures what that line and the group's best TCP line
// really deliver (one bulk download each, a few MB). If the QUIC line gives
// less than a quarter of the TCP line, twice in a row, the group is held on
// the TCP line and the connections left on the QUIC line are closed so they
// reopen there. Later checks let it go again once the QUIC line gives at least
// half: the bar is relative, measured on this network now, not a fixed speed.
// An idle client measures nothing; a network change clears the hold.
const (
	udpCheckTick     = 30 * time.Second
	udpConfirmWindow = 2 * udpCheckTick
	// Traffic through a group within the last tick that counts as "in use".
	udpCheckActiveBytes = 1 << 20
	// How long a verdict holds before an in-use group is measured again.
	udpCheckEvery = 30 * time.Minute
	// One comparison, a confirmation and one restart if the pair changes.
	udpCheckBudget = 3
	// One bulk download: stop at this size or time, whichever comes first.
	udpCheckBytes   = 4_000_000
	udpCheckTimeout = 8 * time.Second
	// Too little data after the first byte says nothing about goodput.
	udpCheckMinBytes = 256 << 10
	// Hold the TCP line when QUIC gives less than 1/throttledRatio of it;
	// let go when QUIC is back to 1/recoveredRatio or better.
	udpThrottledRatio = 4
	udpRecoveredRatio = 2
)

const defaultUDPCheckURL = "https://speed.cloudflare.com/__down?bytes=%d"

var (
	udpCheckURL          = defaultUDPCheckURL
	udpCheckFallbackURLs = []string{
		"https://proof.ovh.net/files/100Mb.dat",
		"https://ash-speed.hetzner.com/100MB.bin",
		"https://fsn1-speed.hetzner.com/100MB.bin",
	}
)

type udpVerdict int

const (
	udpKeep udpVerdict = iota
	udpThrottled
	udpRecovered
	udpPairRemoved
)

// udpJudge compares two goodputs (bytes/s). udpOK false means the QUIC line's
// download failed outright, which counts as nothing delivered. A TCP line that
// failed or delivered too little to measure proves nothing either way.
func udpJudge(udp float64, udpOK bool, tcp float64, tcpOK bool) udpVerdict {
	if !tcpOK || tcp <= 0 {
		return udpKeep
	}
	if !udpOK {
		udp = 0
	}
	switch {
	case udp*udpThrottledRatio < tcp:
		return udpThrottled
	case udp*udpRecoveredRatio >= tcp:
		return udpRecovered
	}
	return udpKeep
}

// udpGroupState is what the check knows about one server group of the
// current config.
type udpGroupState struct {
	id              any       // the group object; a config load makes new ones
	lastBytes       int64     // download total of its live connections last tick
	checked         time.Time // last measurement
	windowStart     time.Time
	probes          int
	pendingUDP      string
	pendingTCP      string
	pendingVersions []uint32
	pendingTarget   string
	cancel          context.CancelFunc
	heldOn          string // TCP line the check holds the group on
	heldFrom        string // QUIC line it held the group off
}

type udpCheck struct {
	mu      sync.Mutex
	clock   func() time.Time
	groups  map[string]*udpGroupState
	running atomic.Bool
}

func newUDPCheck(clock func() time.Time) *udpCheck {
	return &udpCheck{clock: clock, groups: map[string]*udpGroupState{}}
}

// udpCandidate is a server group the check may measure now.
type udpCandidate struct {
	// Replacing the state invalidates in-flight checks even when the group survives.
	state     *udpGroupState
	versions  []uint32
	group     string
	udpLine   string
	tcpLine   string
	target    string
	confirm   bool // a second, confirming measurement
	releasing bool // the group is held; measure whether to let go
}

type udpGroupView struct {
	versions []uint32
	name     string
	id       any
	now      string
	fixed    string
	udpNow   bool
	bestTCP  string // alive TCP line with the lowest delay, "" if none
	bytes    int64  // download total of its live connections
}

// plan updates the per-group state from this tick's view and answers at most
// one group to measure.
func (c *udpCheck) plan(views []udpGroupView) *udpCandidate {
	pick, removed := c.planGroups(views)
	for _, cand := range removed {
		c.apply(cand, cand.state.id.(udpGroup), udpPairRemoved)
	}
	return pick
}

func (c *udpCheck) planGroups(views []udpGroupView) (*udpCandidate, []*udpCandidate) {
	c.mu.Lock()
	defer c.mu.Unlock()
	now := c.clock()
	present := map[string]bool{}
	var pick *udpCandidate
	var removed []*udpCandidate
	for _, v := range views {
		present[v.name] = true
		st, ok := c.groups[v.name]
		if !ok || st.id != v.id {
			st.stopProbe()
			st = &udpGroupState{id: v.id, lastBytes: v.bytes}
			c.groups[v.name] = st
			continue
		}
		delta := v.bytes - st.lastBytes
		st.lastBytes = v.bytes
		if delta < udpCheckActiveBytes || pick != nil {
			continue
		}
		due := st.checked.IsZero() || now.Sub(st.checked) >= udpCheckEvery || st.pendingUDP != ""
		if !due || (st.probes >= udpCheckBudget && now.Sub(st.windowStart) < udpCheckEvery) {
			continue
		}
		switch {
		case st.heldOn != "":
			if v.fixed != st.heldOn {
				// Someone else changed the group: the hold is no longer ours.
				st.heldOn, st.heldFrom = "", ""
				continue
			}
			cand := &udpCandidate{state: st, versions: v.versions, group: v.name, udpLine: st.heldFrom, tcpLine: st.heldOn, releasing: true}
			if group, ok := v.id.(udpGroup); ok {
				udp, tcp := lineIn(group, st.heldFrom), lineIn(group, st.heldOn)
				if udp == nil || !isQUICLine(udp) || tcp == nil || !isTCPLine(tcp) {
					removed = append(removed, cand)
					continue
				}
			}
			pick = cand
		case v.fixed != "":
			// A line picked by hand (or by the app) stays.
		case v.udpNow && v.bestTCP != "":
			confirm := st.fresh(now) && st.pendingUDP == v.now && st.pendingTCP == v.bestTCP && slices.Equal(st.pendingVersions, v.versions)
			pick = &udpCandidate{state: st, versions: v.versions, group: v.name, udpLine: v.now, tcpLine: v.bestTCP, confirm: confirm}
		}
	}
	for name := range c.groups {
		if !present[name] {
			c.groups[name].stopProbe()
			delete(c.groups, name)
		}
	}
	return pick, removed
}

func (st *udpGroupState) fresh(now time.Time) bool {
	// Include device sleep even on systems whose monotonic clock stops.
	age := now.Round(0).Sub(st.checked.Round(0))
	return age >= 0 && age <= udpConfirmWindow
}

func (st *udpGroupState) stopProbe() {
	if st != nil && st.cancel != nil {
		st.cancel()
	}
}

func (c *udpCheck) beginProbe(cand *udpCandidate) (context.Context, context.CancelFunc) {
	c.mu.Lock()
	defer c.mu.Unlock()
	ctx, cancel := context.WithCancel(context.Background())
	if c.groups[cand.group] != cand.state {
		cancel()
	} else {
		st := cand.state
		now := c.clock()
		if st.probes == 0 || now.Sub(st.windowStart) >= udpCheckEvery {
			st.windowStart, st.probes = now, 0
		}
		st.probes++
		st.cancel = cancel
	}
	return ctx, cancel
}

// record applies a measurement and answers what to do with the group:
// hold it on the TCP line (hold true), let it go (release true), or nothing.
func (c *udpCheck) record(cand *udpCandidate, id any, verdict udpVerdict) (hold, release bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	st, ok := c.groups[cand.group]
	if !ok || st.id != id || st != cand.state {
		return false, false
	}
	now := c.clock()
	fresh := st.fresh(now)
	st.checked = now
	if cand.releasing {
		if verdict == udpRecovered || verdict == udpPairRemoved {
			st.heldOn, st.heldFrom = "", ""
			return false, true
		}
		return false, false
	}
	confirmed := cand.confirm && st.pendingUDP == cand.udpLine && st.pendingTCP == cand.tcpLine
	sameTarget := st.pendingTarget == cand.target
	st.pendingUDP, st.pendingTCP, st.pendingVersions, st.pendingTarget = "", "", nil, ""
	if verdict != udpThrottled || (confirmed && (!sameTarget || !fresh)) {
		return false, false
	}
	if !confirmed {
		st.pendingUDP, st.pendingTCP, st.pendingVersions, st.pendingTarget = cand.udpLine, cand.tcpLine, cand.versions, cand.target
		return false, false
	}
	st.heldOn, st.heldFrom = cand.tcpLine, cand.udpLine
	return true, false
}

// reset forgets every verdict: a new network is measured afresh. It answers
// the groups that were held, to be let go.
func (c *udpCheck) reset() map[string]*udpGroupState {
	c.mu.Lock()
	defer c.mu.Unlock()
	held := map[string]*udpGroupState{}
	for name, st := range c.groups {
		st.stopProbe()
		if st.heldOn != "" {
			held[name] = st
		}
		c.groups[name] = &udpGroupState{id: st.id, lastBytes: st.lastBytes}
	}
	return held
}

func (c *udpCheck) forget(group string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.groups[group].stopProbe()
	delete(c.groups, group)
}

func isQUICLine(p constant.Proxy) bool {
	switch p.Type() {
	case constant.Hysteria2, constant.Hysteria, constant.Tuic:
		return true
	}
	return false
}

func isTCPLine(p constant.Proxy) bool {
	if isQUICLine(p) || isProxyGroupType(p.Type()) {
		return false
	}
	switch p.Type() {
	case constant.Direct, constant.Reject, constant.RejectDrop, constant.Pass, constant.Compatible, constant.Dns:
		return false
	}
	return true
}

type udpGroup interface {
	providerGroup
	watchedGroup
	ForceSet(name string)
}

func udpProviderVersions(group udpGroup) []uint32 {
	providers := group.Providers()
	versions := make([]uint32, len(providers))
	for i, p := range providers {
		versions[i] = p.Version()
	}
	return versions
}

func asUDPGroup(proxy constant.Proxy) (group udpGroup, fallback bool) {
	if g, ok := adapterAs[*outboundgroup.URLTest](proxy); ok {
		return g, false
	}
	if g, ok := adapterAs[*outboundgroup.Fallback](proxy); ok {
		return g, true
	}
	return nil, false
}

var fixedFieldPrefix = []byte(`"fixed":"`)

func groupFixed(group watchedGroup) string {
	data, err := group.MarshalJSON()
	if err != nil {
		return ""
	}
	idx := bytes.Index(data, fixedFieldPrefix)
	if idx < 0 {
		return ""
	}
	rest := data[idx+len(fixedFieldPrefix):]
	if len(rest) == 0 || rest[0] == '"' {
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

func lineHost(p constant.Proxy) string {
	host, _, err := net.SplitHostPort(p.Addr())
	if err != nil {
		host = p.Addr()
	}
	return strings.TrimRight(strings.ToLower(strings.TrimSpace(host)), ".")
}

// currentUDPGroups: url-tests and fallbacks (Hysteria 2 first, held only on
// a TCP line of the same server) over a QUIC line and a TCP line.
func collectUDPBytes() map[string]int64 {
	var bytes map[string]int64
	statistic.DefaultManager.Range(func(t statistic.Tracker) bool {
		info := t.Info()
		if bytes == nil {
			bytes = map[string]int64{}
		}
		dl := info.DownloadTotal.Load()
		for _, name := range info.Chain {
			bytes[name] += dl
		}
		return true
	})
	return bytes
}

func currentUDPGroups() ([]udpGroupView, map[string]udpGroup) {
	return currentUDPGroupsWithBytes(collectUDPBytes())
}

func currentUDPGroupsWithBytes(bytes map[string]int64) ([]udpGroupView, map[string]udpGroup) {
	proxies := tunnel.AllProxies()
	var views []udpGroupView
	groups := map[string]udpGroup{}
	for name, proxy := range proxies {
		group, fallback := asUDPGroup(proxy)
		if group == nil {
			continue
		}
		versions := udpProviderVersions(group)
		url := groupTestURL(group)
		hasUDP, now := false, group.Now()
		view := udpGroupView{versions: versions, name: name, id: group, now: now, bytes: bytes[name]}
		members := group.Proxies()
		current := uniqueUDPLine(members, now)
		view.udpNow = current != nil && isQUICLine(current)
		nowHost := ""
		if fallback && current != nil {
			nowHost = lineHost(current)
		}
		bestDelay := uint16(0)
		for _, p := range members {
			switch {
			case isQUICLine(p):
				hasUDP = true
			case isTCPLine(p):
				if !p.AliveForTestUrl(url) || fallback && !vpsMayShareServer(nowHost, lineHost(p)) {
					continue
				}
				if d := p.LastDelayForTestUrl(url); view.bestTCP == "" || d < bestDelay {
					view.bestTCP, bestDelay = p.Name(), d
				}
			}
		}
		if view.bestTCP != "" && uniqueUDPLine(members, view.bestTCP) == nil {
			view.bestTCP = ""
		}
		view.fixed = groupFixed(group)
		if view.fixed == "" && (!hasUDP || view.bestTCP == "") {
			continue
		}
		views = append(views, view)
		groups[name] = group
	}
	sort.Slice(views, func(i, j int) bool { return views[i].name < views[j].name })
	return views, groups
}

func (c *udpCheck) idle() {
	c.mu.Lock()
	defer c.mu.Unlock()
	if len(c.groups) == 0 {
		return
	}
	proxies := tunnel.AllProxies()
	for name, st := range c.groups {
		if group, _ := asUDPGroup(proxies[name]); group != st.id {
			st.stopProbe()
			delete(c.groups, name)
			continue
		}
		st.lastBytes = 0
	}
}

func udpProbeURLs() []string {
	primary := udpCheckURL
	if strings.Contains(primary, "%d") {
		primary = fmt.Sprintf(primary, udpCheckBytes)
	}
	if udpCheckURL != defaultUDPCheckURL || len(udpCheckFallbackURLs) == 0 {
		return []string{primary}
	}
	urls := make([]string, 0, 1+len(udpCheckFallbackURLs))
	urls = append(urls, primary)
	urls = append(urls, udpCheckFallbackURLs...)
	return urls
}

type udpSample struct {
	source string
	target string // Empty when the test service gave no usable measurement.
	rate   float64
	err    error
}

func compareGoodput(udp, tcp udpSample) udpVerdict {
	if udp.target == "" || udp.target != tcp.target {
		return udpKeep
	}
	return udpJudge(udp.rate, udp.err == nil, tcp.rate, tcp.err == nil)
}

func measurePair(ctx context.Context, udpLine, tcpLine constant.Proxy) (udpSample, udpSample) {
	udp := goodput(ctx, udpLine, udpProbeURLs())
	if udp.target == "" || ctx.Err() != nil {
		return udp, udpSample{}
	}
	return udp, goodput(ctx, tcpLine, []string{udp.source})
}

func goodput(ctx context.Context, line constant.Proxy, urls []string) udpSample {
	tlsConfig, err := ca.GetTLSConfig(ca.Option{})
	if err != nil {
		return udpSample{err: err}
	}
	ctx, cancel := context.WithTimeout(ctx, udpCheckTimeout)
	defer cancel()
	transport := &http.Transport{
		// The transport detaches dial cancellation. This probe owns the whole transport.
		DialContext: func(_ context.Context, _ string, address string) (net.Conn, error) {
			metadata, err := probeMetadata(address)
			if err != nil {
				return nil, err
			}
			return line.DialContext(ctx, metadata)
		},
		TLSClientConfig:    tlsConfig,
		DisableKeepAlives:  true,
		DisableCompression: true,
	}
	defer transport.CloseIdleConnections()
	return probeGoodput(ctx, &http.Client{Transport: transport}, urls)
}

func probeGoodput(ctx context.Context, client *http.Client, urls []string) udpSample {
	buf := make([]byte, 128<<10)
	var sample udpSample
	for _, targetURL := range urls {
		if ctx.Err() != nil {
			return udpSample{err: ctx.Err()}
		}
		var retryable bool
		sample, retryable = goodputFromURL(ctx, client, targetURL, buf)
		sample.source = targetURL
		if !retryable {
			break
		}
	}
	return sample
}

type goodputTransport struct {
	http.RoundTripper
	failedTarget string
}

func (t *goodputTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	resp, err := t.RoundTripper.RoundTrip(req)
	if err != nil {
		t.failedTarget = req.URL.String()
	}
	return resp, err
}

func goodputFromURL(ctx context.Context, client *http.Client, targetURL string, buf []byte) (udpSample, bool) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, targetURL, nil)
	if err != nil {
		return udpSample{err: err}, false
	}
	transport := &goodputTransport{RoundTripper: client.Transport}
	if transport.RoundTripper == nil {
		transport.RoundTripper = http.DefaultTransport
	}
	probe := *client
	probe.Transport = transport
	response, err := probe.Do(request)
	if err != nil {
		if response != nil || errors.Is(err, context.Canceled) {
			return udpSample{err: err}, false
		}
		return udpSample{target: transport.failedTarget, err: err}, false
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		retry := response.StatusCode == http.StatusForbidden || response.StatusCode == http.StatusTooManyRequests || response.StatusCode >= 500
		return udpSample{err: fmt.Errorf("status %d", response.StatusCode)}, retry
	}
	targetURL = response.Request.URL.String()
	var first time.Time
	var got int64
	body := io.LimitReader(response.Body, udpCheckBytes)
	for {
		n, readErr := body.Read(buf)
		if n > 0 {
			if first.IsZero() {
				first = time.Now()
			} else {
				got += int64(n)
			}
		}
		if readErr == nil {
			continue
		}
		if errors.Is(readErr, context.Canceled) || errors.Is(readErr, io.ErrUnexpectedEOF) {
			return udpSample{err: readErr}, false
		}
		if readErr != io.EOF && !errors.Is(readErr, context.DeadlineExceeded) {
			return udpSample{target: targetURL, err: readErr}, false
		}
		if got < udpCheckMinBytes {
			if readErr == io.EOF {
				return udpSample{err: errors.New("short speed test response")}, false
			}
			return udpSample{target: targetURL, err: readErr}, false
		}
		elapsed := time.Since(first).Seconds()
		if elapsed <= 0 {
			return udpSample{err: errors.New("speed test interval too short")}, false
		}
		return udpSample{target: targetURL, rate: float64(got) / elapsed}, false
	}
}

func lineIn(group watchedGroup, name string) constant.Proxy {
	return uniqueUDPLine(group.Proxies(), name)
}

// ForceSet and connection chains identify a member only by name.
func uniqueUDPLine(members []constant.Proxy, name string) constant.Proxy {
	var match constant.Proxy
	for _, p := range members {
		if p.Name() == name {
			if match != nil {
				return nil
			}
			match = p
		}
	}
	return match
}

var udpCheckState = newUDPCheck(time.Now)

func runUDPCheck(c *udpCheck) {
	if !isRunning.Load() || !vpsSmartEnabled.Load() {
		return
	}
	bytes := collectUDPBytes()
	if len(bytes) == 0 {
		c.idle()
		return
	}
	views, groups := currentUDPGroupsWithBytes(bytes)
	cand := c.plan(views)
	if cand == nil || !c.running.CompareAndSwap(false, true) {
		return
	}
	group := groups[cand.group]
	safeGo("udp check "+cand.group, func() {
		defer c.running.Store(false)
		udpLine, tcpLine := lineIn(group, cand.udpLine), lineIn(group, cand.tcpLine)
		if udpLine == nil || tcpLine == nil {
			return
		}
		ctx, cancel := c.beginProbe(cand)
		defer cancel()
		udp, tcp := measurePair(ctx, udpLine, tcpLine)
		if ctx.Err() != nil {
			return
		}
		cand.target = udp.target
		verdict := compareGoodput(udp, tcp)
		if udp.target == "" {
			log.Infoln("[vps2vpn] %s: no comparable sample on %s (%v), skipped TCP check", cand.group, cand.udpLine, udp.err)
		} else {
			log.Infoln("[vps2vpn] %s: %s %.1f Mbit/s (%v), %s %.1f Mbit/s (%v)", cand.group,
				cand.udpLine, udp.rate*8/1e6, udp.err, cand.tcpLine, tcp.rate*8/1e6, tcp.err)
		}
		if conns, held := c.apply(cand, group, verdict); held {
			closed := closeOnMovedLines(conns, []lineMove{{group: cand.group, from: cand.udpLine, to: cand.tcpLine}})
			log.Infoln("[vps2vpn] %s: UDP looks throttled, holding %s (closed %d connections on %s)",
				cand.group, cand.tcpLine, closed, cand.udpLine)
		}
	})
}

// Serialize the final ownership check and selection with reloads and manual picks.
func (c *udpCheck) apply(cand *udpCandidate, group udpGroup, verdict udpVerdict) ([]lineConn, bool) {
	configMu.Lock()
	defer configMu.Unlock()
	selectMu.Lock()
	defer selectMu.Unlock()
	current, _ := asUDPGroup(tunnel.AllProxies()[cand.group])
	if current != group || !isRunning.Load() || !vpsSmartEnabled.Load() {
		return nil, false
	}
	fixed := groupFixed(group)
	if cand.releasing {
		if fixed != cand.tcpLine {
			return nil, false
		}
	} else if fixed != "" || group.Now() != cand.udpLine || lineIn(group, cand.udpLine) == nil {
		return nil, false
	} else if tcp := lineIn(group, cand.tcpLine); tcp == nil || !tcp.AliveForTestUrl(groupTestURL(group)) {
		return nil, false
	}
	if !slices.Equal(cand.versions, udpProviderVersions(group)) {
		return nil, false
	}
	hold, release := c.record(cand, group, verdict)
	switch {
	case hold:
		group.ForceSet(cand.tcpLine)
		refreshRouteLocked(routeUnchanged)
		return trackedConns(), true
	case release:
		group.ForceSet("")
		refreshRouteLocked(routeUnchanged)
		log.Infoln("[vps2vpn] %s: released temporary hold on %s, back to automatic", cand.group, cand.tcpLine)
	}
	return nil, false
}

func udpCheckNetworkChanged() {
	configMu.Lock()
	defer configMu.Unlock()
	udpCheckState.releaseHolds()
}

// The lifecycle and options paths already own configMu. Release before forgetting ownership.
func stopUDPChecks() {
	udpStallState.releaseHolds()
	udpCheckState.releaseHolds()
	udpCheckState.plan(nil)
}

func (c *udpCheck) releaseHolds() {
	selectMu.Lock()
	defer selectMu.Unlock()
	held := c.reset()
	if len(held) == 0 {
		return
	}
	proxies := tunnel.AllProxies()
	for name, st := range held {
		if group, _ := asUDPGroup(proxies[name]); group != nil && group == st.id && groupFixed(group) == st.heldOn {
			group.ForceSet("")
		}
	}
	refreshRouteLocked(routeUnchanged)
}

var udpCheckOnce sync.Once

func startUDPCheck() {
	udpCheckOnce.Do(func() {
		go func() {
			ticker := time.NewTicker(udpCheckTick)
			defer ticker.Stop()
			for range ticker.C {
				runLineCheck(func() { runUDPCheck(udpCheckState) })
			}
		}()
	})
}
