package core

import (
	"bytes"
	"context"
	"errors"
	"io"
	stdhttp "net/http"
	"sync/atomic"
	"testing"
	"testing/iotest"
	"testing/synctest"
	"time"

	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/constant"
)

type udpTestTransport func(*http.Request) (*http.Response, error)

func (f udpTestTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	return f(r)
}

const (
	probePrimary = "https://192.0.2.1/bulk"
	probeBackup  = "https://192.0.2.2/bulk"
)

func TestGoodputUnusableResponsesBreakConfirmation(t *testing.T) {
	for _, tc := range []struct {
		name   string
		status int
		body   io.Reader
	}{
		{"forbidden", 403, nil},
		{"limited", 429, nil},
		{"unavailable", 503, nil},
		{"missing", 404, nil},
		{"short", 200, bytes.NewReader(make([]byte, 4096))},
		{"empty", 200, bytes.NewReader(nil)},
		{"truncated", 200, iotest.ErrReader(io.ErrUnexpectedEOF)},
		{"canceled", 200, iotest.ErrReader(context.Canceled)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			client := &http.Client{Transport: udpTestTransport(func(r *http.Request) (*http.Response, error) {
				return &http.Response{Request: r, StatusCode: tc.status, Body: io.NopCloser(tc.body)}, nil
			})}
			udp := probeGoodput(t.Context(), client, []string{probePrimary})
			tcp := udpSample{target: probePrimary, rate: 1e6}
			if udp.err == nil || compareGoodput(udp, tcp) != udpKeep || compareGoodput(tcp, udp) != udpKeep {
				t.Fatalf("unusable response affected routing: %+v", udp)
			}
			check := newUDPCheck(time.Now)
			st := &udpGroupState{id: 1, pendingUDP: "udp", pendingTCP: "tcp"}
			check.groups["group"] = st
			candidate := &udpCandidate{state: st, group: "group", udpLine: "udp", tcpLine: "tcp", confirm: true}
			if hold, release := check.record(candidate, 1, compareGoodput(udp, tcp)); hold || release || st.pendingUDP != "" || st.pendingTCP != "" || st.checked.IsZero() {
				t.Fatalf("unusable confirmation retained a strike or moved the group: %+v", st)
			}
		})
	}
}

type pacedProbeBody struct {
	remaining int
}

func (b *pacedProbeBody) Read(p []byte) (int, error) {
	if b.remaining == 0 {
		return 0, io.EOF
	}
	time.Sleep(time.Millisecond)
	n := min(len(p), b.remaining)
	b.remaining -= n
	return n, nil
}

func TestGoodputComparesOnlyMatchingTargets(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		for _, status := range []int{403, 429, 503, 302} {
			body := &pacedProbeBody{remaining: udpCheckBytes + 1}
			client := &http.Client{Transport: udpTestTransport(func(r *http.Request) (*http.Response, error) {
				if r.URL.String() == probePrimary {
					return &http.Response{Request: r, StatusCode: status, Header: http.Header{"Location": {probeBackup}}, Body: http.NoBody}, nil
				}
				return &http.Response{Request: r, StatusCode: 200, Body: io.NopCloser(body)}, nil
			})}
			udp := probeGoodput(t.Context(), client, []string{probePrimary, probeBackup})
			wantSource := probeBackup
			if status == 302 {
				wantSource = probePrimary
			}
			if udp.source != wantSource || udp.target != probeBackup || udp.err != nil || udp.rate <= 0 || body.remaining != 1 {
				t.Fatalf("status %d: %+v, %d bytes remaining", status, udp, body.remaining)
			}
			for _, tc := range []struct {
				target string
				factor float64
				want   udpVerdict
			}{
				{probePrimary, 10, udpKeep},
				{probePrimary, 1, udpKeep},
				{probeBackup, 10, udpThrottled},
				{probeBackup, 1, udpRecovered},
			} {
				if got := compareGoodput(udp, udpSample{target: tc.target, rate: udp.rate * tc.factor}); got != tc.want {
					t.Errorf("status %d: %+v got %v", status, tc, got)
				}
			}
		}
	})
}

