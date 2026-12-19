package core

import (
	"context"
	"slices"
	"sync"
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

type delayProbeKey struct{ name, url string }

var manualProbes = struct {
	sync.Mutex
	active map[delayProbeKey]int
}{active: make(map[delayProbeKey]int)}

func beginManualProbe(key delayProbeKey) func() {
	manualProbes.Lock()
	manualProbes.active[key]++
	manualProbes.Unlock()
	return func() {
		manualProbes.Lock()
		defer manualProbes.Unlock()
		manualProbes.active[key]--
		if manualProbes.active[key] == 0 {
			delete(manualProbes.active, key)
		}
	}
}

func manualProbeActive(key delayProbeKey) bool {
	manualProbes.Lock()
	defer manualProbes.Unlock()
	return manualProbes.active[key] > 0
}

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
		result.Kind = delayUnavailable
		return result
	}
	if value, ok := recentDelay(proxy, url, params.MaxAge); ok {
		result.Value = value
		if value > 0 {
			result.Kind = delayOK
		}
		return result
	}

	options := configuredTestOptions(proxy.Name(), url)
	timeout := options.timeout
	if timeout <= 0 {
		timeout = timeoutFromMillis(params.Timeout, defaultDelayTestTimeout)
	}
	if !delayTestSlots.acquireWithin(context.Background(), timeout) {
		return nil
	}
	defer delayTestSlots.release()

	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	// Checks that disagree on the status have no verdict right for every group.
	if params.Diagnostic || options.statusDisagreed {
		delay, status, err := diagnosticProbe(ctx, proxy, url)
		result.Value, result.Kind = delayOutcome(delay, err, ctx.Err() != nil)
		result.Status = status
		return result
	}
	finish := beginManualProbe(delayProbeKey{proxy.Name(), url})
	defer finish()
	delay, err := proxy.URLTest(ctx, url, options.expectedStatus)
	if err == nil && delay > 0 && options.expectedStatus != nil && !proxy.AliveForTestUrl(url) {
		result.Kind = delayStatusRejected
		return result
	}
	result.Value, result.Kind = delayOutcome(delay, err, ctx.Err() != nil)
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

type expectedStatusProvider interface {
	ExpectedStatus(url string) (utils.IntRanges[uint16], bool)
}

type testOptions struct {
	timeout         time.Duration
	expectedStatus  utils.IntRanges[uint16]
	statusDisagreed bool
}

// URLTest records whether the proxy is alive for url, and fallback and url-test
// groups pick by that record. Resolve both the longest timeout and the agreed
// expected-status in one ProvidersSnapshot pass so concurrent delay tests do
// not snapshot providers and scan proxy slices twice per node.
func configuredTestOptions(name, url string) testOptions {
	var options testOptions
	seenStatus := false
	for _, pd := range tunnel.ProvidersSnapshot() {
		var timeout time.Duration
		hasTimeout := false
		if timed, ok := pd.(testTimeoutProvider); ok {
			if t, ok := timed.TestTimeout(url); ok && t > options.timeout {
				timeout, hasTimeout = t, true
			}
		}
		var status utils.IntRanges[uint16]
		hasStatus := false
		if !options.statusDisagreed {
			if checked, ok := pd.(expectedStatusProvider); ok {
				if s, ok := checked.ExpectedStatus(url); ok {
					status, hasStatus = s, true
				}
			}
		}
		if !hasTimeout && !hasStatus {
			continue
		}
		if !slices.ContainsFunc(pd.Proxies(), func(p constant.Proxy) bool { return p.Name() == name }) {
			continue
		}
		if hasTimeout {
			options.timeout = timeout
		}
		if hasStatus {
			if seenStatus && !slices.Equal(status, options.expectedStatus) {
				options.expectedStatus = nil
				options.statusDisagreed = true
			} else if !seenStatus {
				options.expectedStatus, seenStatus = status, true
			}
		}
	}
	return options
}

// The longest stands, so no scheduled check passes a node the manual test fails.
func configuredTestTimeout(name, url string) (time.Duration, bool) {
	options := configuredTestOptions(name, url)
	return options.timeout, options.timeout > 0
}

// Checks that disagree leave any status accepted: no single answer would be right for all of them.
func configuredExpectedStatus(name, url string) utils.IntRanges[uint16] {
	return configuredTestOptions(name, url).expectedStatus
}
