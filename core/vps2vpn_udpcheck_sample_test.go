package core

import (
	"bytes"
	"context"
	"errors"
	"io"
	"testing"
	"testing/iotest"
	"testing/synctest"
	"time"

	"github.com/metacubex/http"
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
			if udp.target != probeBackup || udp.err != nil || udp.rate <= 0 || body.remaining != 1 {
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
	if !errors.Is(udp.err, dialErr) || udp.target != probeBackup {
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