func TestGoodputTransportFailuresRemainActionable(t *testing.T) {
	for _, err := range []error{errors.New("dial failed"), context.DeadlineExceeded} {
		client := &http.Client{Transport: udpTestTransport(func(r *http.Request) (*http.Response, error) {
			if err == context.DeadlineExceeded {
				return &http.Response{Request: r, StatusCode: 200, Body: io.NopCloser(iotest.ErrReader(err))}, nil
			}
			return nil, err
		})}
		udp := probeGoodput(t.Context(), client, []string{probePrimary, probeBackup})
		if !errors.Is(udp.err, err) || compareGoodput(udp, udpSample{target: probePrimary, rate: 1e6}) != udpThrottled || compareGoodput(udp, udpSample{target: probeBackup, rate: 1e6}) != udpKeep {
			t.Fatalf("wrong transport failure verdict for %+v", udp)
		}
	}
}

func TestGoodputRedirectDialFailureUsesFinalTarget(t *testing.T) {
	dialErr := errors.New("redirect target unavailable")
	client := &http.Client{Transport: udpTestTransport(func(r *http.Request) (*http.Response, error) {
		if r.URL.String() == probePrimary {
			return &http.Response{
				Request:    r,
				StatusCode: 302,
				Header:     http.Header{"Location": {probeBackup}},
				Body:       http.NoBody,
			}, nil
		}
		return nil, dialErr
	})}
	udp := probeGoodput(t.Context(), client, []string{probePrimary})
	if !errors.Is(udp.err, dialErr) || udp.source != probePrimary || udp.target != probeBackup {
		t.Fatalf("wrong failure after redirect: %+v", udp)
	}
	if got := compareGoodput(udp, udpSample{target: probePrimary, rate: 1e6}); got != udpKeep {
		t.Fatalf("redirect failure compared with original URL: got %v", got)
	}
	if got := compareGoodput(udp, udpSample{target: probeBackup, rate: 1e6}); got != udpThrottled {
		t.Fatalf("failed dial to matching redirect target was ignored: got %v", got)
	}
}

func TestGoodputInvalidRedirectIsNotADialFailure(t *testing.T) {
	client := &http.Client{Transport: udpTestTransport(func(r *http.Request) (*http.Response, error) {
		return &http.Response{Request: r, StatusCode: 302, Header: http.Header{"Location": {"%zz"}}, Body: http.NoBody}, nil
	})}
	udp := probeGoodput(t.Context(), client, []string{probePrimary})
	if udp.err == nil || udp.target != "" {
		t.Fatalf("invalid redirect attributed to a line: %+v", udp)
	}
}

func TestUDPCheckRequiresSamePairForBothStrikes(t *testing.T) {
	for _, tc := range []struct{ name, udp, tcp string }{
		{"QUIC changed", "TUIC", "TCP"},
		{"TCP changed", "HY2", "TCP2"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := newUDPCheck(time.Now)
			v := udpGroupView{name: "group", id: 1, now: "HY2", bestTCP: "TCP", udpNow: true}
			c.plan([]udpGroupView{v})
			probe := func(wantConfirm, wantHold bool) {
				t.Helper()
				v.bytes += udpCheckActiveBytes
				cand := c.plan([]udpGroupView{v})
				if cand == nil {
					t.Fatal("missing probe")
				}
				hold, _ := c.record(cand, v.id, udpThrottled)
				if cand.confirm != wantConfirm || hold != wantHold {
					t.Fatalf("%s vs %s: confirm=%v hold=%v, want %v %v", v.now, v.bestTCP, cand.confirm, hold, wantConfirm, wantHold)
				}
			}
			probe(false, false)
			v.now, v.bestTCP = tc.udp, tc.tcp
			probe(false, false)
			probe(true, true)
		})
	}
}

