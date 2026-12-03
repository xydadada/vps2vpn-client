package core

import (
	"context"
	"slices"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

const (
	delayTestConcurrency    = 50
	defaultTestURL          = "https://www.gstatic.com/generate_204"
	defaultDelayTestTimeout = 5 * time.Second
)

var (
	delayTestSlots = make(slots, delayTestConcurrency)

	testURL                 atomic.Pointer[string]
	missingDelayTestProxyAt atomic.Int64
)

func setTestURL(url string) {
	if url == "" {
		return
	}
	previous := currentTestURL()
	testURL.Store(&url)
	if url != previous {
		constant.DefaultTestURL = url
	}
}

func currentTestURL() string {
	if url := testURL.Load(); url != nil && *url != "" {
		return *url
	}
	return defaultTestURL
}

const (
	delayTimedOut int32 = -1
	delayFailed   int32 = -2
)

func delayValue(delay uint16, timedOut bool) int32 {
	switch {
	case delay > 0:
		return int32(delay)
	case timedOut:
		return delayTimedOut
	default:
		return delayFailed
	}
}

// A name the tunnel does not know is what an apply that fell back to the
// default config looks like: every node of the profile fails its test. Say so
// once a second, not once per node, so the log names the real failure.
func reportMissingDelayTestProxy(name string) {
	now := time.Now().UnixNano()
	last := missingDelayTestProxyAt.Load()
	if last != 0 && now-last < int64(time.Second) {
		return
	}
	if !missingDelayTestProxyAt.CompareAndSwap(last, now) {
		return
	}
	logError("delay test: %q is not part of the applied config", name)
}

// A nil answer means the test never got a slot, which says nothing about the proxy.
func handleTestDelay(params *TestDelayParams) *Delay {
	url := params.TestUrl
	if url == "" {
		url = currentTestURL()
	}
	result := &Delay{Name: params.ProxyName, Url: url, Value: delayFailed}

	proxy := lookupProxy(params.ProxyName)
	if proxy == nil {
		reportMissingDelayTestProxy(params.ProxyName)
		return result
	}
	if value, ok := recentDelay(proxy, url, params.MaxAge); ok {
		result.Value = value
		return result
	}

	timeout, configured := configuredTestTimeout(proxy.Name(), url)
	if !configured {
		timeout = timeoutFromMillis(params.Timeout, defaultDelayTestTimeout)
	}
	if !delayTestSlots.acquireWithin(context.Background(), timeout) {
		return nil
	}
	defer delayTestSlots.release()

	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	delay, err := proxy.URLTest(ctx, url, configuredExpectedStatus(proxy.Name(), url))
	if err != nil {
		delay = 0
	}
	result.Value = delayValue(delay, ctx.Err() != nil)
	return result
}

// recentDelay is the newest check of proxy against url, when it is younger
// than maxAgeMillis. Group health checks and earlier manual tests both leave
// such a record, so a caller that only needs a fresh-enough answer does not
// open another connection through the user's line.
func recentDelay(proxy constant.Proxy, url string, maxAgeMillis int64) (int32, bool) {
	if maxAgeMillis <= 0 {
		return 0, false
	}
	history := proxy.ExtraDelayHistories()[url].History
	if len(history) == 0 {
		return 0, false
	}
	last := history[len(history)-1]
	age := time.Since(last.Time)
	if age < 0 || age > time.Duration(maxAgeMillis)*time.Millisecond {
		return 0, false
	}
	if last.Delay > 0 {
		return int32(last.Delay), true
	}
	return delayFailed, true
}

type testTimeoutProvider interface {
	TestTimeout(url string) (time.Duration, bool)
}

// The longest stands, so no scheduled check passes a node the manual test fails.
func configuredTestTimeout(name, url string) (time.Duration, bool) {
	var longest time.Duration
	for _, pd := range tunnel.ProvidersSnapshot() {
		timed, ok := pd.(testTimeoutProvider)
		if !ok {
			continue
		}
		timeout, ok := timed.TestTimeout(url)
		if !ok || timeout <= longest {
			continue
		}
		if slices.ContainsFunc(pd.Proxies(), func(p constant.Proxy) bool { return p.Name() == name }) {
			longest = timeout
		}
	}
	return longest, longest > 0
}

type expectedStatusProvider interface {
	ExpectedStatus(url string) (utils.IntRanges[uint16], bool)
}

// URLTest records whether the proxy is alive for url, and fallback and url-test
// groups pick by that record. A manual test of a url a health check also tests
// must hold the answer to that check's expected-status, or a status the check
// rejects marks the proxy alive until the next check. Checks that disagree
// leave any status accepted: no single answer would be right for all of them.
func configuredExpectedStatus(name, url string) utils.IntRanges[uint16] {
	var found utils.IntRanges[uint16]
	seen := false
	for _, pd := range tunnel.ProvidersSnapshot() {
		checked, ok := pd.(expectedStatusProvider)
		if !ok {
			continue
		}
		status, ok := checked.ExpectedStatus(url)
		if !ok || !slices.ContainsFunc(pd.Proxies(), func(p constant.Proxy) bool { return p.Name() == name }) {
			continue
		}
		if seen && status.String() != found.String() {
			return nil
		}
		found, seen = status, true
	}
	return found
}
