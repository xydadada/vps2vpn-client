package core

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

// A record the core made a moment ago answers a test that allows its age, so
// the line is not dialed a second time; without an age the line is dialed.
func TestTestDelayReusesARecentRecord(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	url := server.URL
	node := namedProxy("node")
	tunnel.UpdateProxies(map[string]constant.Proxy{"node": node}, nil)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	if _, err := node.URLTest(context.Background(), url, nil); err != nil {
		t.Fatalf("URLTest: %v", err)
	}
	server.Close()

	reused := handleTestDelay(&TestDelayParams{ProxyName: "node", TestUrl: url, Timeout: 2000, MaxAge: 60_000})
	if reused == nil || reused.Value <= 0 {
		t.Fatalf("delay with max-age = %+v, want the earlier record's positive delay", reused)
	}

	dialed := handleTestDelay(&TestDelayParams{ProxyName: "node", TestUrl: url, Timeout: 2000})
	if dialed == nil || dialed.Value > 0 {
		t.Fatalf("delay without max-age = %+v, want a failure from dialing the closed server", dialed)
	}

	// That failure is now the newest record, and it is reused as a failure.
	failed := handleTestDelay(&TestDelayParams{ProxyName: "node", TestUrl: url, Timeout: 2000, MaxAge: 60_000})
	if failed == nil || failed.Value != delayFailed {
		t.Fatalf("delay after a failed record = %+v, want %d", failed, delayFailed)
	}
}

func TestTestDelayDialsWhenTheRecordIsForAnotherURL(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	node := namedProxy("node")
	tunnel.UpdateProxies(map[string]constant.Proxy{"node": node}, nil)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	if _, err := node.URLTest(context.Background(), server.URL+"/a", nil); err != nil {
		t.Fatalf("URLTest: %v", err)
	}
	server.Close()

	delay := handleTestDelay(&TestDelayParams{ProxyName: "node", TestUrl: server.URL + "/b", Timeout: 2000, MaxAge: 60_000})
	if delay == nil || delay.Value > 0 {
		t.Fatalf("delay = %+v, want a dial to the closed server rather than another URL's record", delay)
	}
}