func TestUDPConfirmationRequiresRecentMatchingMeasurements(t *testing.T) {
	for _, tc := range []struct {
		name          string
		gap, delay    time.Duration
		target        string
		confirm, hold bool
	}{
		{"adjacent", udpCheckTick, 2 * udpCheckTimeout, probePrimary, true, true},
		{"boundary", udpConfirmWindow, 0, probePrimary, true, true},
		{"idle", 5 * time.Minute, 0, probePrimary, false, false},
		{"suspended during probe", udpCheckTick, time.Hour, probePrimary, true, false},
		{"clock moved back", -time.Minute, 0, probePrimary, false, false},
		{"different service", udpCheckTick, 0, probeBackup, true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			now := time.Unix(1000000, 0)
			c := newUDPCheck(func() time.Time { return now })
			v := udpGroupView{name: "g", id: 1, now: "HY2", udpNow: true, bestTCP: "TCP"}
			tick := func() *udpCandidate {
				v.bytes += udpCheckActiveBytes
				return c.plan([]udpGroupView{v})
			}
			tick()
			first := tick()
			first.target = probePrimary
			c.record(first, v.id, udpThrottled)
			now = now.Add(tc.gap)
			next := tick()
			if next == nil || next.confirm != tc.confirm {
				t.Fatalf("second probe: %+v", next)
			}
			next.target = tc.target
			now = now.Add(tc.delay)
			if hold, _ := c.record(next, v.id, udpThrottled); hold != tc.hold {
				t.Fatalf("hold = %v", hold)
			}
			now = now.Add(udpCheckTick)
			third := tick()
			if tc.confirm {
				if third != nil {
					t.Fatal("unexpected extra bulk check")
				}
			} else {
				if third == nil || !third.confirm {
					t.Fatal("missing fresh confirmation")
				}
				third.target = tc.target
				if hold, _ := c.record(third, v.id, udpThrottled); !hold {
					t.Fatal("fresh pair did not switch")
				}
			}
		})
	}
}

func TestUDPProbeStopsOnInvalidation(t *testing.T) {
	for _, action := range []string{"network", "manual", "removed", "replaced"} {
		t.Run(action, func(t *testing.T) {
			c := newUDPCheck(time.Now)
			v := udpGroupView{name: "g", id: 1, now: "HY2", udpNow: true, bestTCP: "TCP"}
			c.plan([]udpGroupView{v})
			v.bytes += udpCheckActiveBytes
			cand := c.plan([]udpGroupView{v})
			ctx, cancel := c.beginProbe(cand)
			defer cancel()
			c.forget("other")
			if ctx.Err() != nil {
				t.Fatal("unrelated change canceled the check")
			}
			switch action {
			case "network":
				c.reset()
			case "manual":
				c.forget("g")
			case "removed":
				c.plan(nil)
			case "replaced":
				v.id = 2
				c.plan([]udpGroupView{v})
			}
			if ctx.Err() != context.Canceled {
				t.Fatal("probe still active")
			}
			late, stop := c.beginProbe(cand)
			defer stop()
			if late.Err() != context.Canceled {
				t.Fatal("stale probe started")
			}
		})
	}
}

func TestUDPProbeSkipsUnusableComparison(t *testing.T) {
	var requests atomic.Int32
	server := probeServer(t, func(w stdhttp.ResponseWriter, _ *stdhttp.Request) {
		requests.Add(1)
		w.WriteHeader(stdhttp.StatusTooManyRequests)
	})
	old := udpCheckURL
	t.Cleanup(func() { udpCheckURL = old })
	udpCheckURL = server.URL
	udp, tcp := measurePair(t.Context(), namedProxy("QUIC"), namedProxy("TCP"))
	if requests.Load() != 1 || udp.err == nil || tcp.source != "" || compareGoodput(udp, tcp) != udpKeep {
		t.Fatalf("requests=%d udp=%+v tcp=%+v", requests.Load(), udp, tcp)
	}
}

type stalledUDPDial struct {
	constant.Proxy
	entered, stopped chan struct{}
}

func (d *stalledUDPDial) DialContext(ctx context.Context, _ *constant.Metadata) (constant.Conn, error) {
	close(d.entered)
	select {
	case <-ctx.Done():
		close(d.stopped)
		return nil, ctx.Err()
	case <-time.After(3 * time.Second):
		return nil, context.DeadlineExceeded
	}
}

func TestUDPProbeCancelsPendingDial(t *testing.T) {
	d := &stalledUDPDial{entered: make(chan struct{}), stopped: make(chan struct{})}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	done := make(chan struct{})
	go func() { defer close(done); measurePair(ctx, d, d) }()
	select {
	case <-d.entered:
	case <-time.After(2 * time.Second):
		t.Fatal("dial did not start")
	}
	cancel()
	select {
	case <-d.stopped:
	case <-time.After(2 * time.Second):
		t.Fatal("dial did not stop")
	}
	<-done
}
